#include "band_engine.h"
#include "midi_parser.h"
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <memory>
#include <new>

namespace {
constexpr double tau = 6.283185307179586;
struct Scheduled {
    lw::MidiNote note;
    uint64_t latest_end;
};
using Schedule = std::vector<Scheduled>;
struct Voice {
    uint64_t start = 0, end = 0;
    double phase = 0;
    float level = 0;
    uint32_t noise = 1;
    uint32_t track = 0;
    uint8_t bus = 0, key = 0, program = 0, source_key = 0, channel = 0, velocity = 0;
    bool active = false;
};
uint32_t hash(uint32_t value) {
    value ^= value >> 16;
    value *= 0x7feb352du;
    value ^= value >> 15;
    value *= 0x846ca68bu;
    return value ^ (value >> 16);
}
void index_schedule(Schedule& schedule) {
    uint64_t end = 0;
    for (auto& item : schedule) {
        end = std::max(end, item.note.end);
        item.latest_end = end;
    }
}
}

struct lw_band {
    explicit lw_band(uint32_t sample_rate) : rate(sample_rate) {
        for (auto& value : overrides) value.store(0, std::memory_order_relaxed);
        for (size_t key = 0; key < pitch.size(); ++key)
            pitch[key] = tau * 440 * std::exp2((double(key) - 69) / 12) / rate;
    }

    uint32_t rate;
    lw_engine* owner = nullptr;
    lw::MidiSong song;
    std::array<std::atomic<uint32_t>, 256> overrides{};
    Schedule normal, varied;
    std::array<double, 128> pitch{};
    std::array<Voice, 64> voices{};
    std::atomic<int32_t> transpose{0};
    std::atomic<uint32_t> humanize{0}, limit{48}, active{0}, buildup{0};
    uint32_t swell_left = 0, swell_length = 0, swell_noise = 1;
    uint64_t expected = UINT64_MAX;
    size_t next = 0;
    int32_t last_shift = 0;
    bool last_humanize = false;
    lw_band_sf2_hook hook{};
    void* user = nullptr;

    uint32_t bus(const lw::MidiNote& note) const {
        const auto mapped = overrides[note.track].load(std::memory_order_relaxed);
        return mapped ? mapped - 1 : lw::gm_bus(note.channel, note.program);
    }

    void release(size_t slot, uint32_t offset) {
        if (voices[slot].active && hook.note)
            hook.note(user, offset, uint32_t(slot), voices[slot].bus, voices[slot].program,
                      voices[slot].key, 0);
        voices[slot].active = false;
    }

    void reset_notes() {
        voices = {};
        active.store(0, std::memory_order_relaxed);
        expected = UINT64_MAX;
        if (hook.reset) hook.reset(user);
    }

    void start(const lw::MidiNote& note, uint64_t frame, uint32_t offset, uint32_t cap) {
        size_t slot = 0;
        for (; slot < cap && voices[slot].active; ++slot) {}
        if (slot == cap) {
            slot = 0;
            for (size_t i = 1; i < cap; ++i) {
                const auto& a = voices[i];
                const auto& b = voices[slot];
                if (a.start < b.start || (a.start == b.start && a.level < b.level)) slot = i;
            }
        }
        release(slot, offset);
        const auto channel_bus = bus(note);
        const auto shift = channel_bus == LW_DRUMS || note.channel == 9 ? 0 : last_shift;
        const auto key = uint8_t(std::clamp(int(note.key) + shift, 0, 127));
        voices[slot] = {note.start, note.end, std::fmod(double(frame - note.start) * pitch[key], tau),
                        float(note.velocity) / 127, hash(key + uint32_t(note.start)) | 1u,
                        note.track, uint8_t(channel_bus), key, note.program, note.key,
                        note.channel, note.velocity, true};
        if (hook.note) hook.note(user, offset, uint32_t(slot), channel_bus, note.program, key, note.velocity);
    }

    static float noise(uint32_t& state) {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        return float(state & 65535u) / 32768 - 1;
    }

    float synth(Voice& voice, uint64_t frame) const {
        const auto age = float(frame - voice.start) / float(rate);
        const auto remaining = float(voice.end - frame) / float(rate);
        const float edge = std::min(1.0f, remaining * 250);
        const auto phase = voice.phase;
        voice.phase += pitch[voice.key];
        if (voice.phase >= tau) voice.phase -= tau;
        const float sine = float(std::sin(phase));
        const float second = float(std::sin(phase * 2));
        float tone = 0;
        if (voice.bus == LW_DRUMS) {
            if (voice.key == 35 || voice.key == 36) {
                tone = std::sin(age * float(tau) * (48 + 65 / (1 + age * 100))) / (1 + age * 35);
            } else if (voice.key == 38 || voice.key == 40) {
                tone = (noise(voice.noise) * 0.8f + sine * 0.2f) / (1 + age * 55);
            } else {
                const float decay = voice.key == 49 || voice.key == 57 ? 8.0f : 85.0f;
                tone = noise(voice.noise) * 0.55f / (1 + age * decay);
            }
        } else if (voice.bus == LW_BASS) {
            tone = (sine + 0.25f * second) * std::min(1.0f, age * 150);
        } else if (voice.bus == LW_GUITAR) {
            tone = (sine + 0.5f * second + 0.22f * float(std::sin(phase * 3))) /
                   (1 + age * 11);
        } else if (voice.bus == LW_PIANO) {
            tone = (sine + second * 0.35f / (1 + age * 15)) / (1 + age * 2);
        } else if (voice.bus == LW_KEYS2 && voice.program < 40) {
            tone = (sine + float(std::sin(phase * 3)) * 0.18f) / (1 + age * 4);
        } else {
            tone = (sine + second * 0.12f) * std::min(1.0f, age * (voice.bus == LW_PAD ? 4 : 14));
        }
        return tone * edge * voice.level * 0.12f;
    }

    void render(uint64_t frame, uint32_t count, float* const dry[12]) {
        const auto cap = limit.load(std::memory_order_relaxed);
        const auto human = humanize.load(std::memory_order_relaxed) != 0;
        const auto shift = transpose.load(std::memory_order_relaxed);
        const auto& schedule = human ? varied : normal;
        if (expected != frame || human != last_humanize) {
            const bool jumped = expected != frame;
            reset_notes();
            if (jumped) swell_left = 0;
            last_humanize = human;
            last_shift = shift;
            next = size_t(std::upper_bound(schedule.begin(), schedule.end(), frame,
                [](uint64_t value, const Scheduled& item) { return value < item.latest_end; }) - schedule.begin());
        }
        if (const auto frames = buildup.exchange(0, std::memory_order_relaxed)) {
            swell_length = swell_left = frames;
            swell_noise = 1;
        }
        last_shift = shift;
        for (size_t i = cap; i < voices.size(); ++i) release(i, 0);
        for (size_t i = 0; i < cap; ++i) {
            auto& voice = voices[i];
            if (!voice.active || voice.end <= frame) continue;
            const auto mapped = overrides[voice.track].load(std::memory_order_relaxed);
            const auto next_bus = uint8_t(mapped ? mapped - 1 : lw::gm_bus(voice.channel, voice.program));
            const auto semitones = next_bus == LW_DRUMS || voice.channel == 9 ? 0 : shift;
            const auto key = uint8_t(std::clamp(int(voice.source_key) + semitones, 0, 127));
            if (key == voice.key && next_bus == voice.bus) continue;
            if (hook.note) {
                hook.note(user, 0, uint32_t(i), voice.bus, voice.program, voice.key, 0);
                hook.note(user, 0, uint32_t(i), next_bus, voice.program, key, voice.velocity);
            }
            voice.key = key;
            voice.bus = next_bus;
        }
        for (uint32_t offset = 0; offset < count; ++offset, ++frame) {
            for (size_t i = 0; i < cap; ++i)
                if (voices[i].active && voices[i].end <= frame) release(i, offset);
            while (next < schedule.size() && schedule[next].note.start <= frame) {
                const auto& note = schedule[next++].note;
                if (note.end > frame) start(note, frame, offset, cap);
            }
            if (!hook.render) {
                for (size_t i = 0; i < cap; ++i) {
                    auto& voice = voices[i];
                    if (!voice.active) continue;
                    const float value = synth(voice, frame);
                    dry[voice.bus * 2][offset] += value;
                    dry[voice.bus * 2 + 1][offset] += value;
                }
            }
        }
        if (hook.render) hook.render(user, count, dry);
        for (uint32_t offset = 0; offset < count && swell_left; ++offset) {
            const float progress = 1 - float(swell_left--) / float(swell_length);
            const float gain = progress * progress * std::min(1.0f, float(swell_left) * 200 / rate);
            const float value = noise(swell_noise) * gain * 0.12f;
            dry[LW_DRUMS * 2][offset] += value;
            dry[LW_DRUMS * 2 + 1][offset] += value;
        }
        active.store(uint32_t(std::count_if(voices.begin(), voices.end(),
            [](const Voice& voice) { return voice.active; })), std::memory_order_relaxed);
        expected = frame;
    }
};

uint32_t lw_band_rate(const lw_band* band) { return band->rate; }
uint64_t lw_band_frames(const lw_band* band) { return band ? band->song.total_frames : 0; }
bool lw_band_claim(lw_band* band, lw_engine* engine) {
    if (band->owner && band->owner != engine) return false;
    band->owner = engine;
    return true;
}
void lw_band_release(lw_band* band) { if (band) band->owner = nullptr; }
void lw_band_render_at(lw_band* band, uint64_t frame, uint32_t count, float* const dry[12]) {
    band->render(frame, count, dry);
}
void lw_band_reset_now(lw_band* band) {
    if (!band) return;
    band->reset_notes();
    band->swell_left = 0;
    band->buildup.store(0, std::memory_order_relaxed);
}

lw_band* lw_band_create(uint32_t rate) {
    return rate >= 8000 && rate <= 192000 ? new (std::nothrow) lw_band(rate) : nullptr;
}
void lw_band_destroy(lw_band* band) {
    if (band && band->owner) lw_band_attach(band->owner, nullptr);
    delete band;
}
int32_t lw_band_load_midi(lw_band* band, const char* path) {
    if (!band || !path || !*path) return LW_INVALID;
    if (band->owner) return LW_BUSY;
    try {
        auto song = lw::parse_midi(std::filesystem::u8path(path), band->rate);
        Schedule normal, varied;
        normal.reserve(song.notes.size());
        varied.reserve(song.notes.size());
        for (const auto& note : song.notes) {
            normal.push_back({note, 0});
            auto changed = note;
            const auto random = hash(uint32_t(note.start) ^ (note.track << 16) ^ note.key);
            const auto bus = lw::gm_bus(note.channel, note.program);
            const auto width = int64_t(band->rate / (bus == LW_DRUMS ? 500 : 200));
            const auto offset = int64_t(random % uint32_t(2 * width + 1)) - width;
            changed.start = uint64_t(std::clamp(int64_t(note.start) + offset, int64_t{0}, int64_t(note.end - 1)));
            changed.velocity = uint8_t(std::clamp(int(note.velocity) + int((random >> 16) % 11) - 5, 1, 127));
            varied.push_back({changed, 0});
        }
        std::stable_sort(varied.begin(), varied.end(),
            [](const auto& a, const auto& b) { return a.note.start < b.note.start; });
        index_schedule(normal);
        index_schedule(varied);
        band->song = std::move(song);
        band->normal.swap(normal);
        band->varied.swap(varied);
        for (auto& value : band->overrides) value.store(0, std::memory_order_relaxed);
        lw_band_reset_now(band);
        return LW_OK;
    } catch (...) {
        return LW_ASSET_ERROR;
    }
}
int32_t lw_band_set_track_bus(lw_band* band, uint32_t track, uint32_t bus) {
    if (!band || track >= band->song.tracks.size() || bus >= LW_BUS_COUNT) return LW_INVALID;
    band->overrides[track].store(bus + 1, std::memory_order_relaxed);
    return LW_OK;
}
int32_t lw_band_get_track_bus(const lw_band* band, uint32_t track, uint32_t* bus) {
    if (!band || !bus || track >= band->song.tracks.size()) return LW_INVALID;
    const auto mapped = band->overrides[track].load(std::memory_order_relaxed);
    *bus = mapped ? mapped - 1 : band->song.tracks[track].bus;
    return LW_OK;
}
int32_t lw_band_set_transpose(lw_band* band, int32_t shift) {
    if (!band || shift < -12 || shift > 12) return LW_INVALID;
    band->transpose.store(shift, std::memory_order_relaxed);
    return LW_OK;
}
int32_t lw_band_set_humanize(lw_band* band, uint32_t enabled) {
    if (!band || enabled > 1) return LW_INVALID;
    band->humanize.store(enabled, std::memory_order_relaxed);
    return LW_OK;
}
int32_t lw_band_trigger_buildup(lw_band* band, float seconds) {
    if (!band || !std::isfinite(seconds) || seconds <= 0 || seconds > 10) return LW_INVALID;
    band->buildup.store(std::max(1u, uint32_t(std::lround(seconds * band->rate))), std::memory_order_relaxed);
    return LW_OK;
}
int32_t lw_band_set_polyphony_limit(lw_band* band, uint32_t limit) {
    if (!band || limit < 8 || limit > 64) return LW_INVALID;
    band->limit.store(limit, std::memory_order_relaxed);
    return LW_OK;
}
int32_t lw_band_get_info(const lw_band* band, lw_band_info* out) {
    if (!band || !out) return LW_INVALID;
    const auto& song = band->song;
    uint32_t tempo = 500000, numerator = 4, denominator = 4;
    for (const auto& item : song.tempos) {
        if (item.tick) break;
        tempo = item.microseconds;
    }
    for (const auto& item : song.meters) {
        if (item.tick) break;
        numerator = item.numerator;
        denominator = item.denominator;
    }
    *out = {song.total_frames, uint32_t(song.tracks.size()), uint32_t(song.notes.size()),
            uint32_t(song.tempos.size()), uint32_t(song.meters.size()), band->active.load(),
            band->limit.load(), numerator, denominator, 60000000.0f / float(tempo), band->transpose.load()};
    return LW_OK;
}
int32_t lw_band_set_sf2_hook(lw_band* band, const lw_band_sf2_hook* hook, void* user) {
    if (!band || (hook && (!hook->note || !hook->render || !hook->reset))) return LW_INVALID;
    if (band->owner) return LW_BUSY;
    lw_band_reset_now(band);
    band->hook = hook ? *hook : lw_band_sf2_hook{};
    band->user = user;
    return LW_OK;
}

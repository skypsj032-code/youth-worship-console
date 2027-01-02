#include "worship_audio_engine.h"
#include "wav_stream.h"
#include "band_engine.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <memory>
#include <new>
#include <utility>

namespace {
static_assert(std::atomic<uint64_t>::is_always_lock_free && std::atomic<float>::is_always_lock_free);
constexpr uint64_t route_bit = 1;
constexpr uint64_t revision_step = uint64_t{1} << 32;
constexpr uint64_t no_section = UINT64_MAX;
constexpr uint32_t section_limit = 128;

template<class T, uint32_t Size>
struct Ring {
    bool push(const T& value) {
        const auto head = write.load(std::memory_order_relaxed);
        const auto next = (head + 1) % Size;
        if (next == read.load(std::memory_order_acquire)) return false;
        values[head] = value;
        write.store(next, std::memory_order_release);
        return true;
    }

    bool pop(T& value) {
        const auto tail = read.load(std::memory_order_relaxed);
        if (tail == write.load(std::memory_order_acquire)) return false;
        value = values[tail];
        read.store((tail + 1) % Size, std::memory_order_release);
        return true;
    }

    std::array<T, Size> values{};
    std::atomic<uint32_t> read{0}, write{0};
};

struct Ramp {
    float value = 0, start = 0, target = 0;
    uint32_t elapsed = 0, length = 0;

    void set(float gain, uint32_t frames) {
        start = value;
        target = gain;
        elapsed = 0;
        length = frames;
    }

    float next() {
        if (elapsed < length) {
            const float x = float(++elapsed) / float(length);
            value = start + (target - start) * (x * x * (3 - 2 * x));
        } else {
            value = target;
        }
        return value;
    }
};

struct PadVoice {
    Ramp gain;
    int key = -1;
    std::array<double, 3> phases{}, rates{};

    void tune(int midi, uint32_t rate) {
        key = midi;
        phases = {};
        constexpr int intervals[] = {0, 7, 12};
        for (size_t i = 0; i < rates.size(); ++i) {
            const double hz = 440 * std::exp2((midi + intervals[i] - 69) / 12.0);
            rates[i] = 6.283185307179586 * hz / rate;
        }
    }

    float next() {
        const float level = gain.next();
        if (!level) return 0;
        float tone = 0;
        for (size_t i = 0; i < phases.size(); ++i) {
            tone += float(std::sin(phases[i]));
            phases[i] += rates[i];
            if (phases[i] >= 6.283185307179586) phases[i] -= 6.283185307179586;
        }
        return tone * level * 0.055f;
    }
};

struct Stereo { float left = 0, right = 0; };
struct SongBundle {
    std::unique_ptr<WavStream> stream;
    std::array<lw_section, section_limit> sections{};
    uint64_t initial_frame = 0;
    uint32_t section_count = 0;
    float vocal_gain = 0, pad_fade = 0;
    int32_t pad_root = -1;
    bool start_playing = false;
};
enum class Action { play, pause, seek, section, cancel, vocal, pad, bus, live, install_song };
struct Command {
    Action action;
    uint64_t epoch = 0, first = 0, second = 0, token = 0;
    uint32_t index = 0, flag = 0;
    float value = 0, seconds = 0;
    lw_bus bus{};
    SongBundle* song = nullptr;
};
bool valid_gain(float gain) { return std::isfinite(gain) && gain >= 0 && gain <= 1; }
bool valid_seconds(float value) { return std::isfinite(value) && value >= 0 && value <= 10; }
}

struct lw_engine {
    uint32_t rate = 0;
    SongBundle* active_song = nullptr;
    Ring<SongBundle*, 512> retired_songs_;
    std::atomic<uint64_t> published_frames{0};
    std::atomic<uint32_t> published_sections{0};
    std::atomic<uint32_t> queued_songs{0};
    uint64_t control_frames_ = 0, control_epoch_ = 0;
    uint32_t control_section_count_ = 0;
    bool underrun = false;
    std::array<lw_bus, LW_BUS_COUNT> buses{};
    Ring<Command, 256> commands;
    Ring<lw_event, 256> events;
    std::atomic<uint64_t> safety{0};
    std::atomic<bool> backing_muted{false};
    std::atomic<uint64_t> published_output{0}, published_cursor{0}, published_pad{0}, published_epoch{0};
    std::atomic<float> published_gain{0};
    std::atomic<bool> published_playing{false}, published_pad_on{false};
    std::atomic<bool> live_requested{false};

    uint64_t epoch = 0, cursor = 0, output = 0, loop = no_section;
    bool playing = false, armed = false, live = false;
    Command pending{Action::section};
    bool has_pending = false;
    Ramp vocal_gain;
    std::array<PadVoice, 2> pads{};
    uint64_t pad_generation = 0, settled_generation = 0;
    int next_pad_key = -1;
    uint32_t pad_fade = 0;
    bool pad_on = false;
    Stereo previous{}, blend_from{};
    uint32_t blend_left = 0, blend_size = 0;
    lw_band* midi_band = nullptr;
    lw_band_render render_band = nullptr;
    lw_band_reset reset_band = nullptr;
    void* band_user = nullptr;
    static constexpr uint32_t band_chunk = 256;
    std::array<std::array<float, band_chunk>, 12> band_planes{};

    lw_engine() { buses.fill({1, 1, 0, 0}); }

    ~lw_engine() {
        discard_commands();
        reclaim();
        delete active_song;
        lw_band_release(midi_band);
    }

    WavStream* stream() const { return active_song ? active_song->stream.get() : nullptr; }
    uint64_t frames() const { return stream() ? stream()->frames() : lw_band_frames(midi_band); }

    void update_control_limits() {
        const auto current = safety.load(std::memory_order_acquire);
        if (current == control_epoch_) return;
        control_epoch_ = current;
        control_frames_ = published_frames.load(std::memory_order_acquire);
        control_section_count_ = published_sections.load(std::memory_order_acquire);
    }

    void retire(SongBundle* song) {
        // Every staging call drains retirements before posting one command. Between
        // drains the 255-slot command queue can generate at most 256 retirements.
        if (song) retired_songs_.push(song);
    }

    uint32_t reclaim() {
        uint32_t count = 0;
        SongBundle* song = nullptr;
        while (retired_songs_.pop(song)) {
            delete song;
            ++count;
        }
        return count;
    }

    void discard_commands() {
        Command discarded{Action::pause};
        while (commands.pop(discarded)) delete discarded.song;
        queued_songs.store(0, std::memory_order_relaxed);
    }

    void install_song(SongBundle* song, uint64_t token, bool staged) {
        retire(active_song);
        active_song = song;
        lw_band_reset_now(midi_band);
        published_frames.store(frames(), std::memory_order_release);
        published_sections.store(song->section_count, std::memory_order_release);
        cursor = song->initial_frame;
        loop = no_section;
        if (has_pending) event(LW_SECTION_CANCELLED, pending.token);
        has_pending = underrun = false;
        if (staged) {
            blend_from = previous;
            blend_left = blend_size;
            if (pad_on && song->pad_root >= 0) {
                ++pad_generation;
                pad_fade = uint32_t(std::lround(song->pad_fade * rate));
                select_pad(song->pad_root);
            }
            vocal_gain.value = song->vocal_gain;
            vocal_gain.set(song->vocal_gain, 0);
            playing = song->start_playing && armed && (cursor < frames() || render_band);
            event(LW_SONG_SWAPPED, token);
        } else {
            playing = false;
            previous = {};
            blend_left = 0;
        }
    }

    int32_t submit(Command cmd) {
        cmd.epoch = safety.load(std::memory_order_acquire);
        if (cmd.action == Action::play && (cmd.epoch & route_bit)) return LW_LOCKED;
        return commands.push(cmd) ? LW_OK : LW_QUEUE_FULL;
    }

    void event(uint32_t type, uint64_t token) {
        events.push({output, cursor, token, type, 0});
    }

    void publish() {
        published_output.store(output, std::memory_order_relaxed);
        published_cursor.store(cursor, std::memory_order_relaxed);
        published_pad.store(pad_generation, std::memory_order_relaxed);
        published_gain.store(vocal_gain.value, std::memory_order_relaxed);
        published_playing.store(playing, std::memory_order_relaxed);
        published_pad_on.store(pad_on, std::memory_order_relaxed);
        published_epoch.store(epoch, std::memory_order_release);
    }

    void observe_safety(uint64_t current) {
        if (epoch == current) return;
        epoch = current;
        playing = armed = has_pending = pad_on = false;
        loop = no_section;
        blend_left = 0;
        previous = {};
        pads = {};
        next_pad_key = -1;
        ++pad_generation;
        settled_generation = pad_generation;
        vocal_gain.value = vocal_gain.target;
        vocal_gain.set(vocal_gain.value, 0);
        lw_band_reset_now(midi_band);
        if (reset_band) reset_band(band_user);
        event(LW_SAFETY_STOP, current >> 32);
    }

    void jump(uint64_t frame) {
        cursor = frame;
        lw_band_reset_now(midi_band);
        if (stream()) stream()->set_cursor(frame);
        blend_from = previous;
        blend_left = blend_size;
    }

    void select_pad(int key) {
        for (auto& voice : pads) {
            if (voice.key == key && (voice.gain.value > 0 || voice.gain.target > 0)) {
                for (auto& other : pads) {
                    const float target = &voice == &other ? 1.0f : 0.0f;
                    if (other.gain.target != target) other.gain.set(target, pad_fade);
                }
                next_pad_key = -1;
                return;
            }
        }
        for (auto& voice : pads) {
            if (voice.gain.value == 0 && voice.gain.target == 0) {
                voice.tune(key, rate);
                voice.gain.set(1, pad_fade);
                auto& other = &voice == &pads[0] ? pads[1] : pads[0];
                if (other.gain.target != 0) other.gain.set(0, pad_fade);
                next_pad_key = -1;
                return;
            }
        }
        next_pad_key = key;
    }

    void handle(const Command& cmd) {
        if (cmd.song) queued_songs.fetch_sub(1, std::memory_order_release);
        if (cmd.epoch != epoch && cmd.action != Action::live && cmd.action != Action::bus) {
            retire(cmd.song);
            return;
        }
        switch (cmd.action) {
        case Action::play:
            armed = !(epoch & route_bit);
            playing = armed && (cursor < frames() || render_band);
            break;
        case Action::pause:
            playing = false;
            previous = {};
            blend_left = 0;
            break;
        case Action::seek:
            if (cmd.first >= frames()) break;
            loop = no_section;
            has_pending = false;
            jump(cmd.first);
            break;
        case Action::section:
            if (!active_song || cmd.index >= active_song->section_count) break;
            if (has_pending) event(LW_SECTION_CANCELLED, pending.token);
            pending = cmd;
            has_pending = true;
            if (stream()) stream()->prefetch(active_song->sections[cmd.index].start_frame);
            break;
        case Action::cancel:
            if (has_pending && pending.token == cmd.token) {
                has_pending = false;
                event(LW_SECTION_CANCELLED, cmd.token);
            }
            break;
        case Action::vocal:
            vocal_gain.set(cmd.value, uint32_t(std::lround(cmd.seconds * rate)));
            break;
        case Action::pad:
            if (epoch & route_bit) break;
            if (cmd.flag) armed = true;
            if (!armed) break;
            ++pad_generation;
            pad_on = cmd.flag != 0;
            pad_fade = uint32_t(std::lround(cmd.seconds * rate));
            if (pad_on) {
                select_pad(int(cmd.index));
            } else {
                next_pad_key = -1;
                for (auto& voice : pads) voice.gain.set(0, pad_fade);
            }
            break;
        case Action::bus:
            buses[cmd.index] = cmd.bus;
            if (live) buses[cmd.index].solo = 0;
            break;
        case Action::live:
            live = cmd.flag != 0;
            if (live) for (auto& bus : buses) bus.solo = 0;
            break;
        case Action::install_song:
            install_song(cmd.song, cmd.token, true);
            break;
        }
    }

    Stereo backing(const WavStream::Frame& source, float gain) {
        Stereo result{source.mr_left + source.vocal_left * gain,
                      source.mr_right + source.vocal_right * gain};
        if (blend_left) {
            const float old_weight = float(blend_left--) / float(blend_size);
            result.left += (blend_from.left - result.left) * old_weight;
            result.right += (blend_from.right - result.right) * old_weight;
        }
        previous = result;
        return result;
    }

    float bus_gain(uint32_t index, bool solo) const {
        const auto& bus = buses[index];
        return bus.muted || (solo && !bus.solo) ? 0.0f : bus.fader * bus.preset_multiplier;
    }

    void advance_backing(float gain, Stereo& song) {
        const bool due = has_pending && output >= pending.first;
        const bool wrap = loop != no_section && cursor >= active_song->sections[size_t(loop)].end_frame;
        uint64_t target = cursor;
        if (due || wrap) {
            const auto index = due ? pending.index : uint32_t(loop);
            const auto start = active_song->sections[index].start_frame;
            WavStream::Frame ready{};
            if (stream()->read(start, ready)) {
                jump(start);
                target = start;
                if (due) {
                    loop = pending.flag ? pending.index : no_section;
                    has_pending = false;
                    event(LW_SECTION_APPLIED, pending.token);
                }
                song = backing(ready, gain);
                ++cursor;
                stream()->set_cursor(cursor);
                underrun = false;
                return;
            }
            if (wrap) target = start;
        }
        if (target < frames()) {
            WavStream::Frame source{};
            if (!stream()->read(target, source) || (wrap && target != cursor)) {
                if (!underrun) event(stream()->failed() ? LW_ASSET_READ_FAILED : LW_UNDERRUN, target);
                underrun = true;
                if (stream()->failed()) playing = false;
                return;
            }
            if (underrun) {
                previous = {};
                jump(cursor);
            }
            underrun = false;
            song = backing(source, gain);
            ++cursor;
            stream()->set_cursor(cursor);
        } else if (render_band) {
            ++cursor;
        }
        if (cursor >= frames() && !render_band && loop == no_section && !has_pending)
            playing = false;
    }

    uint32_t midi_chunk(uint32_t count) {
        const bool due = has_pending && output >= pending.first;
        const bool wrap = loop != no_section && cursor >= active_song->sections[size_t(loop)].end_frame;
        if (due || wrap) {
            const auto index = due ? pending.index : uint32_t(loop);
            jump(active_song->sections[index].start_frame);
            if (due) {
                loop = pending.flag ? pending.index : no_section;
                has_pending = false;
                event(LW_SECTION_APPLIED, pending.token);
            }
        }
        if (cursor >= frames()) {
            playing = false;
            lw_band_reset_now(midi_band);
            return count;
        }
        auto end = frames();
        if (loop != no_section) end = active_song->sections[size_t(loop)].end_frame;
        if (has_pending) count = uint32_t(std::min(uint64_t(count), pending.first - output));
        return uint32_t(std::min(uint64_t(count), end - cursor));
    }

    Stereo frame(uint32_t band_frame, bool dry_ready, bool midi_ready) {
        if (!armed) return {};
        const float gain = vocal_gain.next();
        Stereo song{}, band{}, pad_bus{};
        const bool render_band_now = playing;
        if (playing) {
            if (!midi_ready) advance_backing(gain, song);
            else if (++cursor == frames() && loop == no_section && !has_pending) {
                playing = false;
                lw_band_reset_now(midi_band);
            }
        }
        const bool solo = !live && std::any_of(buses.begin(), buses.end(),
            [](const lw_bus& bus) { return bus.solo && !bus.muted; });
        if (dry_ready && render_band_now) {
            for (uint32_t i = 0; i < LW_BUS_COUNT; ++i) {
                const float multiplier = bus_gain(i, solo);
                auto& target = i == LW_PAD ? pad_bus : band;
                target.left += band_planes[i * 2][band_frame] * multiplier;
                target.right += band_planes[i * 2 + 1][band_frame] * multiplier;
            }
        }
        if (next_pad_key >= 0) select_pad(next_pad_key);
        const float pad = (pads[0].next() + pads[1].next()) * bus_gain(LW_PAD, solo);
        if (settled_generation != pad_generation && next_pad_key < 0 &&
            pads[0].gain.elapsed == pads[0].gain.length &&
            pads[1].gain.elapsed == pads[1].gain.length) {
            settled_generation = pad_generation;
            event(LW_PAD_SETTLED, settled_generation);
        }
        if (backing_muted.load(std::memory_order_acquire)) song = band = {};
        return {song.left + band.left + pad_bus.left + pad,
                song.right + band.right + pad_bus.right + pad};
    }
};

void* lw_alloc(uint64_t bytes) {
    return bytes && bytes <= SIZE_MAX ? std::calloc(1, size_t(bytes)) : nullptr;
}
void lw_free(void* ptr) { std::free(ptr); }

lw_engine* lw_engine_create() { return new (std::nothrow) lw_engine; }
void lw_engine_destroy(lw_engine* engine) { delete engine; }
uint32_t lw_engine_reclaim_retired(lw_engine* e) { return e ? e->reclaim() : 0; }
int32_t lw_engine_open(lw_engine* engine, uint32_t sample_rate) {
    if (!engine || sample_rate < 8000 || sample_rate > 192000) return LW_INVALID;
    if (engine->rate && engine->rate != sample_rate) return LW_BUSY;
    engine->rate = sample_rate;
    engine->blend_size = std::max(1u, sample_rate / 200);
    return LW_OK;
}

namespace {
int32_t load_song(SongBundle& song, uint32_t rate, const char* mr, const char* vocal,
                  int64_t offset, const lw_section* sections, uint32_t count) {
    if (count > section_limit || (count && !sections)) return LW_INVALID;
    const bool has_vocal = vocal && *vocal;
    if (!mr || !*mr) {
        if (has_vocal || offset) return LW_INVALID;
        if (count) std::copy_n(sections, count, song.sections.begin());
        song.section_count = count;
        return LW_OK;
    }
    auto backing = open_wav(std::filesystem::u8path(mr));
    if (!backing || backing->sample_rate() != rate) return LW_ASSET_ERROR;
    if (song.initial_frame >= backing->frames()) return LW_INVALID;
    for (uint32_t i = 0; i < count; ++i)
        if (sections[i].start_frame >= sections[i].end_frame ||
            sections[i].end_frame > backing->frames()) return LW_INVALID;
    std::unique_ptr<AudioDecoder> voice;
    if (has_vocal) {
        voice = open_wav(std::filesystem::u8path(vocal));
        if (!voice || voice->sample_rate() != rate) return LW_ASSET_ERROR;
        if (offset <= -int64_t(voice->frames()) ||
            offset >= int64_t(backing->frames())) return LW_INVALID;
    } else if (offset) {
        return LW_INVALID;
    }
    if (count) std::copy_n(sections, count, song.sections.begin());
    song.section_count = count;
    song.stream = std::make_unique<WavStream>(std::move(backing), std::move(voice), offset);
    return song.stream->start(song.initial_frame) ? LW_OK : LW_ASSET_ERROR;
}
}

int32_t lw_engine_prepare_wav_pair(lw_engine* engine, const char* mr, const char* vocal, int64_t offset) {
    if (!engine || !engine->rate || !mr || !*mr) return LW_INVALID;
    engine->reclaim();
    try {
        auto song = std::make_unique<SongBundle>();
        const auto result = load_song(*song, engine->rate, mr, vocal, offset, nullptr, 0);
        if (result != LW_OK) return result;
        engine->discard_commands();
        engine->install_song(song.release(), 0, false);
        engine->reclaim();
        engine->control_epoch_ = engine->safety.load(std::memory_order_acquire);
        engine->control_frames_ = engine->frames();
        engine->control_section_count_ = 0;
        engine->publish();
        return LW_OK;
    } catch (...) {
        return LW_ASSET_ERROR;
    }
}

int32_t lw_engine_stage_wav_pair(lw_engine* engine, const char* mr, const char* vocal,
    int64_t offset, const lw_section* sections, uint32_t count, uint64_t initial_frame,
    float initial_gain, uint32_t start_playing, int32_t pad_root, float pad_fade, uint64_t token) {
    if (!engine || !engine->rate || !valid_gain(initial_gain) || start_playing > 1 ||
        (pad_root != -1 && (pad_root < 24 || pad_root > 84)) || !valid_seconds(pad_fade))
        return LW_INVALID;
    engine->reclaim();
    const auto epoch = engine->safety.load(std::memory_order_acquire);
    if (engine->queued_songs.load(std::memory_order_acquire) >= 2) return LW_QUEUE_FULL;
    try {
        auto song = std::make_unique<SongBundle>();
        song->initial_frame = initial_frame;
        song->vocal_gain = initial_gain;
        song->start_playing = start_playing != 0;
        song->pad_root = pad_root;
        song->pad_fade = pad_fade == 0 ? 0.75f : pad_fade;
        const auto result = load_song(*song, engine->rate, mr, vocal, offset, sections, count);
        if (result != LW_OK) return result;
        if (engine->safety.load(std::memory_order_acquire) != epoch) return LW_LOCKED;
        const auto frames = song->stream ? song->stream->frames() : lw_band_frames(engine->midi_band);
        if (!song->stream) {
            if (initial_frame && initial_frame >= frames) return LW_INVALID;
            for (uint32_t i = 0; i < count; ++i)
                if (sections[i].start_frame >= sections[i].end_frame ||
                    sections[i].end_frame > frames) return LW_INVALID;
        }
        Command cmd{Action::install_song};
        cmd.epoch = epoch;
        cmd.token = token;
        cmd.song = song.release();
        engine->queued_songs.fetch_add(1, std::memory_order_relaxed);
        if (!engine->commands.push(cmd)) {
            engine->queued_songs.fetch_sub(1, std::memory_order_relaxed);
            delete cmd.song;
            return LW_QUEUE_FULL;
        }
        engine->control_epoch_ = epoch;
        engine->control_frames_ = frames;
        engine->control_section_count_ = count;
        return LW_OK;
    } catch (...) {
        return LW_ASSET_ERROR;
    }
}

int32_t lw_engine_set_sections(lw_engine* engine, const lw_section* sections, uint32_t count) {
    if (!engine || (count && !sections) || count > section_limit) return LW_INVALID;
    for (uint32_t i = 0; i < count; ++i)
        if (sections[i].start_frame >= sections[i].end_frame ||
            sections[i].end_frame > engine->frames()) return LW_INVALID;
    if (count) {
        if (!engine->active_song) {
            engine->active_song = new (std::nothrow) SongBundle;
            if (!engine->active_song) return LW_ASSET_ERROR;
        }
        std::copy_n(sections, count, engine->active_song->sections.begin());
    }
    if (engine->active_song) engine->active_song->section_count = count;
    engine->published_sections.store(count, std::memory_order_release);
    engine->control_section_count_ = count;
    engine->loop = no_section;
    engine->has_pending = false;
    return LW_OK;
}

int32_t lw_band_attach(lw_engine* engine, lw_band* band) {
    if (!engine || (band && (!engine->rate || lw_band_rate(band) != engine->rate))) return LW_INVALID;
    if (band == engine->midi_band) return LW_OK;
    if (band && (engine->render_band || !lw_band_claim(band, engine))) return LW_BUSY;
    lw_band_reset_now(engine->midi_band);
    lw_band_release(engine->midi_band);
    engine->midi_band = band;
    if (!engine->stream()) {
        engine->playing = false;
        engine->cursor = 0;
        engine->has_pending = false;
        engine->loop = no_section;
        engine->control_section_count_ = 0;
        if (engine->active_song) engine->active_song->section_count = 0;
        engine->published_sections.store(0, std::memory_order_release);
        engine->control_frames_ = engine->frames();
        engine->published_frames.store(engine->frames(), std::memory_order_release);
        engine->publish();
    }
    return LW_OK;
}

int32_t lw_engine_set_band_hook(lw_engine* engine, lw_band_render render, lw_band_reset reset, void* user) {
    if (!engine || (render && !reset)) return LW_INVALID;
    if (render && engine->midi_band) return LW_BUSY;
    engine->render_band = render;
    engine->reset_band = reset;
    engine->band_user = user;
    return LW_OK;
}

int32_t lw_engine_play(lw_engine* e) { return e && e->rate ? e->submit({Action::play}) : LW_INVALID; }
int32_t lw_engine_pause(lw_engine* e) { return e ? e->submit({Action::pause}) : LW_INVALID; }

int32_t lw_engine_seek_frame(lw_engine* e, uint64_t frame) {
    if (!e) return LW_INVALID;
    e->update_control_limits();
    if (frame >= e->control_frames_) return LW_INVALID;
    Command cmd{Action::seek};
    cmd.first = frame;
    return e->submit(cmd);
}

int32_t lw_engine_queue_section(lw_engine* e, uint32_t index, uint32_t loop, uint64_t frame, uint64_t token) {
    if (!e || loop > 1) return LW_INVALID;
    e->update_control_limits();
    if (index >= e->control_section_count_) return LW_INVALID;
    Command cmd{Action::section};
    cmd.index = index;
    cmd.flag = loop;
    cmd.first = frame;
    cmd.token = token;
    return e->submit(cmd);
}

int32_t lw_engine_cancel_transition(lw_engine* e, uint64_t token) {
    if (!e) return LW_INVALID;
    Command cmd{Action::cancel};
    cmd.token = token;
    return e->submit(cmd);
}

int32_t lw_engine_set_vocal_level(lw_engine* e, float gain, float seconds) {
    if (!e || !valid_gain(gain) || !valid_seconds(seconds)) return LW_INVALID;
    Command cmd{Action::vocal};
    cmd.value = gain;
    cmd.seconds = seconds == 0 ? 1.75f : seconds;
    return e->submit(cmd);
}

int32_t lw_engine_set_vocal_level_immediate(lw_engine* e, float gain, float seconds) {
    if (!e || !valid_gain(gain) || !valid_seconds(seconds) || seconds > 0.5f) return LW_INVALID;
    Command cmd{Action::vocal};
    cmd.value = gain;
    cmd.seconds = seconds;
    return e->submit(cmd);
}

int32_t lw_engine_set_pad(lw_engine* e, uint32_t on, int32_t root, float seconds) {
    if (!e || !e->rate || on > 1 || root < 24 || root > 84 || !valid_seconds(seconds)) return LW_INVALID;
    if (on && (e->safety.load(std::memory_order_acquire) & route_bit)) return LW_LOCKED;
    Command cmd{Action::pad};
    cmd.index = uint32_t(root);
    cmd.flag = on;
    cmd.seconds = seconds == 0 ? 0.75f : seconds;
    return e->submit(cmd);
}

int32_t lw_engine_set_bus(lw_engine* e, uint32_t index, lw_bus bus) {
    if (!e || index >= LW_BUS_COUNT || !valid_gain(bus.fader) ||
        !valid_gain(bus.preset_multiplier) || bus.muted > 1 || bus.solo > 1) return LW_INVALID;
    if (bus.solo && e->live_requested.load(std::memory_order_relaxed)) return LW_LOCKED;
    Command cmd{Action::bus};
    cmd.index = index;
    cmd.bus = bus;
    return e->submit(cmd);
}

int32_t lw_engine_set_live_mode(lw_engine* e, uint32_t live) {
    if (!e || live > 1) return LW_INVALID;
    Command cmd{Action::live};
    cmd.flag = live;
    const auto result = e->submit(cmd);
    if (result == LW_OK) e->live_requested.store(live != 0, std::memory_order_relaxed);
    return result;
}

int32_t lw_engine_mute_backing_keep_pad(lw_engine* e, uint32_t mute) {
    if (!e || mute > 1) return LW_INVALID;
    e->backing_muted.store(mute != 0, std::memory_order_release);
    return LW_OK;
}

void lw_engine_panic_stop(lw_engine* e) {
    if (e) e->safety.fetch_add(2, std::memory_order_acq_rel);
}

void lw_engine_notify_route_lost(lw_engine* e) {
    if (!e) return;
    auto current = e->safety.load(std::memory_order_acquire);
    while (!e->safety.compare_exchange_weak(current, (current + revision_step) | route_bit,
                                             std::memory_order_acq_rel)) {}
}

int32_t lw_engine_confirm_route(lw_engine* e, uint64_t revision) {
    if (!e) return LW_INVALID;
    auto current = e->safety.load(std::memory_order_acquire);
    if ((current >> 32) != revision || !(current & route_bit)) return LW_LOCKED;
    return e->safety.compare_exchange_strong(current, current & ~route_bit,
                                              std::memory_order_acq_rel) ? LW_OK : LW_LOCKED;
}

void lw_engine_render_interleaved(lw_engine* e, float* stereo, uint32_t frames) {
    if (!stereo) return;
    if (!e || !e->rate) {
        std::fill_n(stereo, size_t(frames) * 2, 0.0f);
        return;
    }
    e->observe_safety(e->safety.load(std::memory_order_acquire));
    Command cmd{Action::pause};
    for (uint32_t i = 0; i < 255 && e->commands.pop(cmd); ++i) {
        e->observe_safety(e->safety.load(std::memory_order_acquire));
        e->handle(cmd);
    }
    for (uint32_t base = 0; base < frames;) {
        e->observe_safety(e->safety.load(std::memory_order_acquire));
        auto count = std::min(lw_engine::band_chunk, frames - base);
        const bool midi = e->midi_band && !e->stream();
        if (midi && e->armed && e->playing) count = e->midi_chunk(count);
        const bool midi_ready = midi && e->armed && e->playing;
        const bool dry_ready = midi_ready || (e->armed && e->playing && e->render_band);
        if (dry_ready) {
            float* planes[12];
            for (size_t i = 0; i < e->band_planes.size(); ++i) {
                planes[i] = e->band_planes[i].data();
                std::fill_n(planes[i], count, 0.0f);
            }
            if (midi_ready) lw_band_render_at(e->midi_band, e->cursor, count, planes);
            else e->render_band(e->band_user, count, planes);
        }
        for (uint32_t i = 0; i < count; ++i, ++e->output) {
            e->observe_safety(e->safety.load(std::memory_order_acquire));
            auto sample = e->frame(i, dry_ready, midi_ready);
            if (e->safety.load(std::memory_order_acquire) != e->epoch) sample = {};
            const size_t index = (size_t(base) + i) * 2;
            stereo[index] = std::clamp(sample.left, -1.0f, 1.0f);
            stereo[index + 1] = std::clamp(sample.right, -1.0f, 1.0f);
        }
        base += count;
    }
    e->publish();
}

int32_t lw_engine_poll_event(lw_engine* e, lw_event* event) {
    if (!e) return 0;
    e->reclaim();
    return event && e->events.pop(*event) ? 1 : 0;
}

int32_t lw_engine_get_state(const lw_engine* e, lw_state* state) {
    if (!e || !state) return LW_INVALID;
    const auto safety = e->safety.load(std::memory_order_acquire);
    const bool current = e->published_epoch.load(std::memory_order_acquire) == safety;
    *state = {e->published_output.load(), e->published_cursor.load(), safety >> 32,
              e->published_pad.load(), current && e->published_playing.load(), uint32_t(safety & route_bit),
              current && e->published_pad_on.load(), e->published_gain.load()};
    return LW_OK;
}


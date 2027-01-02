#include "midi_parser.h"
#include "worship_audio_engine.h"
#include <algorithm>
#include <array>
#include <deque>
#include <fstream>
#include <stdexcept>

namespace lw {
namespace {
[[noreturn]] void invalid() { throw std::runtime_error("Invalid or unsupported SMF"); }
struct Reader {
    const uint8_t* pos;
    const uint8_t* end;
    size_t left() const { return size_t(end - pos); }
    uint8_t byte() { if (!left()) invalid(); return *pos++; }
    uint32_t be(unsigned size) {
        uint32_t value = 0;
        while (size--) value = (value << 8) | byte();
        return value;
    }
    uint32_t vlq() {
        uint32_t value = 0;
        for (int i = 0; i < 4; ++i) {
            const auto b = byte();
            value = (value << 7) | (b & 127);
            if (!(b & 128)) return value;
        }
        invalid();
    }
    Reader take(size_t size) {
        if (size > left()) invalid();
        Reader child{pos, pos + size};
        pos += size;
        return child;
    }
};
struct Event {
    uint64_t tick;
    uint32_t track, status, a, b;
};
struct Clock {
    uint64_t ticks = 0, frames = 0, remainder = 0;
    uint32_t tempo = 500000;
    uint32_t rate, ppq;
    uint64_t advance(uint64_t tick) {
        // Divide in bounded pieces and retain fractional frames across tempo changes.
        uint64_t delta = tick - ticks;
        const uint64_t denominator = uint64_t(ppq) * 1000000;
        while (delta) {
            const auto step = std::min(delta, uint64_t{1000000});
            const auto amount = step * tempo * rate + remainder;
            frames += amount / denominator;
            remainder = amount % denominator;
            delta -= step;
        }
        ticks = tick;
        return frames;
    }
};
}

uint32_t gm_bus(uint8_t channel, uint8_t program) {
    if (channel == 9) return LW_DRUMS;
    if (program <= 3) return LW_PIANO;
    if (program >= 24 && program <= 31) return LW_GUITAR;
    if (program >= 32 && program <= 39) return LW_BASS;
    if (program >= 88 && program <= 95) return LW_PAD;
    return LW_KEYS2;
}

MidiSong parse_midi(const std::filesystem::path& path, uint32_t rate) {
    std::ifstream file(path, std::ios::binary | std::ios::ate);
    const auto size = file.tellg();
    if (size < 14 || size > 8 * 1024 * 1024) invalid();
    std::vector<uint8_t> bytes(static_cast<size_t>(size));
    file.seekg(0);
    if (!file.read(reinterpret_cast<char*>(bytes.data()), std::streamsize(bytes.size()))) invalid();
    Reader input{bytes.data(), bytes.data() + bytes.size()};
    if (input.be(4) != 0x4d546864) invalid();
    auto header = input.take(input.be(4));
    const auto format = header.be(2), count = header.be(2), ppq = header.be(2);
    if (format > 1 || !count || count > 256 || (format == 0 && count != 1) ||
        !ppq || ppq >= 0x8000) invalid();

    MidiSong song;
    song.tracks.resize(count);
    std::vector<Event> events;
    uint64_t final_tick = 0;
    for (uint32_t track = 0; track < count; ++track) {
        if (input.be(4) != 0x4d54726b) invalid();
        auto data = input.take(input.be(4));
        uint64_t tick = 0;
        uint8_t running = 0;
        bool ended = false;
        while (data.left()) {
            tick += data.vlq();
            if (tick > 1000000000) invalid();
            auto status = data.byte();
            if (status < 128) {
                --data.pos;
                if (!running) invalid();
                status = running;
            }
            if (status < 0xf0) {
                running = status;
                const auto kind = status & 0xf0;
                const auto a = data.byte();
                const auto b = kind == 0xc0 || kind == 0xd0 ? uint8_t{0} : data.byte();
                if ((a | b) & 128) invalid();
                if (kind == 0x80 || kind == 0x90 || kind == 0xc0 || (kind == 0xb0 && a == 64))
                    events.push_back({tick, track, status, a, b});
            } else {
                running = 0;
                if (status == 0xff) {
                    const auto code = data.byte();
                    auto payload = data.take(data.vlq());
                    if (code == 0x2f) {
                        if (payload.left() || data.left()) invalid();
                        ended = true;
                    } else if (code == 3) {
                        if (payload.left() > 4096) invalid();
                        song.tracks[track].name.assign(reinterpret_cast<const char*>(payload.pos), payload.left());
                    } else if (code == 0x51) {
                        if (payload.left() != 3) invalid();
                        const auto tempo = payload.be(3);
                        if (!tempo) invalid();
                        events.push_back({tick, track, 0x151, tempo, 0});
                    } else if (code == 0x58) {
                        if (payload.left() != 4) invalid();
                        const auto n = payload.byte(), power = payload.byte();
                        if (!n || power > 7) invalid();
                        events.push_back({tick, track, 0x158, n, uint32_t{1} << power});
                    }
                } else if (status == 0xf0 || status == 0xf7) {
                    data.take(data.vlq());
                } else invalid();
            }
            if (events.size() > 250000) invalid();
        }
        if (!ended) invalid();
        final_tick = std::max(final_tick, tick);
    }
    std::stable_sort(events.begin(), events.end(), [](const auto& a, const auto& b) { return a.tick < b.tick; });
    Clock clock{0, 0, 0, 500000, rate, ppq};
    std::array<uint8_t, 16> programs{};
    std::array<bool, 16> sustain{};
    std::array<std::vector<size_t>, 16> held;
    std::array<std::deque<size_t>, 16 * 128> keys;
    std::vector<bool> classified(count);
    auto end_note = [&](size_t index, uint64_t frame) {
        auto& note = song.notes[index];
        note.end = std::max(note.start + 1, frame);
    };
    for (const auto& e : events) {
        const auto frame = clock.advance(e.tick);
        if (e.status == 0x151) {
            song.tempos.push_back({e.tick, e.a});
            clock.tempo = e.a;
            continue;
        }
        if (e.status == 0x158) {
            song.meters.push_back({e.tick, e.a, e.b});
            continue;
        }
        const auto channel = uint8_t(e.status & 15);
        const auto kind = e.status & 0xf0;
        auto& key = keys[channel * 128 + e.a];
        if (kind == 0xc0 || kind == 0xb0) {
            song.controls.push_back({e.tick, e.track, channel, uint8_t(kind), uint8_t(kind == 0xc0 ? e.a : e.b)});
            if (kind == 0xc0) {
                programs[channel] = uint8_t(e.a);
                if (!classified[e.track]) song.tracks[e.track].bus = gm_bus(channel, programs[channel]);
            } else {
                const bool down = channel != 9 && e.b >= 64;
                if (!down) {
                    for (const auto index : held[channel]) end_note(index, frame);
                    held[channel].clear();
                }
                sustain[channel] = down;
            }
        } else if (kind == 0x90 && e.b) {
            if (!classified[e.track]) {
                song.tracks[e.track].bus = gm_bus(channel, programs[channel]);
                classified[e.track] = true;
            }
            key.push_back(song.notes.size());
            song.notes.push_back({frame, 0, e.track, channel, programs[channel], uint8_t(e.a), uint8_t(e.b)});
        } else if (!key.empty()) {
            const auto index = key.front();
            key.pop_front();
            if (sustain[channel]) held[channel].push_back(index);
            else end_note(index, frame);
        }
    }
    const auto end_frame = clock.advance(final_tick);
    song.total_frames = end_frame;
    for (size_t i = 0; i < song.notes.size(); ++i) {
        if (!song.notes[i].end) end_note(i, end_frame);
        song.total_frames = std::max(song.total_frames, song.notes[i].end);
    }
    return song;
}
}

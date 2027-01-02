#pragma once
#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>

namespace lw {
struct MidiNote {
    uint64_t start, end;
    uint32_t track;
    uint8_t channel, program, key, velocity;
};
struct MidiTempo { uint64_t tick; uint32_t microseconds; };
struct MidiMeter { uint64_t tick; uint32_t numerator, denominator; };
struct MidiControl { uint64_t tick; uint32_t track; uint8_t channel, code, value; };
struct MidiTrack { std::string name; uint32_t bus = 4; };
struct MidiSong {
    uint64_t total_frames = 0;
    std::vector<MidiTrack> tracks;
    std::vector<MidiTempo> tempos;
    std::vector<MidiMeter> meters;
    std::vector<MidiControl> controls;
    std::vector<MidiNote> notes;
};
uint32_t gm_bus(uint8_t channel, uint8_t program);
MidiSong parse_midi(const std::filesystem::path&, uint32_t rate);
}

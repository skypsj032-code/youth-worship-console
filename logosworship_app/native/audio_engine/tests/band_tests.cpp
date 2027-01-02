#include "worship_audio_engine.h"
#include "../src/midi_parser.h"
#include <algorithm>
#include <cmath>
#include <cstddef>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <vector>

namespace {
using Bytes = std::vector<uint8_t>;
#define CHECK(expr) do { if (!(expr)) throw std::runtime_error(#expr); } while (false)
constexpr uint32_t rate = 8000;
void append(Bytes& to, const Bytes& from) { to.insert(to.end(), from.begin(), from.end()); }
void chunk(Bytes& to, const Bytes& id, const Bytes& data) {
    append(to, id);
    for (int shift : {24, 16, 8, 0}) to.push_back(uint8_t(data.size() >> shift));
    append(to, data);
}
struct Fixture {
    std::string path;
    Fixture(const char* name, const std::vector<Bytes>& tracks) : path(name) {
        Bytes bytes;
        chunk(bytes, {'M','T','h','d'}, {0, uint8_t(tracks.size() > 1), 0, uint8_t(tracks.size()), 0, 96});
        for (const auto& track : tracks) chunk(bytes, {'M','T','r','k'}, track);
        std::ofstream out(path, std::ios::binary);
        CHECK(out.write(reinterpret_cast<const char*>(bytes.data()), std::streamsize(bytes.size())));
    }
    ~Fixture() { std::error_code ec; std::filesystem::remove(path, ec); }
};
Bytes part(uint8_t channel, uint8_t program, uint8_t key, bool sustain = false) {
    Bytes track{0, 0xff, 3, 3, 0xed, 0x94, 0xbc, 0, uint8_t(0xc0 | channel), program};
    if (sustain) append(track, {0, uint8_t(0xb0 | channel), 64, 127});
    append(track, {0, uint8_t(0x90 | channel), key, 100, 48, key, 0});
    if (sustain) append(track, {96, uint8_t(0xb0 | channel), 64, 0});
    append(track, {0, 0xff, 0x2f, 0});
    return track;
}
struct Player {
    std::unique_ptr<lw_band, decltype(&lw_band_destroy)> band{lw_band_create(rate), lw_band_destroy};
    std::unique_ptr<lw_engine, decltype(&lw_engine_destroy)> engine{lw_engine_create(), lw_engine_destroy};
    explicit Player(const Fixture& fixture, bool attach = true) {
        CHECK(band && engine && lw_engine_open(engine.get(), rate) == LW_OK);
        CHECK(lw_band_load_midi(band.get(), fixture.path.c_str()) == LW_OK);
        if (attach) connect();
    }
    void connect() { CHECK(lw_band_attach(engine.get(), band.get()) == LW_OK); }
    std::vector<float> render(uint32_t frames) {
        std::vector<float> data(size_t(frames) * 2);
        lw_engine_render_interleaved(engine.get(), data.data(), frames);
        return data;
    }
    lw_state state() {
        lw_state s{};
        CHECK(lw_engine_get_state(engine.get(), &s) == LW_OK);
        return s;
    }
    lw_band_info info() {
        lw_band_info s{};
        CHECK(lw_band_get_info(band.get(), &s) == LW_OK);
        return s;
    }
    void play() { CHECK(lw_engine_play(engine.get()) == LW_OK); }
};
bool silent(const std::vector<float>& values) {
    return std::all_of(values.begin(), values.end(), [](float sample) { return sample == 0.0f; });
}
void parser_and_mixer() {
    Fixture midi("band-mix.mid", {
        {0,0xff,0x51,3,7,0xa1,0x20, 0,0xff,0x58,4,4,2,24,8,
         96,0xff,0x51,3,15,0x42,0x40, 0,0xff,0x58,4,3,3,24,8, 96,0xff,0x2f,0},
        part(0,0,60,true), part(1,32,43), part(9,0,38), part(2,24,62),
        part(3,88,64), part(4,8,66), part(5,56,68), part(6,100,70)});
    const auto parsed = lw::parse_midi(midi.path, rate);
    CHECK(parsed.tracks[1].name == "\xed\x94\xbc");
    CHECK(parsed.tempos[1].tick == 96 && parsed.tempos[1].microseconds == 1000000);
    CHECK(parsed.meters[1].numerator == 3 && parsed.meters[1].denominator == 8);
    CHECK(parsed.notes[0].end == 8000 && parsed.notes[1].end == 2000);
    CHECK(parsed.notes[2].channel == 9 && parsed.notes[2].key == 38);
    CHECK(std::count_if(parsed.controls.begin(), parsed.controls.end(),
        [](auto item) { return item.code == 0xb0 && item.track == 1; }) == 2);
    Player all(midi), muted(midi), melodic(midi), drums(midi);
    const auto info = all.info();
    CHECK(info.total_frames == 12000 && info.track_count == 9 && info.note_count == 8);
    CHECK(info.initial_bpm == 120 && info.numerator == 4 && info.denominator == 4);
    CHECK(info.tempo_changes == 2 && info.time_sig_changes == 2);
    const uint32_t buses[]{LW_PIANO,LW_BASS,LW_DRUMS,LW_GUITAR,LW_PAD,LW_KEYS2,LW_KEYS2,LW_KEYS2};
    uint32_t bus = 0;
    for (uint32_t i = 0; i < 8; ++i) {
        CHECK(lw_band_get_track_bus(all.band.get(), i + 1, &bus) == LW_OK && bus == buses[i]);
    }
    CHECK(lw_band_set_track_bus(all.band.get(), 8, LW_PAD) == LW_OK);
    CHECK(lw_band_get_track_bus(all.band.get(), 8, &bus) == LW_OK && bus == LW_PAD);
    CHECK(lw_band_set_track_bus(all.band.get(), 8, LW_KEYS2) == LW_OK);
    CHECK(lw_engine_set_bus(muted.engine.get(), LW_DRUMS, {1,1,1,0}) == LW_OK);
    for (uint32_t i = 0; i < LW_BUS_COUNT; ++i) {
        if (i != LW_DRUMS) CHECK(lw_engine_set_bus(drums.engine.get(), i, {1,1,1,0}) == LW_OK);
        if (i != LW_PIANO && i != LW_BASS) CHECK(lw_engine_set_bus(melodic.engine.get(), i, {1,1,1,0}) == LW_OK);
    }
    all.play(); muted.play(); drums.play(); melodic.play();
    const auto full = all.render(256), without = muted.render(256), only = drums.render(256);
    CHECK(!silent(only) && !silent(without) && !silent(melodic.render(256)));
    for (size_t i = 0; i < full.size(); ++i)
        CHECK(std::abs(full[i] - (without[i] + only[i])) < 0.000001f);
    Player drum_reference(midi);
    for (uint32_t i = 1; i < LW_BUS_COUNT; ++i)
        CHECK(lw_engine_set_bus(drum_reference.engine.get(), i, {1,1,1,0}) == LW_OK);
    drum_reference.play();
    CHECK(drum_reference.render(256) == only);
    CHECK(lw_band_set_transpose(drums.band.get(), 5) == LW_OK);
    CHECK(drums.render(256) == drum_reference.render(256));
    CHECK(lw_band_set_transpose(all.band.get(), 5) == LW_OK);
    CHECK(all.info().transpose == 5);
    CHECK(lw_band_set_transpose(all.band.get(), 13) == LW_INVALID);
    const lw_section sections[]{{1000, 1003}};
    CHECK(lw_engine_set_sections(all.engine.get(), sections, 1) == LW_OK);
    CHECK(lw_engine_seek_frame(all.engine.get(), 900) == LW_OK);
    const auto apply = all.state().output_frame + 2;
    CHECK(lw_engine_queue_section(all.engine.get(), 0, 1, apply, 123) == LW_OK);
    all.render(10);
    CHECK(all.state().song_frame == 1002);
    lw_event event{};
    CHECK(lw_engine_poll_event(all.engine.get(), &event) == 1);
    CHECK(event.type == LW_SECTION_APPLIED && event.output_frame == apply && event.song_frame == 1000);
    CHECK(lw_engine_pause(all.engine.get()) == LW_OK);
    CHECK(silent(all.render(100)) && all.state().song_frame == 1002);
    all.play();
    CHECK(!silent(all.render(1)));
    lw_engine_panic_stop(all.engine.get());
    CHECK(silent(all.render(1)) && all.info().active_voices == 0);
    all.play();
    all.render(5);
    lw_engine_notify_route_lost(all.engine.get());
    CHECK(silent(all.render(1)) && all.info().active_voices == 0);
}
struct HookProbe {
    uint32_t piano = 0, drum = 0, blocks = 0, resets = 0;
    static void note(void* user, uint32_t, uint32_t, uint32_t bus, uint32_t, uint32_t key, uint32_t velocity) {
        if (!velocity) return;
        auto& self = *static_cast<HookProbe*>(user);
        if (bus == LW_PIANO) self.piano = key;
        if (bus == LW_DRUMS) self.drum = key;
    }
    static void render(void* user, uint32_t frames, float* const dry[12]) {
        auto& self = *static_cast<HookProbe*>(user);
        ++self.blocks;
        std::fill_n(dry[LW_PIANO * 2], frames, 0.25f);
    }
    static void reset(void* user) { ++static_cast<HookProbe*>(user)->resets; }
};
void provider() {
    Fixture midi("band-hook.mid", {part(0,0,60), part(9,0,38)});
    HookProbe probe;
    Player player(midi, false);
    const lw_band_sf2_hook hook{HookProbe::note, HookProbe::render, HookProbe::reset};
    CHECK(lw_band_set_sf2_hook(player.band.get(), &hook, &probe) == LW_OK);
    player.connect();
    player.play();
    CHECK(!silent(player.render(300)) && probe.blocks == 2 && probe.piano == 60 && probe.drum == 38);
    CHECK(lw_band_set_transpose(player.band.get(), 7) == LW_OK);
    player.render(1);
    CHECK(probe.piano == 67 && probe.drum == 38);
    const auto before = probe.resets;
    lw_engine_panic_stop(player.engine.get());
    CHECK(silent(player.render(1)) && probe.resets == before + 1);
}
void expression_and_limits() {
    Bytes chord{0, 0x90, 0, 100};
    for (uint8_t key = 1; key < 60; ++key) append(chord, {0,key,100});
    append(chord, {96,0xff,0x2f,0});
    Fixture midi("band-expression.mid", {chord});
    Player plain(midi), human(midi), repeat(midi);
    plain.play(); human.play(); repeat.play();
    CHECK(lw_band_set_humanize(human.band.get(), 1) == LW_OK);
    CHECK(lw_band_set_humanize(repeat.band.get(), 1) == LW_OK);
    const auto unmodified = plain.render(256);
    const auto modified = human.render(256);
    CHECK(modified != unmodified && modified == repeat.render(256));
    CHECK(plain.info().active_voices == 48 && plain.info().polyphony_limit == 48);
    CHECK(lw_band_set_polyphony_limit(plain.band.get(), 8) == LW_OK);
    plain.render(1);
    CHECK(plain.info().active_voices == 8);
    Player sweep(midi);
    for (uint32_t i = 1; i < LW_BUS_COUNT; ++i)
        CHECK(lw_engine_set_bus(sweep.engine.get(), i, {1,1,1,0}) == LW_OK);
    sweep.play();
    CHECK(silent(sweep.render(16)));
    CHECK(lw_band_trigger_buildup(sweep.band.get(), 0.1f) == LW_OK);
    CHECK(!silent(sweep.render(128)));
    lw_engine_panic_stop(sweep.engine.get());
    CHECK(silent(sweep.render(1)));
    sweep.play();
    CHECK(silent(sweep.render(128)));
}
}
int main() {
    static_assert(sizeof(lw_band_info) == 48 && alignof(lw_band_info) == 8);
    try {
        parser_and_mixer();
        expression_and_limits();
        provider();
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}

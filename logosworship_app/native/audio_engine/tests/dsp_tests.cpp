#include "worship_audio_engine.h"
#include "../src/wav_stream.h"

#include <algorithm>
#include <chrono>
#include <thread>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
constexpr uint32_t rate = 8000;
constexpr uint32_t fade_frames = 14000;
void require(bool pass, const char* reason) { if (!pass) throw std::runtime_error(reason); }
void ok(int32_t status) { require(status == LW_OK, "unexpected C ABI status"); }

void number(std::ostream& file, uint32_t value, unsigned size) {
    for (unsigned i = 0; i < size; ++i) file.put(char((value >> (8 * i)) & 255));
}

void wav(const std::string& path, const std::vector<float>& signal,
         unsigned bits = 16, unsigned channels = 1, uint32_t hz = rate) {
    std::ofstream file(path, std::ios::binary);
    const auto width = bits / 8;
    const auto bytes = uint32_t(signal.size()) * width * channels;
    file.write("RIFF", 4); number(file, 36 + bytes + (bytes & 1), 4);
    file.write("WAVEfmt ", 8); number(file, 16, 4);
    number(file, bits == 32 ? 3 : 1, 2); number(file, channels, 2);
    number(file, hz, 4); number(file, hz * channels * width, 4);
    number(file, channels * width, 2); number(file, bits, 2);
    file.write("data", 4); number(file, bytes, 4);
    for (float value : signal) {
        uint32_t word;
        if (bits == 32) std::memcpy(&word, &value, sizeof(value));
        else word = uint32_t(int32_t(value * float(1u << (bits - 1))));
        for (unsigned channel = 0; channel < channels; ++channel) number(file, word, width);
    }
    if (bytes & 1) file.put(0);
    require(bool(file), "fixture write");
}

struct Fixture {
    std::string mr, voice;
    std::unique_ptr<lw_engine, decltype(&lw_engine_destroy)> engine{lw_engine_create(), lw_engine_destroy};
    explicit Fixture(const std::string& test) : mr(test + "_mr.wav"), voice(test + "_voice.wav") {
        require(bool(engine), "create");
        ok(lw_engine_open(engine.get(), rate));
    }

    ~Fixture() {
        std::error_code error;
        std::filesystem::remove(mr, error);
        std::filesystem::remove(voice, error);
    }

    lw_engine* get() { return engine.get(); }
    void prepare(bool paired = true, int64_t offset = 0) {
        ok(lw_engine_prepare_wav_pair(get(), mr.c_str(), paired ? voice.c_str() : nullptr, offset));
    }
    void constant(float backing, float vocal = 0, uint32_t length = 60000) {
        wav(mr, std::vector<float>(length, backing));
        wav(voice, std::vector<float>(length, vocal));
        prepare();
    }
    std::vector<float> render(uint32_t count) {
        std::vector<float> samples(size_t(count) * 2);
        lw_engine_render_interleaved(get(), samples.data(), count);
        return samples;
    }
    lw_state state() {
        lw_state value{};
        ok(lw_engine_get_state(get(), &value));
        return value;
    }
};

bool silent(const std::vector<float>& samples) {
    return std::all_of(samples.begin(), samples.end(), [](float value) { return value == 0; });
}

void sync_test() {
    Fixture f("sync");
    constexpr uint64_t start = 95, length = 143;
    std::vector<float> signal(512), vocal(signal.size());
    for (size_t i = 0; i < signal.size(); ++i) {
        signal[i] = float(int(i * 23 % 97) - 48) / 256;
        vocal[i] = -signal[i];
    }
    wav(f.mr, signal); wav(f.voice, vocal);
    f.prepare();
    ok(lw_engine_set_vocal_level(f.get(), 1, 0));
    ok(lw_engine_play(f.get()));
    f.render(fade_frames);
    ok(lw_engine_pause(f.get()));
    ok(lw_engine_seek_frame(f.get(), 0));
    ok(lw_engine_play(f.get()));
    const lw_section section{start, start + length};
    ok(lw_engine_set_sections(f.get(), &section, 1));
    const auto boundary = f.state().output_frame + 11;
    ok(lw_engine_queue_section(f.get(), 0, 1, boundary, 41));
    for (auto count : {53u, 279u, 1110u}) {
        require(silent(f.render(count)), "MR + inverted vocal must cancel at every sample");
    }
    require(f.state().song_frame == start + (1442 - 11) % length, "ten loop periods");
    lw_event event{};
    require(lw_engine_poll_event(f.get(), &event) == 1 && event.type == LW_SECTION_APPLIED &&
            event.output_frame == boundary && event.song_frame == start && event.token == 41,
            "exact section frame and event");
}

void vocal_test() {
    Fixture f("vocal");
    f.constant(0.125f, 0.5f);
    ok(lw_engine_play(f.get()));
    const auto first = f.render(1);
    ok(lw_engine_set_vocal_level(f.get(), 1, 0));
    auto rising = f.render(7000);
    require(std::is_sorted(rising.begin(), rising.end()), "first ramp monotonic");
    require(std::abs(rising.back() - 0.375f) < 0.0001f, "half ramp");
    ok(lw_engine_set_vocal_level(f.get(), 0.35f, 1.75f));
    auto falling = f.render(fade_frames);
    require(std::is_sorted(falling.rbegin(), falling.rend()), "retarget ramp monotonic");
    require(std::abs(falling.back() - 0.3f) < 0.0001f, "guide endpoint");
    require(std::abs(falling.front() - rising.back()) < 0.00001f, "continuous retarget");
    ok(lw_engine_set_vocal_level(f.get(), 1, 1.75f));
    auto full = f.render(7000);
    std::this_thread::sleep_for(std::chrono::milliseconds(25));
    auto last = f.render(7000);
    full.insert(full.end(), last.begin(), last.end());
    require(std::is_sorted(full.begin(), full.end()) && full.back() == 0.625f, "AR endpoint");
    for (const auto* span : {&rising, &falling, &full}) {
        for (size_t i = 2; i < span->size(); i += 2)
            require(std::abs((*span)[i] - (*span)[i - 2]) < 0.0001f, "maximum ramp step");
    }
    ok(lw_engine_set_vocal_level(f.get(), 0.35f, 1.75f));
    std::this_thread::sleep_for(std::chrono::milliseconds(25));
    auto from_full = f.render(6000);
    std::this_thread::sleep_for(std::chrono::milliseconds(25));
    auto to_guide = f.render(8000);
    from_full.insert(from_full.end(), to_guide.begin(), to_guide.end());
    require(std::is_sorted(from_full.rbegin(), from_full.rend()) &&
            std::abs(from_full.back() - 0.3f) < 0.0001f, "AR to guide over 1.75 seconds");
    require(first.back() == 0.125f, "MR endpoint");
}

void begin_pad(Fixture& f) {
    ok(lw_engine_play(f.get()));
    ok(lw_engine_set_pad(f.get(), 1, 48, 0.05f));
}

void pad_test() {
    Fixture a("pad_a"), b("pad_b");
    begin_pad(a); begin_pad(b);
    require(a.render(600) == b.render(600), "pad deterministic");
    ok(lw_engine_set_pad(a.get(), 1, 48, 0.05f));
    require(a.render(240) == b.render(240), "same key preserves phase and gain");
    ok(lw_engine_set_pad(a.get(), 1, 55, 0.05f));
    auto crossing = a.render(100);
    require(crossing != b.render(100) && !silent(crossing), "two voices overlap");
    ok(lw_engine_set_pad(a.get(), 0, 55, 0.05f));
    a.render(80);
    ok(lw_engine_set_pad(a.get(), 1, 57, 0.05f));
    a.render(900);
    require(a.state().pad_generation == 5 && a.state().pad_on && !silent(a.render(300)),
            "old release cannot silence newer pad");
    lw_event event{};
    uint64_t latest = 0;
    while (lw_engine_poll_event(a.get(), &event))
        if (event.type == LW_PAD_SETTLED) latest = event.token;
    require(latest == 5, "latest pad generation settled");
}

void safety_test() {
    Fixture f("safety"), reference("safety_ref");
    f.constant(0.25f, 0.25f);
    begin_pad(f); begin_pad(reference);
    require(f.render(500) != reference.render(500), "backing adds to pad");
    ok(lw_engine_mute_backing_keep_pad(f.get(), 1));
    auto pad = f.render(128);
    require(pad == reference.render(128) && !silent(pad), "only pad survives mute");
    lw_engine_panic_stop(f.get());
    require(silent(f.render(128)) && !f.state().pad_on, "panic exact zero from first frame");
}

void route_test() {
    Fixture f("route");
    f.constant(0.25f);
    begin_pad(f);
    f.render(123);
    lw_engine_notify_route_lost(f.get());
    require(lw_engine_play(f.get()) == LW_LOCKED && silent(f.render(16)), "route lock");
    auto state = f.state();
    require(state.route_revision == 1 && state.song_frame == 123, "revision and position");
    require(lw_engine_confirm_route(f.get(), 0) == LW_LOCKED, "reject stale route");
    ok(lw_engine_confirm_route(f.get(), 1));
    require(silent(f.render(71)) && f.state().song_frame == 123, "confirm stays silent");
    ok(lw_engine_play(f.get()));
    require(f.render(1).back() == 0.25f && f.state().song_frame == 124, "explicit resume");
    lw_engine_notify_route_lost(f.get());
    ok(lw_engine_confirm_route(f.get(), 2));
    require(silent(f.render(1)), "confirm before next callback still stops");
}

void render_buses(void*, uint32_t frames, float* const dry[12]) {
    for (unsigned bus = 0; bus < LW_BUS_COUNT; ++bus)
        for (uint32_t frame = 0; frame < frames; ++frame)
            dry[bus * 2][frame] = dry[bus * 2 + 1][frame] = float(1u << bus) / 128;
}
void reset_buses(void*) {}
void buses_test() {
    Fixture f("buses");
    ok(lw_engine_set_band_hook(f.get(), render_buses, reset_buses, nullptr));
    ok(lw_engine_set_bus(f.get(), LW_DRUMS, {1, 1, 1, 1}));
    ok(lw_engine_set_bus(f.get(), LW_BASS, {0.5f, 0.5f, 0, 1}));
    ok(lw_engine_play(f.get()));
    require(f.render(1).back() == 0.5f / 128, "muted solo cannot pass");
    ok(lw_engine_set_live_mode(f.get(), 1));
    require(lw_engine_set_bus(f.get(), LW_BASS, {1, 1, 0, 1}) == LW_LOCKED, "live rejects solo");
    ok(lw_engine_set_bus(f.get(), LW_DRUMS, {1, 0.75f, 1, 0}));
    require(f.render(1).back() == 60.5f / 128, "live clears solo and preset leaves mute intact");
    ok(lw_engine_mute_backing_keep_pad(f.get(), 1));
    require(f.render(1).back() == 32.0f / 128, "band pad alone");
}

void streaming_test() {
    Fixture f("streaming");
    std::vector<float> signal(120000, 0.125f);
    std::fill(signal.begin() + 90000, signal.end(), 0.25f);
    wav(f.mr, signal);
    f.prepare(false);
    const lw_section section{95000, 97000};
    ok(lw_engine_set_sections(f.get(), &section, 1));
    ok(lw_engine_play(f.get()));
    f.render(1);
    ok(lw_engine_queue_section(f.get(), 0, 1, f.state().output_frame + 13, 88));
    f.render(1);
    uint64_t reached = 0;
    for (int attempt = 0; attempt < 100 && reached < section.start_frame; ++attempt) {
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
        f.render(64);
        reached = f.state().song_frame;
    }
    require(reached >= section.start_frame && reached < section.end_frame, "disk-backed distant section");
    const auto output = f.render(128);
    require(output.back() == 0.25f, "preroll has correct distant PCM");
    ok(lw_engine_queue_section(f.get(), 0, 0, f.state().output_frame + 2000, 89));
    ok(lw_engine_cancel_transition(f.get(), 89));
    f.render(2);
    lw_event event{};
    bool cancelled = false;
    while (lw_engine_poll_event(f.get(), &event))
        if (event.type == LW_SECTION_CANCELLED && event.token == 89) cancelled = true;
    require(cancelled, "cancel scheduled transition");
}

void immediate_test() {
    Fixture f("immediate");
    f.constant(0.125f, 0.5f);
    ok(lw_engine_play(f.get()));
    ok(lw_engine_set_vocal_level_immediate(f.get(), 1, 0));
    require(f.render(1).back() == 0.625f, "immediate first frame");
    ok(lw_engine_set_vocal_level_immediate(f.get(), 0.35f, 0.02f));
    const auto samples = f.render(160);
    require(std::is_sorted(samples.rbegin(), samples.rend()) && samples.front() > 0.624f &&
            std::abs(samples.back() - 0.3f) < 0.00001f, "20 ms antizipper ramp");
    require(lw_engine_set_vocal_level_immediate(f.get(), 1, 0.51f) == LW_INVALID,
            "reject long immediate smoothing");
    ok(lw_engine_set_vocal_level(f.get(), 0, 0.1f));
    require(f.render(800).back() == 0.125f, "ordinary setter accepts short ramp");
}

void pad_only_test() {
    Fixture f("pad_only");
    auto* unopened = lw_engine_create();
    require(lw_engine_set_pad(unopened, 1, 48, 0.01f) == LW_INVALID, "unopened pad");
    lw_engine_destroy(unopened);
    ok(lw_engine_set_pad(f.get(), 1, 48, 0.01f));
    require(!silent(f.render(200)) && !f.state().playing && f.state().song_frame == 0,
            "pad before play without advancing transport");
    lw_engine_panic_stop(f.get());
    require(silent(f.render(128)), "panic kills only pad");
    lw_engine_notify_route_lost(f.get());
    require(lw_engine_set_pad(f.get(), 1, 50, 0.01f) == LW_LOCKED, "locked pad");
    ok(lw_engine_confirm_route(f.get(), f.state().route_revision));
    require(silent(f.render(100)), "confirm does not resume pad");
    ok(lw_engine_set_pad(f.get(), 1, 50, 0.01f));
    require(!silent(f.render(150)) && !f.state().playing, "explicit pad after confirmation");
}

void stage_test() {
    Fixture f("stage"), next("stage_next"), reference("stage_ref");
    f.constant(0);
    wav(next.mr, std::vector<float>(120000, 0.25f));
    wav(next.voice, std::vector<float>(120000, 0.5f));
    ok(lw_engine_set_band_hook(f.get(), render_buses, reset_buses, nullptr));
    // Keep the hook connected but silent until the backing test has finished.
    for (uint32_t b = 0; b < LW_BUS_COUNT - 1; ++b) ok(lw_engine_set_bus(f.get(), b, {1, 1, 1, 0}));
    ok(lw_engine_set_pad(f.get(), 1, 48, 0.025f));
    ok(lw_engine_set_pad(reference.get(), 1, 48, 0.025f));
    require(f.render(400) == reference.render(400), "reference pad phase");
    const lw_section section{90000, 91000};
    require(lw_engine_stage_wav_pair(f.get(), "missing.wav", nullptr, 0,
            nullptr, 0, 0, 0, 0, -1, 0, 8) == LW_ASSET_ERROR, "missing WAV staging");
    require(lw_engine_stage_wav_pair(f.get(), next.mr.c_str(), nullptr, 0,
            &section, 1, 120000, 0, 0, -1, 0, 9) == LW_INVALID, "invalid initial frame");
    require(f.render(30) == reference.render(30) && f.state().song_frame == 0,
            "failed staging preserves pad and cursor");
    ok(lw_engine_stage_wav_pair(f.get(), next.mr.c_str(), next.voice.c_str(), 0,
        &section, 1, 90000, 0.35f, 0, 48, 0.025f, 10));
    ok(lw_engine_seek_frame(f.get(), 90005));
    ok(lw_engine_queue_section(f.get(), 0, 0, f.state().output_frame + 1000, 11));
    require(f.render(90) == reference.render(90), "same-key stage keeps phase");
    require(f.state().song_frame == 90005 && f.state().vocal_gain == 0.35f, "staged FIFO metadata");
    require(lw_engine_reclaim_retired(f.get()) == 1, "retired backing reclaimed");
    lw_event event{};
    bool swapped = false;
    while (lw_engine_poll_event(f.get(), &event))
        if (event.type == LW_SONG_SWAPPED && event.token == 10 && event.song_frame == 90000) swapped = true;
    require(swapped, "swap event and token");

    ok(lw_engine_stage_wav_pair(f.get(), next.mr.c_str(), nullptr, 0,
        &section, 1, 90000, 0, 0, 55, 0.025f, 20));
    const auto crossing = f.render(100);
    require(!silent(crossing) && crossing != reference.render(100) && f.state().pad_on,
            "new key crossfades with no transport start");

    ok(lw_engine_stage_wav_pair(f.get(), nullptr, "", 0, nullptr, 0, 0, 0, 1, -1, 0, 30));
    require(lw_engine_seek_frame(f.get(), 0) == LW_INVALID, "no WAV frames after null staging");
    require(!silent(f.render(256)) && f.state().playing && f.state().pad_on, "band-only stage keeps pad");
    require(lw_engine_reclaim_retired(f.get()) == 1, "band swap retires the WAV stream");
    ok(lw_engine_stage_wav_pair(f.get(), next.mr.c_str(), nullptr, 0,
        &section, 1, 90000, 0, 1, 60, 0.025f, 40));
    lw_engine_panic_stop(f.get());
    require(silent(f.render(1)), "panic discards queued swap");
    require(lw_engine_reclaim_retired(f.get()) == 1, "discarded stage reclaimed");
    require(lw_engine_seek_frame(f.get(), 90000) == LW_INVALID, "discarded stage limits reset");

    Fixture transport("stage_audio");
    transport.constant(0.125f);
    ok(lw_engine_play(transport.get()));
    require(transport.render(1).back() == 0.125f, "old MR is playing");
    ok(lw_engine_stage_wav_pair(transport.get(), next.mr.c_str(), next.voice.c_str(), 0,
        &section, 1, 90000, 0.5f, 1, -1, 0, 50));
    const auto swapped_audio = transport.render(80);
    require(swapped_audio.front() == 0.125f && swapped_audio.back() == 0.5f &&
            transport.state().song_frame == 90080, "live crossfade to distance-prefilled MR and vocal");
    for (uint64_t token : {60u, 61u}) ok(lw_engine_stage_wav_pair(transport.get(),
        nullptr, nullptr, 0, nullptr, 0, 0, 0, 0, -1, 0, token));
    require(lw_engine_stage_wav_pair(transport.get(), nullptr, nullptr, 0, nullptr, 0,
        0, 0, 0, -1, 0, 62) == LW_QUEUE_FULL, "bounded pending song count");
    // Destroy with two unconsumed bundles to cover the control-side teardown.
}

struct BandProbe {
    lw_engine* engine;
    unsigned calls = 0, stop_on = 0;
    std::array<uint32_t, 4> frames{};
};
void probe_render(void* user, uint32_t count, float* const dry[12]) {
    auto& probe = *static_cast<BandProbe*>(user);
    probe.frames[probe.calls++] = count;
    std::fill_n(dry[0], count, 0.25f);
    std::fill_n(dry[1], count, 0.25f);
    if (probe.calls == probe.stop_on) lw_engine_panic_stop(probe.engine);
}
void band_block_test() {
    Fixture f("band_block");
    BandProbe probe{f.get(), 0, 2};
    ok(lw_engine_set_band_hook(f.get(), probe_render, reset_buses, &probe));
    ok(lw_engine_play(f.get()));
    const auto samples = f.render(650);
    require(probe.calls == 2 && probe.frames[0] == 256 && probe.frames[1] == 256, "hook invoked by chunk");
    require(samples[511] == 0.25f && std::all_of(samples.begin() + 512, samples.end(),
        [](float sample) { return sample == 0.0f; }), "safety aborts remainder of hook block");
    ok(lw_engine_play(f.get()));
    f.render(300);
    require(probe.calls == 4 && probe.frames[2] == 256 && probe.frames[3] == 44, "partial final chunk");
}

class PatternDecoder final : public AudioDecoder {
public:
    uint32_t sample_rate() const override { return rate; }
    uint64_t frames() const override { return 150000; }
    bool read(uint64_t first, uint32_t count, float* samples) override {
        for (uint32_t i = 0; i < count; ++i) {
            samples[2 * i] = float(first + i);
            samples[2 * i + 1] = -samples[2 * i];
        }
        std::this_thread::yield();
        return true;
    }
};

void cache_stress_test() {
    WavStream stream(std::make_unique<PatternDecoder>(), nullptr, 0);
    require(stream.start(1024), "initial nonzero cache");
    std::this_thread::sleep_for(std::chrono::milliseconds(40));
    require(stream.worker_passes() == 0, "no idle polling");
    uint64_t checks = 0;
    for (unsigned iteration = 0; iteration < 100; ++iteration) {
        stream.prefetch(90000 + (iteration % 5) * 9000);
        stream.set_cursor(iteration % 2 ? 4096 : 4608);
        for (unsigned i = 0; i < 4000; ++i) {
            const uint64_t frame = 2048 + i % 4096;
            WavStream::Frame source{};
            require(stream.read(frame, source) && source.mr_left == float(frame) &&
                    source.mr_right == -float(frame), "rolling cache lost a resident frame");
            ++checks;
        }
        std::this_thread::yield();
    }
    require(checks == 400000 && stream.worker_passes() > 0, "overlapping reader and writer");
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    const auto settled = stream.worker_passes();
    std::this_thread::sleep_for(std::chrono::milliseconds(65));
    require(stream.worker_passes() == settled, "worker resumes indefinite idle wait");
}

void wav_test() {
    Fixture f("wav");
    wav(f.mr, {-0.25f, 0.125f, 0.25f}, 24);
    wav(f.voice, {0.5f, -0.5f, 0.125f}, 32, 2);
    f.prepare(true, -1);
    ok(lw_engine_play(f.get()));
    require(f.render(3) == std::vector<float>{-0.25f,-0.25f,0.125f,0.125f,0.25f,0.25f},
            "PCM24 sign extension and mono duplication");
    wav(f.mr, std::vector<float>(15000, 0.25f), 32, 2);
    wav(f.voice, std::vector<float>(15002, -0.125f), 24);
    f.prepare(true, -1);
    ok(lw_engine_set_vocal_level(f.get(), 1, 0));
    ok(lw_engine_play(f.get()));
    require(f.render(14000).back() == 0.125f, "float stereo with 24-bit vocal at negative offset");
    wav(f.voice, {0.5f}, 16, 1, 16000);
    require(lw_engine_prepare_wav_pair(f.get(), f.mr.c_str(), f.voice.c_str(), 0) == LW_ASSET_ERROR,
            "sample rate mismatch");
    std::ofstream(f.voice, std::ios::binary).write("RIFF", 4);
    require(lw_engine_prepare_wav_pair(f.get(), f.mr.c_str(), f.voice.c_str(), 0) == LW_ASSET_ERROR,
            "truncated asset rejected");
}
}

int main(int argc, char** argv) {
    try {
        const std::string test = argc > 1 ? argv[1] : "";
        if (test == "sync") sync_test();
        else if (test == "vocal") vocal_test();
        else if (test == "pad") pad_test();
        else if (test == "safety") safety_test();
        else if (test == "route") route_test();
        else if (test == "buses") buses_test();
        else if (test == "wav") wav_test();
        else if (test == "stage") stage_test();
        else if (test == "immediate") immediate_test();
        else if (test == "pad_only") pad_only_test();
        else if (test == "band_block") band_block_test();
        else if (test == "cache_stress") cache_stress_test();
        else if (test == "streaming") streaming_test();
        else throw std::runtime_error("unknown test");
        std::cout << test << " passed\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}


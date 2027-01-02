#ifndef WORSHIP_AUDIO_ENGINE_H
#define WORSHIP_AUDIO_ENGINE_H

#include <stdint.h>
#if defined(_WIN32)
# if defined(LW_BUILD)
#  define LW_API __declspec(dllexport)
# else
#  define LW_API __declspec(dllimport)
# endif
#else
# define LW_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct lw_engine lw_engine;
typedef struct lw_band lw_band;
typedef struct {
#if defined(_MSC_VER)
    __declspec(align(8)) uint64_t total_frames;
#elif defined(__GNUC__)
    uint64_t total_frames __attribute__((aligned(8)));
#else
    uint64_t total_frames;
#endif
    uint32_t track_count, note_count, tempo_changes, time_sig_changes;
    uint32_t active_voices, polyphony_limit, numerator, denominator;
    float initial_bpm;
    int32_t transpose;
} lw_band_info;
enum { LW_OK, LW_INVALID, LW_BUSY, LW_QUEUE_FULL, LW_LOCKED, LW_ASSET_ERROR };
enum { LW_DRUMS, LW_BASS, LW_GUITAR, LW_PIANO, LW_KEYS2, LW_PAD, LW_BUS_COUNT };
enum { LW_SECTION_APPLIED = 1, LW_SECTION_CANCELLED, LW_PAD_SETTLED, LW_SAFETY_STOP, LW_UNDERRUN, LW_ASSET_READ_FAILED, LW_SONG_SWAPPED = 7 };
typedef struct { uint64_t start_frame, end_frame; } lw_section;
typedef struct {
    uint64_t output_frame, song_frame, route_revision, pad_generation;
    uint32_t playing, route_locked, pad_on;
    float vocal_gain;
} lw_state;
typedef struct {
    uint64_t output_frame, song_frame, token;
    uint32_t type, reserved;
} lw_event;
typedef struct { float fader, preset_multiplier; uint32_t muted, solo; } lw_bus;

// Render must be bounded and allocation-free. Fill six stereo pairs in bus order.
// reset discards voices and tails after a safety stop, on the render thread.
typedef void (*lw_band_render)(void* user, uint32_t frames, float* const dry[12]);
typedef void (*lw_band_reset)(void* user);

// Native-only provider. Note events carry offsets into the next render block.
typedef struct {
    void (*note)(void*, uint32_t offset, uint32_t voice, uint32_t bus,
                 uint32_t program, uint32_t key, uint32_t velocity);
    lw_band_render render;
    lw_band_reset reset;
} lw_band_sf2_hook;

LW_API lw_band* lw_band_create(uint32_t sample_rate);
LW_API void lw_band_destroy(lw_band*);
LW_API int32_t lw_band_attach(lw_engine*, lw_band*);
LW_API int32_t lw_band_load_midi(lw_band*, const char* midi_utf8);
LW_API int32_t lw_band_set_track_bus(lw_band*, uint32_t track, uint32_t bus);
LW_API int32_t lw_band_get_track_bus(const lw_band*, uint32_t track, uint32_t* out_bus);
LW_API int32_t lw_band_set_transpose(lw_band*, int32_t semitones);
LW_API int32_t lw_band_set_humanize(lw_band*, uint32_t enabled);
LW_API int32_t lw_band_trigger_buildup(lw_band*, float seconds);
LW_API int32_t lw_band_set_polyphony_limit(lw_band*, uint32_t limit);
LW_API int32_t lw_band_get_info(const lw_band*, lw_band_info* out);
LW_API int32_t lw_band_set_sf2_hook(lw_band*, const lw_band_sf2_hook*, void* user);

LW_API void* lw_alloc(uint64_t bytes);
LW_API void lw_free(void* ptr);
LW_API lw_engine* lw_engine_create(void);
LW_API void lw_engine_destroy(lw_engine*);
LW_API int32_t lw_engine_open(lw_engine*, uint32_t sample_rate);
LW_API int32_t lw_engine_prepare_wav_pair(lw_engine*, const char* mr_utf8,
                                         const char* vocal_utf8, int64_t vocal_offset_frames);
LW_API int32_t lw_engine_stage_wav_pair(lw_engine*, const char* mr_utf8,
    const char* vocal_utf8, int64_t vocal_offset_frames, const lw_section* sections,
    uint32_t section_count, uint64_t initial_song_frame, float initial_vocal_gain,
    uint32_t start_playing, int32_t pad_midi_root, float pad_fade_seconds, uint64_t token);
LW_API uint32_t lw_engine_reclaim_retired(lw_engine*);
LW_API int32_t lw_engine_set_sections(lw_engine*, const lw_section*, uint32_t count);
LW_API int32_t lw_engine_set_band_hook(lw_engine*, lw_band_render, lw_band_reset, void* user);
LW_API int32_t lw_engine_play(lw_engine*);
LW_API int32_t lw_engine_pause(lw_engine*);
LW_API int32_t lw_engine_seek_frame(lw_engine*, uint64_t song_frame);
LW_API int32_t lw_engine_queue_section(lw_engine*, uint32_t index, uint32_t loop,
                                        uint64_t apply_output_frame, uint64_t token);
LW_API int32_t lw_engine_cancel_transition(lw_engine*, uint64_t token);
LW_API int32_t lw_engine_set_vocal_level(lw_engine*, float gain, float seconds);
LW_API int32_t lw_engine_set_vocal_level_immediate(lw_engine*, float gain, float smoothing_seconds);
LW_API int32_t lw_engine_set_pad(lw_engine*, uint32_t on, int32_t midi_root, float seconds);
LW_API int32_t lw_engine_set_bus(lw_engine*, uint32_t index, lw_bus bus);
LW_API int32_t lw_engine_set_live_mode(lw_engine*, uint32_t live);
LW_API int32_t lw_engine_mute_backing_keep_pad(lw_engine*, uint32_t mute);
LW_API void lw_engine_panic_stop(lw_engine*);
LW_API void lw_engine_notify_route_lost(lw_engine*);
LW_API int32_t lw_engine_confirm_route(lw_engine*, uint64_t route_revision);
LW_API void lw_engine_render_interleaved(lw_engine*, float* stereo, uint32_t frames);
LW_API int32_t lw_engine_poll_event(lw_engine*, lw_event*);
LW_API int32_t lw_engine_get_state(const lw_engine*, lw_state*);
#ifdef __cplusplus
}
#endif
#endif


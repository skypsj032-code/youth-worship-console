#pragma once
#include "worship_audio_engine.h"

uint32_t lw_band_rate(const lw_band*);
uint64_t lw_band_frames(const lw_band*);
void lw_band_render_at(lw_band*, uint64_t frame, uint32_t count, float* const dry[12]);
void lw_band_reset_now(lw_band*);
bool lw_band_claim(lw_band*, lw_engine*);
void lw_band_release(lw_band*);

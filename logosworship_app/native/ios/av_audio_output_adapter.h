#pragma once
#include "worship_audio_engine.h"

#ifdef __cplusplus
extern "C" {
#endif
LW_API void* lw_ios_output_create(lw_engine*);
LW_API int32_t lw_ios_output_start(void*, uint32_t sample_rate);
LW_API void lw_ios_output_stop(void*);
LW_API void lw_ios_output_destroy(void*);
#ifdef __cplusplus
}
#endif


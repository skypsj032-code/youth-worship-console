#include "worship_audio_engine.h"

int main(void) {
    unsigned char* block = (unsigned char*)lw_alloc(32);
    if (!block || lw_alloc(0) != 0) return 1;
    for (unsigned i = 0; i < 32; ++i) if (block[i] != 0) return 1;
    block[0] = 42;
    lw_free(block);
    lw_free(0);
    lw_engine* engine = lw_engine_create();
    float stereo[2] = {1, 1};
    lw_state state = {0};
    if (!engine) return 1;
    const int opened = lw_engine_open(engine, 48000);
    lw_engine_render_interleaved(engine, stereo, 1);
    const int queried = lw_engine_get_state(engine, &state);
    lw_engine_destroy(engine);
    return opened != LW_OK || queried != LW_OK || state.output_frame != 1 ||
           stereo[0] != 0 || stereo[1] != 0;
}


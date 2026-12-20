// Option B: Native Metal Stage 1 + Stage 2 Xenos backend prototype & live benchmark.
#ifndef REXGLU_IOS_METAL_BACKEND_H
#define REXGLU_IOS_METAL_BACKEND_H

#include "../SelfTest/SelfTest.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Runs Option B Native Metal Stage 1 (device capabilities) + Stage 2 (unified shared memory
 * zero-copy verification, live [[raster_order_group(0)]] 10 MB eDRAM shader, 6,500-draw +
 * 700-update coalesced benchmark, and broken-render-pass comparison).
 * Returns 1 on pass, 0 on failure.
 */
int rexmetal_run_benchmark(selftest_log_fn log, int draw_count_per_frame, int frame_count);

/** Short human-readable summary from the last run (e.g. "214 FPS (4.7 ms GPU), ROG=YES"). */
const char *rexmetal_last_summary(void);

#ifdef __cplusplus
}
#endif

#endif

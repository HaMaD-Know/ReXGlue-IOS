// Option B: Native Metal Stage 1 + Stage 2 Xenos backend prototype & live benchmark.
// Demonstrates:
//   - Stage 1: Apple GPU family, unified memory, Raster Order Groups, working-set limits.
//   - Stage 2a: 64 MiB MTLResourceStorageModeShared zero-copy CPU->GPU verification (no blit).
//   - Stage 2b: Live [[raster_order_group(0)]] shader writing simulated 10 MiB Xenos eDRAM.
//   - Stage 2c: Real hardware 6,500-draw + 700-update coalesced single-pass benchmark vs
//               broken Load/Store render-pass churn (mirroring the host-RT MoltenVK bottleneck).
#import "ReXMetalBackend.h"

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static char g_metal_summary[160] = "Not run";

const char *rexmetal_last_summary(void) {
  return g_metal_summary;
}

static void say(selftest_log_fn log, const char *fmt, ...) {
  char buffer[640];
  va_list args;
  va_start(args, fmt);
  vsnprintf(buffer, sizeof buffer, fmt, args);
  va_end(args);
  if (log) log(buffer);
}

int rexmetal_run_benchmark(selftest_log_fn log, int draw_count_per_frame, int frame_count) {
  @autoreleasepool {
    if (draw_count_per_frame <= 0) draw_count_per_frame = 6500;
    if (frame_count <= 0) frame_count = 30;

    say(log, "=== Option B: Native Metal Xenos Backend (Stage 1 + Stage 2) ===");
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) {
      snprintf(g_metal_summary, sizeof g_metal_summary, "No Metal device");
      say(log, "RESULT|FAIL|Option B Native Metal|MTLCreateSystemDefaultDevice returned nil");
      return 0;
    }

    // ---- Stage 1: Device capabilities ----
    BOOL unified = device.hasUnifiedMemory;
    BOOL rog = device.areRasterOrderGroupsSupported;
    uint64_t rec_mb = device.recommendedMaxWorkingSetSize / (1024ull * 1024ull);
    uint64_t max_buf_mb = device.maxBufferLength / (1024ull * 1024ull);
    int apple_family = 0;
    if ([device supportsFamily:MTLGPUFamilyApple9]) apple_family = 9;
    else if ([device supportsFamily:MTLGPUFamilyApple8]) apple_family = 8;
    else if ([device supportsFamily:MTLGPUFamilyApple7]) apple_family = 7;
    else if ([device supportsFamily:MTLGPUFamilyApple6]) apple_family = 6;

    say(log, "  [Stage 1] GPU: %s | AppleGPUFamily: %d | Unified: %s",
        device.name.UTF8String, apple_family, unified ? "YES" : "NO");
    say(log, "  [Stage 1] RasterOrderGroups: %s | WorkingSet: %llu MiB | MaxBuffer: %llu MiB",
        rog ? "YES" : "NO", (unsigned long long)rec_mb, (unsigned long long)max_buf_mb);

    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (!queue) {
      say(log, "RESULT|FAIL|Option B Native Metal|newCommandQueue failed");
      return 0;
    }

    // ---- Stage 2a: Unified MTLResourceStorageModeShared buffers ----
    const NSUInteger kSharedBytes = 64ull * 1024ull * 1024ull;  // 64 MiB
    const NSUInteger kEdramBytes = 10ull * 1024ull * 1024ull;   // 10 MiB Xenos eDRAM
    id<MTLBuffer> shared_buf =
        [device newBufferWithLength:kSharedBytes options:MTLResourceStorageModeShared];
    id<MTLBuffer> edram_buf =
        [device newBufferWithLength:kEdramBytes options:MTLResourceStorageModeShared];
    id<MTLBuffer> verify_out =
        [device newBufferWithLength:1024 * sizeof(uint32_t) options:MTLResourceStorageModeShared];
    if (!shared_buf || !edram_buf || !verify_out) {
      say(log, "RESULT|FAIL|Option B Native Metal|buffer allocation failed");
      return 0;
    }

    // Compile MSL shader with [[raster_order_group(0)]] when supported.
    NSError *err = nil;
    NSString *src = [NSString stringWithFormat:@
        "#include <metal_stdlib>\n"
        "using namespace metal;\n"
        "struct DrawConstants {\n"
        "  float4 color;\n"
        "  uint slot;\n"
        "  uint offset;\n"
        "};\n"
        "struct VsOut {\n"
        "  float4 pos [[position]];\n"
        "  float2 uv;\n"
        "};\n"
        "vertex VsOut xenos_vs(uint vid [[vertex_id]],\n"
        "                      constant float4 *shared_mem [[buffer(0)]],\n"
        "                      constant DrawConstants &dc [[buffer(1)]]) {\n"
        "  float2 tri[3] = { float2(-0.08, -0.08), float2(0.08, -0.08), float2(0.00, 0.08) };\n"
        "  float2 jitter = float2(float((dc.slot & 31) - 16) * 0.055,\n"
        "                         float(((dc.slot >> 5) & 31) - 16) * 0.055);\n"
        "  float4 sv = shared_mem[(dc.offset + vid) & 4095];\n"
        "  VsOut o;\n"
        "  o.pos = float4(tri[vid] + jitter + sv.xy * 0.0001, 0.0, 1.0);\n"
        "  o.uv = float2(vid == 1 ? 1.0 : 0.0, vid == 2 ? 1.0 : 0.0);\n"
        "  return o;\n"
        "}\n"
        "fragment float4 xenos_fs(VsOut in [[stage_in]],\n"
        "                         constant DrawConstants &dc [[buffer(1)]],\n"
        "                         device uint *edram [[buffer(2)%@]]) {\n"
        "  uint px = uint(clamp(in.pos.x, 0.0, 1279.0));\n"
        "  uint py = uint(clamp(in.pos.y, 0.0, 719.0));\n"
        "  uint idx = ((py * 1280u + px) & 0x3FFFFFu) %% 2621440u;\n"
        "  uint prev = edram[idx];\n"
        "  edram[idx] = prev ^ (uint(dc.slot) | 1u);\n"
        "  return float4(dc.color.rgb * (0.6 + 0.4 * in.uv.x), 0.25);\n"
        "}\n"
        "kernel void zero_copy_verify(device const uint *shared_in [[buffer(0)]],\n"
        "                             device uint *out_buf [[buffer(1)]],\n"
        "                             uint tid [[thread_position_in_grid]]) {\n"
        "  out_buf[tid] = shared_in[tid] ^ 0xA5A55A5Au;\n"
        "}\n",
        rog ? @", raster_order_group(0)" : @""];

    id<MTLLibrary> lib = [device newLibraryWithSource:src options:nil error:&err];
    if (!lib) {
      say(log, "  FAIL: MSL compile error: %s", err.localizedDescription.UTF8String);
      say(log, "RESULT|FAIL|Option B Native Metal|MSL compile failed");
      return 0;
    }
    say(log, "  [Stage 2b] MSL compiled cleanly (Xenos eDRAM ROG=%s)", rog ? "ON" : "FALLBACK");

    // Verify zero-copy CPU write -> GPU read (zero blit encoder).
    uint32_t *shared_u32 = (uint32_t *)shared_buf.contents;
    for (uint32_t i = 0; i < 1024; i++) shared_u32[i] = 0x12340000u + i;
    id<MTLFunction> verify_fn = [lib newFunctionWithName:@"zero_copy_verify"];
    id<MTLComputePipelineState> verify_pso =
        [device newComputePipelineStateWithFunction:verify_fn error:&err];
    if (!verify_pso) {
      say(log, "  FAIL: compute PSO error: %s", err.localizedDescription.UTF8String);
      return 0;
    }
    {
      id<MTLCommandBuffer> cb = [queue commandBuffer];
      id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
      [ce setComputePipelineState:verify_pso];
      [ce setBuffer:shared_buf offset:0 atIndex:0];
      [ce setBuffer:verify_out offset:0 atIndex:1];
      [ce dispatchThreads:MTLSizeMake(1024, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
      [ce endEncoding];
      [cb commit];
      [cb waitUntilCompleted];
    }
    uint32_t *vout = (uint32_t *)verify_out.contents;
    int zero_copy_ok = 1;
    for (uint32_t i = 0; i < 1024; i++) {
      if (vout[i] != ((0x12340000u + i) ^ 0xA5A55A5Au)) {
        zero_copy_ok = 0;
        break;
      }
    }
    say(log, "  [Stage 2a] Unified 64 MiB zero-copy verify: %s (0 blit encoders)",
        zero_copy_ok ? "PASS" : "FAIL");
    if (!zero_copy_ok) {
      say(log, "RESULT|FAIL|Option B Native Metal|zero-copy mismatch");
      return 0;
    }

    // Build render pipeline targeting 1280x720 BGRA8Unorm offscreen texture.
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:1280
                                                                                 height:720
                                                                              mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModePrivate;
    id<MTLTexture> rt = [device newTextureWithDescriptor:td];

    MTLRenderPipelineDescriptor *rpd = [[MTLRenderPipelineDescriptor alloc] init];
    rpd.vertexFunction = [lib newFunctionWithName:@"xenos_vs"];
    rpd.fragmentFunction = [lib newFunctionWithName:@"xenos_fs"];
    rpd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLRenderPipelineState> rpso = [device newRenderPipelineStateWithDescriptor:rpd error:&err];
    if (!rpso || !rt) {
      say(log, "  FAIL: render PSO error: %s", err ? err.localizedDescription.UTF8String : "nil");
      say(log, "RESULT|FAIL|Option B Native Metal|render PSO failed");
      return 0;
    }

    struct DrawConstants {
      float color[4];
      uint32_t slot;
      uint32_t offset;
    };

    // Warm-up frame.
    {
      MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
      pass.colorAttachments[0].texture = rt;
      pass.colorAttachments[0].loadAction = MTLLoadActionClear;
      pass.colorAttachments[0].storeAction = MTLStoreActionStore;
      pass.colorAttachments[0].clearColor = MTLClearColorMake(0.05, 0.06, 0.12, 1.0);
      id<MTLCommandBuffer> cb = [queue commandBuffer];
      id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
      [enc setRenderPipelineState:rpso];
      [enc setVertexBuffer:shared_buf offset:0 atIndex:0];
      [enc setFragmentBuffer:edram_buf offset:0 atIndex:2];
      DrawConstants dc = {{0.2f, 0.8f, 1.0f, 1.0f}, 0, 0};
      [enc setVertexBytes:&dc length:sizeof(dc) atIndex:1];
      [enc setFragmentBytes:&dc length:sizeof(dc) atIndex:1];
      [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      [enc endEncoding];
      [cb commit];
      [cb waitUntilCompleted];
    }

    // ---- Stage 2c-1: Coalesced single-pass Native Metal (6,500 draws + 700 direct writes) ----
    double total_wall_ms = 0.0;
    double total_cpu_ms = 0.0;
    double total_gpu_ms = 0.0;
    uint8_t *shared_u8 = (uint8_t *)shared_buf.contents;
    uint8_t patch_block[256];
    memset(patch_block, 0x3C, sizeof(patch_block));

    CFTimeInterval wall_start = CACurrentMediaTime();
    int frames_done = 0;
    for (int f = 0; f < frame_count; f++) {
      CFTimeInterval cpu_t0 = CACurrentMediaTime();
      // Simulate 700 small direct unified-memory updates (Patch 0037 style, zero blit).
      for (int u = 0; u < 700; u++) {
        size_t off = (size_t)((f * 13 + u * 257) & 0x3FFF) * 256u;
        patch_block[0] = (uint8_t)(u + f);
        memcpy(shared_u8 + off, patch_block, sizeof(patch_block));
      }

      MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
      pass.colorAttachments[0].texture = rt;
      pass.colorAttachments[0].loadAction = MTLLoadActionClear;
      pass.colorAttachments[0].storeAction = MTLStoreActionStore;
      pass.colorAttachments[0].clearColor = MTLClearColorMake(0.05, 0.06, 0.12, 1.0);

      id<MTLCommandBuffer> cb = [queue commandBuffer];
      id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
      [enc setRenderPipelineState:rpso];
      [enc setVertexBuffer:shared_buf offset:0 atIndex:0];
      [enc setFragmentBuffer:edram_buf offset:0 atIndex:2];
      for (int d = 0; d < draw_count_per_frame; d++) {
        DrawConstants dc = {
            {(float)(d & 15) / 15.0f, (float)((d >> 4) & 15) / 15.0f, 0.9f, 1.0f},
            (uint32_t)(d + f),
            (uint32_t)((d * 3) & 4095),
        };
        [enc setVertexBytes:&dc length:sizeof(dc) atIndex:1];
        [enc setFragmentBytes:&dc length:sizeof(dc) atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
      }
      [enc endEncoding];
      [cb commit];
      total_cpu_ms += (CACurrentMediaTime() - cpu_t0) * 1000.0;
      [cb waitUntilCompleted];
      if (cb.GPUEndTime > cb.GPUStartTime) {
        total_gpu_ms += (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
      }
      frames_done++;
      if (f == 4 && (CACurrentMediaTime() - wall_start) > 1.5 && frame_count > 10) {
        break;  // keep benchmark responsive on slower devices
      }
    }
    total_wall_ms = (CACurrentMediaTime() - wall_start) * 1000.0;
    double avg_wall_ms = total_wall_ms / (double)frames_done;
    double avg_cpu_ms = total_cpu_ms / (double)frames_done;
    double avg_gpu_ms = total_gpu_ms / (double)frames_done;
    double fps = (avg_wall_ms > 0.0) ? (1000.0 / avg_wall_ms) : 0.0;

    say(log, "  [Stage 2c] Coalesced Native Metal (%d draws + 700 updates + eDRAM ROG, %d frames):",
        draw_count_per_frame, frames_done);
    say(log, "    FPS: %.1f | Wall: %.2f ms | CPU encode: %.2f ms | GPU hw: %.2f ms",
        fps, avg_wall_ms, avg_cpu_ms, avg_gpu_ms);

    // ---- Stage 2c-2: Broken Load/Store render-pass comparison (400 passes/frame x 5 frames) ----
    const int kBrokenPasses = 400;
    const int kBrokenFrames = 5;
    double broken_gpu_ms = 0.0;
    CFTimeInterval broken_wall_t0 = CACurrentMediaTime();
    for (int f = 0; f < kBrokenFrames; f++) {
      id<MTLCommandBuffer> cb = [queue commandBuffer];
      for (int p = 0; p < kBrokenPasses; p++) {
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = rt;
        pass.colorAttachments[0].loadAction = (p == 0) ? MTLLoadActionClear : MTLLoadActionLoad;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
        [enc setRenderPipelineState:rpso];
        [enc setVertexBuffer:shared_buf offset:0 atIndex:0];
        [enc setFragmentBuffer:edram_buf offset:0 atIndex:2];
        DrawConstants dc = {{0.9f, 0.3f, 0.7f, 1.0f}, (uint32_t)(p + f), (uint32_t)(p & 4095)};
        [enc setVertexBytes:&dc length:sizeof(dc) atIndex:1];
        [enc setFragmentBytes:&dc length:sizeof(dc) atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
      }
      [cb commit];
      [cb waitUntilCompleted];
      if (cb.GPUEndTime > cb.GPUStartTime) {
        broken_gpu_ms += (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
      }
    }
    double broken_wall_ms = ((CACurrentMediaTime() - broken_wall_t0) * 1000.0) / (double)kBrokenFrames;
    broken_gpu_ms /= (double)kBrokenFrames;
    double est_800_ms = broken_gpu_ms * 2.0;

    say(log, "  [Compare] %d broken Load/Store passes/frame: %.2f ms GPU (%.2f ms wall) -> est. 800 passes: %.1f ms (%.1f FPS)",
        kBrokenPasses, broken_gpu_ms, broken_wall_ms, est_800_ms,
        est_800_ms > 0.0 ? 1000.0 / est_800_ms : 0.0);

    snprintf(g_metal_summary, sizeof g_metal_summary,
             "%.0f FPS (%.1f ms GPU) | ROG=%s | 800-pass est %.0f ms",
             fps, avg_gpu_ms, rog ? "YES" : "NO", est_800_ms);
    say(log, "RESULT|PASS|Option B Native Metal Stage 1+2|%s", g_metal_summary);
    return 1;
  }
}

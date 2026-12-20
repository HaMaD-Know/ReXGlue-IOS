# ReXGlue-IOS

Universal **iPad + iPhone** test app and iOS patch series for [ReXGlue SDK](https://github.com/rexglue/rexglue-sdk) (`v0.11.0`, commit `ebac1cf`).

This public repository contains **zero copyrighted game files**. It compiles ReXGlue's runtime for iOS `arm64`, recompiles a tiny built-in synthetic Xbox 360 test program (`Tools/make_test_xex.py`), and packages an unsigned universal IPA (`ReXGlue-IOS-v0.1.0-unsigned.ipa`) via GitHub Actions.

## What the One-Tap Test Runs (`Run Everything`)

1. **Device RAM & 4.5 GiB Reservation** — Checks `os_proc_available_memory()`, physical RAM, and `mmap(nullptr, 4.5 GiB)` base address (supports both iPad Pro M2 and iPhone A19 with iRAM+).
2. **Low-Level Memory, Fault Handling & ARM64 Fibers** — Verifies Mach named memory entries, fault recovery, and custom ARM64 fiber switching.
3. **Patch `0039` — Lock-Free PPC Reservations** — 4-thread × 100k-iteration ARM64 seqlock stress test (zero lost updates, reports M ops/s).
4. **Option A — ReXGlue + MoltenVK (`0001`–`0039`)**
   - `0001`–`0035`: Base iOS platform, Mach guest memory, ARM64 fibers, MoltenVK bundle loading, codegen & GPU diagnostics.
   - `0036`: Apple Silicon `MVK_CONFIG_*` performance defaults.
   - `0037`: Unified `device_local | host_visible | host_coherent` direct memory uploads (`REX_IOS_DIRECT_UPLOAD`).
   - `0038`: 32-bit gamma render targets by default on iOS + `REX_IOS_AUTO_FSI=1` auto Fragment Shader Interlock toggle.
   - `0039`: Lock-free PPC `lwarx`/`stwcx.` seqlock reservations.
   - Queries `VK_EXT_fragment_shader_interlock` and unified memory type availability live on device.
5. **Option B — Native Metal Stage 1 + Stage 2 Prototype**
   - Inspects Apple GPU family, unified memory, working-set limit, and `areRasterOrderGroupsSupported`.
   - Verifies zero-copy `64 MiB` `MTLResourceStorageModeShared` CPU→GPU access (0 blit encoders).
   - Compiles & runs a live `[[raster_order_group(0)]]` shader writing a simulated `10 MiB` Xenos eDRAM buffer.
   - Runs a real **6,500-draw + 700-update** coalesced single-pass FPS benchmark vs broken Load/Store render passes.
6. **Full ReXGlue Runtime + TestGame** — Launches ReXGlue with SDL3 window, Vulkan/MoltenVK, controller, audio, and the synthetic recompiled Xbox 360 test XEX.

## Installing
Download `ReXGlue-IOS-v0.1.0-unsigned-ipa` from **Actions**, sign & install with SideStore / Sideloadly / AltStore (works on both iPad and iPhone; use **iRAM+** on iPhone for the 4.5 GiB guest reservation), tap **Run Everything (Option A + Option B)**, and tap **Copy Full Report**.

## License & Attribution
- Built on [ReXGlue SDK](https://github.com/rexglue/rexglue-sdk) (`BSD-3-Clause`) and [Project Xenia](https://github.com/xenia-project/xenia).
- No Xbox 360 SDK, BIOS, ROMs, or copyrighted game assets are included.

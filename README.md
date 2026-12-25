# The M4 Max image scalers

The M4 Max has two MSR image scalers, each with an Adaptive Scaling Engine (ASE). On the Mac tested here, one stream enlarged 1080p frames to 4K at **291 frames/s**. Two independent streams reached **563 frames/s combined**. These figures measure transfers between surfaces in memory.

[Kirtaner (@GBMilady)’s M3 Pro experiments](https://x.com/GBMilady/status/2136336299485200797) and [follow-up post](https://x.com/GBMilady/status/2136445831070814435) prompted this investigation. The original [scaler implementation](https://github.com/GBMilady/flashcua-apple9/blob/df87cba052304542441440be3034b05619b045a6/src/flashcua_msr.mm#L388-L425) and [NV12 patch](https://github.com/GBMilady/qwen4-hyperopt/blob/ff08ff7b0b74aed0f8351c0ff8f2f2d560c7df10/patches/0111-Patch-0105-MSR16-Cached-IOSurface-Pool-Default-ON-Up.patch#L263-L300) document the private IOSurfaceAccelerator options used here.

This repo maps the hardware counters on M4 Max (Mac16,6, T6041), checks how the filters change pixels, and measures both scalers under load. All results are from macOS 27.3 (26C62).

## Try the Metal demo

![Kestrel Pass, a 1080p flight scene upscaled to 4K with a separate 4K HUD](demo/images/kestrel.jpg)

Run these commands in Terminal with Xcode selected. The demo reads the shader from the repository root. It uses a private macOS framework and needs an unsandboxed process.

```sh
git clone https://github.com/neon-sunset/m4-scaler.git
cd m4-scaler
make viewport
./viewport
```

Press **Space** to freeze the camera, then switch between **1** and **2**. Both use the same 1080p scene and the same 2× directional scaler. Only the HUD changes. Click either crop to inspect the text at its original size.

| 1 · HUD drawn at 1080p before ASE | 2 · HUD drawn at 4K after ASE |
|---|---|
| [![Upscaled gate label](demo/images/full.png)](demo/images/full.png) | [![Native gate label](demo/images/split.png)](demo/images/split.png) |

Use **3** for native 4K and **4** for bilinear scaling. **Q** or **Esc** quits. The window always presents a 3840×2160 drawable. Export the frames to compare individual pixels on a smaller display.

```sh
./viewport --export frames
make observe
./observe ./viewport --bench
```

### Frame time on M4 Max

| Key | World | HUD | Export | Median | p95 |
|---|---|---|---|---:|---:|
| 1 | 1080p → ASE | 1080p before scaling | `full.png` | 11.40 ms | 16.12 ms |
| 2 (default) | 1080p → ASE | 4K after scaling | `split.png` | 13.81 ms | 16.61 ms |
| 3 | Native 4K | 4K | `native.png` | 18.43 ms | 20.93 ms |
| 4 | 1080p → bilinear | 4K | `linear.png` | 4.76 ms | 5.86 ms |

[Recorded run](demo/timings.txt) · Each mode rendered the same 480 camera positions in four blocks of 120. The starting mode rotated each round, with 16 warmup frames before each block. The timer includes scene rendering, scaling, HUD composition and waits for completion. It excludes setup, PNG export and presentation. The HUD is a static test pattern. The system-wide counters include 1,096 transfers during a run that submitted 1,088.

For this scene the split pass saved 4.62 ms per frame over native 4K at the median. Bilinear sampling in the HUD pass was faster still. The isolated 3.41 ms ASE measurement below omits the rest of the rendering work.

### Using the split in another renderer

[viewport.m](demo/viewport.m) wraps two IOSurfaces as BGRA Metal textures. Mode 2 renders the [world](demo/world.metal) at 1920×1080, waits for Metal to finish, and passes both surfaces to ASE. Once the transfer returns, Metal blends the premultiplied [HUD](demo/hud.m) over the 3840×2160 result. No CPU pixel copy is needed between passes.

This requires access to the scene before the UI is drawn. A screen capture with the HUD already baked in can only reproduce mode 1. For a public API, [Apple describes the same split with MetalFX or a custom render pass](https://developer.apple.com/documentation/metal/managing-your-game-window-for-metal-in-macos).

Other starting points in [scaler.m](scaler.m) include `down` for a 1080p NV12 stream from a 4K BGRA surface, `crop` for a magnified preview, and `roi` for a histogram over part of the output.

## Reproduce the scaler tests

Run from the repository root. The private framework and IOReport interfaces can change between macOS builds. The counter map is specific to T6041. The tests run as a regular user without screen capture or changes to system settings.

```sh
make
/usr/bin/python3 hardware.py
./scaler check
./scaler ratios
./observe ./scaler plain 301
./observe ./scaler dir 301
./observe ./scaler dir 301 2
./observe ./scaler both-1x 101
./observe ./scaler chain 301
/usr/bin/python3 bench.py > rerun.txt
```

The last command runs the complete suite. The [recorded run](results.txt) includes the hardware map, expected errors, three idle controls, all measurements, and a median table at the end. If accelerator creation fails with `0xe00002e2`, check whether the process is sandboxed.

## Scaler measurements

Median of three runs per case. The middle run used reverse order. 4K means 3840×2160.

| Mode | Operation | Streams | Total FPS | p50 ms | p95 ms |
|---|---|---:|---:|---:|---:|
| `plain` | 1080p → 4K BGRA, default | 1 | 332.97 | 2.950 | 3.295 |
| `dir` | 1080p → 4K BGRA, directional | 1 | 290.76 | 3.411 | 3.613 |
| `dir` | 1080p → 4K BGRA, directional | 2 | 563.40 | 3.532 | 3.732 |
| `dir-fast` | 1080p → 4K BGRA, directional, max speed | 1 | 293.12 | 3.390 | 3.545 |
| `dir-coded` | 1080p → 4K BGRA, directional, coded space | 1 | 291.01 | 3.410 | 3.608 |
| `dir-4x` | 540p → 4K BGRA, one 4× pass | 1 | 339.02 | 2.943 | 3.065 |
| `chain` | 540p → 4K BGRA, two 2× passes | 1 | 191.11 | 5.225 | 5.827 |
| `vt` | 1080p → 4K NV12, VideoToolbox | 1 | 327.29 | 3.004 | 3.278 |
| `plain-y` | 1080p → 4K NV12, default | 1 | 333.53 | 2.955 | 3.173 |
| `dir-y` | 1080p → 4K NV12, directional | 1 | 296.63 | 3.331 | 3.550 |
| `both` | 1080p → 4K NV12, directional + enhancement | 1 | 280.27 | 3.569 | 3.770 |
| `copy` | 4K NV12 copy | 1 | 343.54 | 2.878 | 3.084 |
| `enhance` | 4K NV12 1×, enhancement | 1 | 289.91 | 3.413 | 3.659 |
| `enhance-ne` | 4K NV12 1×, enhancement + noise estimation + max speed | 1 | 292.16 | 3.392 | 3.597 |
| `dir-1x` | 4K NV12 1×, directional | 1 | 75.80 | 13.165 | 13.373 |
| `both-1x` | 4K NV12 1×, directional + enhancement | 1 | 70.84 | 14.101 | 14.348 |
| `both-1x` | 4K NV12 1×, directional + enhancement | 2 | 141.07 | 14.128 | 14.498 |
| `down` | 4K BGRA → 1080p NV12 | 1 | 564.45 | 1.767 | 1.950 |
| `crop` | 200×180 → 400×360 BGRA, directional | 1 | 5,895.42 | 0.165 | 0.184 |
| `hist` | 1080p BGRA copy + full histogram | 1 | 672.55 | 1.592 | 1.912 |
| `roi` | 1080p → 540p BGRA + region histogram | 1 | 1,076.84 | 1.007 | 1.150 |

Each stream owns an accelerator, two alternating prefilled sources, and a reusable destination. The two-pass case also reuses an intermediate IOSurface. The benchmark warms up each stream with 16 frames, then checks opposite levels on every output. FPS counts completed images across all streams, including the output lock and verification. Latency measures the synchronous call or calls for **one image**, including histogram readback when requested. Throughput excludes setup, warmup, and final chart analysis. These are synthetic memory-to-memory transfers. Capture, display, encoding and OBS are outside the measurement.

## Evidence for two ASE blocks

The driver reports two scalers, ASE API 2, directional scaling, enhancement, and a minimum ASE source size of 32×32. Both device nodes report revision 21. The active class counts include two each of `AppleM2ScalerCSCHalMSR20`, `M2ScalerScalingASEControlMSR20`, `IosaColorManagerMSR20`, and `IosaDPEControlMSR21`.

| Device | PMGR parent | ASE gate ID | Parent clock | ASE counters |
|---|---|---|---|---|
| scaler0 | MSR0 0x82 | MSR0_ASE_CORE 0x83 | CLK183 | DEV073, PWR296 |
| scaler1 | MSR1 0xf8 | MSR1_ASE_CORE 0xf9 | CLK188 | DEV128, PWR338 |

[hardware.py](hardware.py) decodes the 48-byte PMGR device records and matches them to each scaler's power gates. The 64-byte `perf-counters` records independently map channel type and index to domain names. The M3 Pro ID `0x9b` in the [post](https://x.com/GBMilady/status/2136336299485200797) is `VENC0_DMA` here. On T6041, using a gate ID as the decimal DEV channel index also gives the wrong counter.

[observe.m](observe.m) reads the system-wide driver usage, interrupts, clock, power management and GPU channels over the child process lifetime, including startup and warmup. Compare `plain` with `dir` at identical dimensions and pixel format. Both advance the parent clock and interrupt count. Only the directional run advances the ASE PWR counter in this pair. With two streams both ASE channels advance. The default VideoToolbox NV12 transfer also used the scaler with flat ASE counters. These observations do not establish how often other applications use ASE.

Driver usage and interrupt deltas matched the number of submitted transfers in all 63 timed trials of the final suite. For example, the first single-stream directional trial had 317 interrupts and PWR296 advanced by 24,121,360. The dual trial had 317 interrupts per scaler and the two ASE counters advanced by 24,083,552 and 24,074,224. The first plain trial had 317 interrupts and zero change on either ASE counter.

The [initial run](initial-run.txt) predates the two 4× cases. It measured 281.77 and 562.61 fps for one and two directional streams. Two of those 57 trials recorded one or two extra interrupts, so the counters can include other work on the Mac.

The PWR channels are raw counter deltas. The MSR energy channel stayed flat even during sustained work. System GPU activity includes unrelated processes. Neither 0.18 W nor exactly 0% GPU can be established from this data.

## Calling the scaler

[ase.h](ase.h) declares the private interface shared by [scaler.m](scaler.m) and the demo. The SDK stub exports linkable keys. The call shape and histogram layout were checked against the installed framework using `dyld_info -exports` and `dyld_info -disassemble`. The example uses the error handler from `scaler.m`.

```objc
CFTypeRef acc = NULL;
check(IOSurfaceAcceleratorCreate(NULL, NULL, &acc), "create");
NSDictionary *opts = @{ kIOSurfaceAcceleratorDirectionalScalingEnable: @YES };
check(IOSurfaceAcceleratorTransferSurface(acc, srcSurface, dstSurface,
      (__bridge CFDictionaryRef)opts, NULL, NULL, NULL), "transfer");
CFRelease(acc);
```

Use separate IOSurfaces. This API is private. No direct driver calls or power-gate writes are involved.

- `dir` adds only `DirectionalScalingEnable` to the BGRA transfer. `dir-coded` adds `DisablePseudoLinearScaling`, moving the 64→192 edge midpoint from 146 to 128. `dir-fast` requests `ForceMaxSpeed`. A directional 2× downscale returned `0xe00002c2`.
- `enhance` sets only `EnhanceEnable` on NV12 video range (`420v`). `enhance-ne` also requests noise estimation and max speed. BGRA→BGRA enhancement returned `0xe00002c2`. This tests two formats and cannot establish an NV12-only rule.
- `hist` sets `HistogramBinMode` to numeric 1 and supplies output width and height. `IOSurfaceAcceleratorGetHistogram` returned a 32-bit count at offset 0, packed 32-bit bins from offset 4, and three pointers at 0x608, 0x610, 0x618. The 1080p BGRA totals were **2,073,600 per channel**. In `roi`, a 320×120 region at (600, 0) on the 960×540 output returned 38,400 counts in each expected RGB bin on every frame. The input alternates red and blue values 64 and 192 with green 128. Requesting the full 1920×1080 input extent on a 960×540 destination returned `0xe00002c2`.

## What changed in the pixels

For sharp edges, 2× directional scaling gave the best result on this chart. For 4×, two 2× passes kept every sample within range but took 5.23 ms instead of 2.94 ms. For a 1× copy, leave directional scaling off.

The sweep uses all 4,032 ordered unequal pairs of 64 gray levels, spanning 0–255 for BGRA and 16–235 for NV12. Each 32×32 tile contains one vertical step. The test samples 16 output positions around that step on the middle row, measuring how far B or Y strays outside the input interval. This measures overshoot and undershoot for those alignments. It does not measure blur or prove zero ringing on arbitrary content.

| Scale and options | BGRA pairs outside range | Worst BGRA error | NV12 pairs outside range | Worst Y error |
|---|---:|---:|---:|---:|
| 1× plain | 0 | 0 | 0 | 0 |
| 1× directional | 3,654 | 48 | 3,540 | 7 |
| 1.5× directional | 3,625 | 45 | 3,650 | 7 |
| 2× plain | 3,778 | 33 | 3,660 | 4 |
| 2× directional | 0 | 0 | 0 | 0 |
| 4× directional | 3,452 | 32 | 3,306 | 4 |
| 2× followed by 2× directional | 0 | 0 | 0 | 0 |

At 4K 1× the chart contains a vertical edge, a sloped edge, deterministic video-range noise, and a repeating texture in equal bands. Comparing the same source with enhancement off and on changed **75,098 of 8,294,400** Y samples with directional scaling disabled. All observed changes were in the noise band at input Y 228–235, with a maximum difference of 4. With directional scaling enabled, toggling enhancement changed **2,796,064** samples relative to directional alone, with a maximum difference of 39. The combination changed **3,887,596** samples relative to the original. These counts depend on content. They separate the effect of the two options.

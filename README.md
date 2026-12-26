# M4 Max image scalers

The M4 Max has two dedicated image scalers, **MSR0** and **MSR1**. They resize images, convert pixel formats and compute histograms. Each scaler has an **Adaptive Scaling Engine (ASE)** for directional upscaling and image enhancement.

Metal, Core Video and the scalers can share image buffers called IOSurfaces. The [C library and Rust crate](msr/) use Metal shared events to pass a frame from GPU to scaler and back without a CPU copy.

[@GBMilady’s M3 Pro experiments](https://x.com/GBMilady/status/2136336299485200797) and [follow-up](https://x.com/GBMilady/status/2136445831070814435) prompted this investigation. The [original scaler code](https://github.com/GBMilady/flashcua-apple9/blob/df87cba052304542441440be3034b05619b045a6/src/flashcua_msr.mm#L388-L425) and [NV12 patch](https://github.com/GBMilady/qwen4-hyperopt/blob/ff08ff7b0b74aed0f8351c0ff8f2f2d560c7df10/patches/0111-Patch-0105-MSR16-Cached-IOSurface-Pool-Default-ON-Up.patch#L263-L300) document the private options used here.

[Capability map](docs/capabilities.md) · [Prior work and macOS clients](docs/prior-art.md) · [Renderer integration](docs/renderers.md) · [Latency and power](docs/performance.md)

## What does ASE change?

A default 1080p → 4K transfer used an MSR scaler but left both [ASE counters](RESEARCH.md#evidence-for-two-ase-blocks) idle. Enabling directional scaling activated one ASE. Two independent streams activated both and reached **563 frames/s combined**, up from **291 frames/s** on one stream.

At **2×**, the default filter overshot or undershot the input brightness range on 3,778 of [4,032 grayscale edges](RESEARCH.md#what-changed-in-the-pixels) in BGRA. Directional scaling kept every sampled edge within range. At 4×, overshoot returned. Two successive 2× passes avoided it, taking 5.23 ms instead of 2.94 ms.

The scaler also [tone mapped PQ video to SDR](docs/color.md) while enlarging it in one pass. A separate [analysis mode](docs/stats.md) returned 380 bytes of detail measurements without touching the destination pixels. Feeding these measurements into the next frame changed the enhancement.

## Run the tests

From the repo root, run `make` in an unsandboxed Terminal with Xcode selected. These are median times per frame for [in-memory transfers](RESEARCH.md#scaler-measurements) on M4 Max (T6041), macOS 27.3.

| Command | Operation | Median |
|---|---|---:|
| `./scaler plain 301` | 1080p → 4K BGRA, default filter | 2.95 ms |
| `./scaler dir 301` | 1080p → 4K BGRA, directional scaling | 3.41 ms |
| `./scaler enhance 301` | Enhance 4K NV12 at its original size | 3.41 ms |
| `./scaler down 601` | Convert 4K BGRA to 1080p NV12 in one pass | 1.77 ms |
| `./scaler roi 1501` | 1080p → 540p with an RGB histogram for a 320×120 region | 1.01 ms |

Run `./observe ./scaler dir 301 2` to see both scalers at work. On this chip, `PWR296` and `PWR338` track ASE activity. Power draw remains unverified.

## Use ASE alongside Metal

[IOSurfaceAccelerator](ase.h) is a private macOS framework. The [Makefile](Makefile) shows how to link it. [Create one accelerator per stream](RESEARCH.md#calling-the-scaler) and reuse it across frames.

Wrap the source and destination IOSurfaces as [BGRA Metal textures](demo/viewport.m#L20-L34). For a synchronous transfer, wait for Metal to finish writing the source. The destination dimensions set the scale.

```objc
#import "ase.h"

int upscale(CFTypeRef acc, IOSurfaceRef src, IOSurfaceRef dst) {
    NSDictionary *options = @{ kIOSurfaceAcceleratorDirectionalScalingEnable: @YES };
    return IOSurfaceAcceleratorTransferSurface(acc, src, dst,
        (__bridge CFDictionaryRef)options, NULL, NULL, NULL);
}
```

For video enhancement at the original resolution, use `kIOSurfaceAcceleratorEnhanceEnable` on NV12. The driver rejected BGRA enhancement and directional downscaling in [these tests](RESEARCH.md#calling-the-scaler).

## A 1080p game world with a native 4K HUD

The [Metal demo](demo/) starts in **mode 2**. Metal renders the world at 1080p, shading a quarter as many pixels as native 4K. ASE enlarges the scene, then Metal draws the HUD at 4K. All three modes below use the same 4K HUD.

| 2 · 1080p → ASE | 3 · Native 4K | 4 · 1080p → bilinear |
|:---:|:---:|:---:|
| ![Gate and mountain, ASE](demo/images/world-split.png) | ![Gate and mountain, native 4K](demo/images/world-native.png) | ![Gate and mountain, bilinear](demo/images/world-linear.png) |
| 13.81 ms | 18.43 ms | 4.76 ms |

These [serial frame times](demo/README.md#frame-time-on-m4-max) include rendering, scaling, synchronization and HUD composition. They exclude presentation. Run `make viewport && ./viewport`, press **Space** to freeze the camera and switch between **2**, **3** and **4**.

With two frames in flight, [the same scene](docs/performance.md) reached **201 fps** with asynchronous ASE, **211** with fused bilinear sampling and **189** with MetalFX Spatial. At a 60 fps cap ASE had higher tail latency. Use `./viewport --pipeline verify` to compare asynchronous and serial output byte for byte.

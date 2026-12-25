# M4 Max image scalers

The M4 Max has two dedicated image scalers (MSR). Each reads from one IOSurface, writes to another, and includes an Adaptive Scaling Engine (ASE) for directional upscaling and image enhancement.

At **2×**, ASE kept all 4,032 [BGRA test edges](RESEARCH.md#what-changed-in-the-pixels) within their input range. The default filter overshot or undershot on 3,778 of them.

## Try it

Run `make` from the repo root in an unsandboxed Terminal with Xcode selected. Each example processes a fixed number of synthetic frames.

| Command | Operation | Median time |
|---|---|---:|
| `./scaler dir 301` | Upscale 1080p BGRA to 4K with ASE | 3.41 ms |
| `./scaler enhance 301` | Enhance 4K NV12 at original size | 3.41 ms |
| `./scaler down 601` | Convert 4K BGRA to 1080p NV12 | 1.77 ms |
| `./scaler roi 1501` | Downscale 1080p to 540p and compute a regional histogram | 1.01 ms |

`./scaler dir 301 2` runs two streams in parallel. Together they reached **563 frames/s**, up from **291** with one stream.

## Use it in your renderer

Use the [private IOSurfaceAccelerator API](ase.h). Create one accelerator per stream and reuse it across frames.

1. Render the scene into a 1080p IOSurface and wait for Metal to finish.
2. [Transfer it](scaler.m#L94-L109) to a 4K IOSurface with `kIOSurfaceAcceleratorDirectionalScalingEnable` set to `@YES`.
3. Draw the UI at 4K after the transfer returns.

[Metal demo](demo/) · [API example](RESEARCH.md#calling-the-scaler) · [Measurements and hardware counters](RESEARCH.md)

Based on [@GBMilady’s M3 Pro research](https://x.com/GBMilady/status/2136336299485200797), [follow-up](https://x.com/GBMilady/status/2136445831070814435), [scaler implementation](https://github.com/GBMilady/flashcua-apple9/blob/df87cba052304542441440be3034b05619b045a6/src/flashcua_msr.mm#L388-L425) and [NV12 patch](https://github.com/GBMilady/qwen4-hyperopt/blob/ff08ff7b0b74aed0f8351c0ff8f2f2d560c7df10/patches/0111-Patch-0105-MSR16-Cached-IOSurface-Pool-Default-ON-Up.patch#L263-L300).

# Kestrel Pass

The demo starts in **mode 2**. Metal renders the mountains, water and gates at 1080p. ASE scales that scene to 4K, then Metal adds the instruments and text at 4K.

![Kestrel Pass, a 1080p flight scene upscaled to 4K with a separate 4K HUD](images/kestrel.jpg)

Run from the repository root in an unsandboxed Terminal with Xcode selected.

```sh
make viewport
./viewport
```

Press **Space** to freeze the camera. Switch between **2** (ASE), **3** (native 4K) and **4** (bilinear). Watch the ticks on the gold gate and the ridges behind it. All three modes use the same 4K HUD. **Q** or **Esc** quits.

To isolate the HUD, compare **1** and **2**. Both upscale the same 1080p scene with ASE. Mode 1 draws the instruments before scaling, so their text passes through the filter too.

| 1 · HUD drawn at 1080p before ASE | 2 · HUD drawn at 4K after ASE |
|---|---|
| [![Upscaled gate label](images/full.png)](images/full.png) | [![Native gate label](images/split.png)](images/split.png) |

The window always presents a 3840×2160 drawable. Export the frames to compare individual pixels on a smaller display.

```sh
./viewport --export frames
make observe
./observe ./viewport --bench
```

## Frame time on M4 Max

The interactive window and `--bench` use the serial path. To benchmark [asynchronous ASE, MetalFX Spatial or fused bilinear sampling](../docs/performance.md), run `./viewport --pipeline ase`, `./viewport --pipeline metalfx` or `./viewport --pipeline linear`. Append `60` to pace submissions at 60 fps.

| Key | World | HUD | Export | Median | p95 |
|---|---|---|---|---:|---:|
| 1 | 1080p → ASE | 1080p before scaling | `full.png` | 11.40 ms | 16.12 ms |
| 2 (default) | 1080p → ASE | 4K after scaling | `split.png` | 13.81 ms | 16.61 ms |
| 3 | Native 4K | 4K | `native.png` | 18.43 ms | 20.93 ms |
| 4 | 1080p → bilinear | 4K | `linear.png` | 4.76 ms | 5.86 ms |

[Recorded run](timings.txt) · Each mode rendered the same 480 camera positions in four blocks of 120. The starting mode rotated each round, with 16 warmup frames before each block. The timer includes scene rendering, scaling, HUD composition and waits for completion. It excludes setup, PNG export and presentation. The HUD is a static test pattern. The system-wide counters include 1,096 transfers during a run that submitted 1,088.

For this scene the split pass saved 4.62 ms per frame over native 4K at the median. Bilinear sampling in the HUD pass was faster still. The [isolated 3.41 ms ASE measurement](../RESEARCH.md#scaler-measurements) omits the rest of the rendering work.

## Using the split in another renderer

[viewport.m](viewport.m) wraps two IOSurfaces as BGRA Metal textures. Mode 2 renders the [world](world.metal) at 1920×1080, waits for Metal to finish, and passes both surfaces to ASE. Once the transfer returns, Metal blends the premultiplied [HUD](hud.m) over the 3840×2160 result. No CPU pixel copy is needed between passes.

This requires access to the scene before the UI is drawn. A screen capture with the HUD already baked in can only reproduce mode 1. For a public API, [Apple describes the same split with MetalFX or a custom render pass](https://developer.apple.com/documentation/metal/managing-your-game-window-for-metal-in-macos).

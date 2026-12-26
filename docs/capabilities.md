# M4 Max scaler capability map

Tests on T6041, macOS 27.3 (26C62). The two MSR blocks process images in memory. They work without a display, window, camera or screen capture. The ASE datapath is optional. Many useful transfers leave both ASE counters flat.

[Driver and framework inventory](../probes/inventory.json) · [Geometry and filters](../probes/features.txt) · [Format matrix](../probes/formats.txt) · [Throughput, counters and edge tests](../RESEARCH.md)

```sh
/usr/bin/python3 probes/inventory.py
make features formats
./features
./formats
```

The inventory includes all 139 entries in this driver’s capabilities dictionary, 85 exported string constants with their actual values, and 26 exported functions. These numbers count declarations. Several are aliases, enums, diagnostics or scheduling controls. A declared capability, an accepted request and a measured pixel change are three different things.

## What worked

| Operation | Evidence | Implementation |
|---|---|---|
| Scaling and format conversion | 4K BGRA → 1080p NV12 in 1.77 ms median. Both scalers active with two independent directional streams. | [Transfers](../scaler.m) |
| Edge-aware enlargement | The exact 2× directional pass avoided overshoot on the step chart. Fractional ratios, 1× and a single 4× pass did not. | [4,032 edges per format](../RESEARCH.md#what-changed-in-the-pixels) |
| Crop, place, rotate, flip, fill | A 64×64 quadrant expanded into a 96×96 subrectangle. All 9,216 pixels matched and all exterior pixels were untouched. Eight orientations produced distinct quadrant mappings. | [Geometry](../probes/features.m) |
| Color and HDR | 601/709/2020 conversion, gamut changes, four remaps and generated PQ → SDR tone curves. HDR and directional enlargement ran in one request. | [Color tests](color.md) |
| Histograms | Full or regional 3×128 bins. A 48×32 region at (72,80) returned 1,536 samples per channel in the expected bin. | [Direct controls](../RESEARCH.md#calling-the-scaler) and [VideoToolbox comparison](prior-art.md) |
| Frame analysis | Five input patterns yielded the same 380-byte statistics with and without image writeback. Horizontal and vertical edges produced distinct responses. | [Analysis and adaptive feedback](stats.md) |
| Enhancement | NV12 detail changes with DigitalZoom strength and with previous-frame measurements. A plain enhancement flag has a smaller effect on the synthetic chart. | [Stats probe](../probes/stats.m) |
| Asynchronous transfer | A GPU producer signaled readiness, the scaler signaled completion, and a GPU consumer saw the expected values. | [C and Rust](../msr/) and [timings](performance.md) |

## Geometry and options

`IOSurfaceAcceleratorTransformSurface` takes a 48-byte rectangle descriptor in argument five. The source x, y, width and height are 64-bit values with 16 fractional bits. The four destination fields are unsigned 32-bit integers. See the [earlier crop implementation](https://github.com/GBMilady/flashcua-apple9/blob/67e9802605ce04cb2bc7831a9565ce75ebbe1cdc/src/flashcua_msr.mm#L411-L430). We tested integer positions.

`kIOSurfaceAcceleratorSymmetricTransformKey` resolves to `Transform`. Number the input quadrants 1, 2, 3, 4 in row order. These are the output centers on a square image.

| Value | Output | Effect |
|---:|---|---|
| 0 | 1234 | Identity |
| 1 | 3412 | Flip vertically |
| 2 | 2143 | Flip horizontally |
| 3 | 4321 | Rotate 180° |
| 4 | 3142 | Rotate clockwise 90° |
| 5 | 4231 | Reflect across the secondary diagonal |
| 6 | 1324 | Transpose |
| 7 | 2413 | Rotate counterclockwise 90° |

On a high-frequency opaque BGRA chart at 2×, `DirectionalScalingEnable`, `FixUpscaling` and `DisablePseudoLinearScaling` changed 40,867, 64,962 and 44,075 of 65,536 pixels respectively versus default. A change count says nothing about quality. The four `WriteOnlyMode*` components produced the requested solid color at both sample points. `ReadOnly` preserved the entire destination sentinel.

`NearestFilter` returned success yet matched the default byte for byte. Only 16,637 pixels matched literal nearest-neighbor replication. Neither `PixelAveraging`, `EdgeMirroring`, `SymmetricScaling`, `ForceMaxSpeed`, `ZeroFill`, `AlphaOverride`, `DitherControl`, `ITUVariantCSCEnable`, `HDREnable` nor `NoiseEstimationEnable` changed this particular chart. The applications of those options can depend on format, operation and metadata. `FilmGrainEnable` alone, the border-fill combination and BGRA enhancement returned errors.

Direct histogram mode 0 failed. Mode 1 returned the expected regional counts. Mode 2 accepted eight thresholds but returned zero counts in the same readback layout. The [VideoToolbox histogram](prior-art.md) has separate region behavior.

## Programmable filters

The [A11 analysis by Nik300](https://github.com/Nik300/viva-gpu/blob/0ae7192f9b9231219d40147cf13d216f4b0656e7/docs/ABI-IOSURFACEACCELERATOR.md) describes QuartzCore's filter layout. On this M4 Max, `IOSurfaceAcceleratorSetCustomFilter` accepted four banks of signed 32-bit coefficients. The two vertical banks have nine taps each, the two horizontal banks have 15 each, with 32 phases per tap. The driver reports 12 fractional coefficient bits. The probe passes the output/input ratio multiplied by 32,768 on each axis, then sets `CustomFilter` on the transfer.

We tested a single center tap of 4,096 and a three-tap blur of 1,024 / 2,048 / 1,024. At 1× on a 64 → 192 step, the center tap left the edge intact and the blur produced 115 and 171 in the two adjacent samples. At 2× the center tap shifted the edge one output pixel relative to exact 2× replication.

**Pixel art caveat.** Moving phases 16–31 back one tap and disabling pseudo-linear scaling reproduced a smooth coordinate ramp exactly. On a high-frequency RGB pattern, only 16,641 of 65,536 output pixels matched replication. The worst channel error was 49. These coefficients are unsuitable for exact pixel art. The mechanism behind the content-dependent difference remains open.

## Size and format limits

The driver advertises 4–65,536 pixels per axis for ordinary input and output, 32–32,768 for ASE input, up to 8× ordinary enlargement, and reductions up to 8× horizontally and 4× vertically. These are individual limits. The tests allocate modest buffers and check the center pixel after successful calls.

- Directional 31×32 → 62×64 failed. 32×32 → 64×64 and 65×65 passed. The driver accepted a 2× stretch on either axis alone.
- 64×64 → 512×512 passed only with the default scaler. 576×576 failed with both settings. Reducing 512×512 to 64×128 passed only with default. 64×64 failed with both settings.
- Directional scaling accepted 720p → 1080p, 720p → 4K, 1440p → 4K and 1080p → 4K. Acceptance does not imply the same filter response.

The [format probe](../probes/formats.m) routes two uniform BGRA levels, 64 and 192, through each candidate format, doubles its dimensions from 128² to 256², then converts back to BGRA. It checks one blue sample on each result. A failure at allocation or conversion leaves that format's scaler support undetermined.

| Route through a Core Video format | Result |
|---|---|
| `BGRA`, `l10r`, `w30r`, `w40a`, `l64r`, `RGhA` | Plain and directional returned both levels within one code. Enhancement rejected. |
| `yuvs`, `420v`, `420f`, `422v`, `422f`, `444v`, `444f`, `x420`, `xf20`, `x422`, `xf22`, `x444`, `xf44` | All three settings returned both levels within one code. Flat fields cannot establish enhancement quality. |
| `RGBA`, `ABGR`, `L565` | Core Video allocation failed with these properties. |
| `ARGB`, `w40m`, `RGfA`, `L008`, `L010`, `L012`, `L016`, `L00h`, `2vuy`, `y420` | Initial conversion from BGRA failed. |

For a game, start with SDR BGRA after tone mapping. A successful `RGhA` transfer [clipped highlight values above 2](color.md#fp16-limits). Keep the two surfaces' color tags consistent.

## Open questions

The framework exports a sharpener creation option, transform estimates, variable-rate scaling, swap and blit variants, capture, scheduling and diagnostic functions. The inventory also contains interchange compression, tiling, programmable bins and film grain. This work does not establish usable configurations for all of them, every format pair, the physical filter algorithm, or all T1 control packets. The kernel test, timeout injection and guest-processing interfaces are outside the image tests.

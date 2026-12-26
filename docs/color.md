# Color conversion and HDR on M4 Max

The scaler converted between RGB and YCbCr, applied color remaps, and tone mapped a PQ ramp while both ASE counters stayed flat. Adding directional scaling to the tone map activated ASE in the same transfer. For games, start with the scene **after tone mapping**. The FP16 path clipped bright values in our test.

[Probe source](../probes/color.m) · [Pixel samples and counters](../probes/color-results.txt) · Mac16,6, macOS 27.3 (26C62)

```sh
make color observe
./observe ./color sdr
./observe ./color fp16
./observe ./color hdr
./observe ./color combined
```

## Matrix, primaries and remaps

The SDR chart contains 512 colors on an 8×8×8 RGB grid. The probe samples the centers of 32×32 patches, away from chroma boundaries. Setting only the NV12 buffer’s `kCVImageBufferYCbCrMatrixKey` chose the matrix in both directions.

| Matrix on `420v` | Red → Y, Cb, Cr | Green | Blue |
|---|---|---|---|
| Untagged or [BT.601](https://www.itu.int/rec/R-REC-BT.601-7-201103-I/en) | 81, 90, 241 | 145, 54, 34 | 41, 241, 110 |
| [BT.709](https://www.itu.int/rec/R-REC-BT.709-6-201506-I/en) | 63, 102, 241 | 173, 41, 26 | 32, 241, 118 |
| [BT.2020](https://www.itu.int/rec/R-REC-BT.2020-2-201510-I/en) | 74, 97, 241 | 164, 47, 25 | 29, 241, 119 |

Across the chart, each YCbCr channel stayed within one code of the corresponding rounded video-range formula. The round trip to BGRA stayed within two. The untagged result applies to this 1024×512 input.

**Set both endpoints’ color metadata.** With BT.709 primaries and transfer function on both BGRA buffers the 512 samples matched exactly. Leaving the destination untagged changed 504, by up to 11 codes. Changing only the output primaries mapped red to (231, 45, 32) for P3-D65 and (201, 65, 31) for BT.2020. Gamut accuracy remains untested.

`kDisplayColorRemapModeKey` works directly on untagged BGRA → BGRA here. Mode 0 preserved the colors, 1 inverted RGB, 2 produced weighted gray (0.299 R + 0.587 G + 0.114 B), 3 averaged RGB and 4 inverted weighted gray. The weighted modes differed from the rounded formulas by at most one code. The other three matched exactly.

## HDR tone mapping

The input is 10-bit video-range `x420`, BT.2020 primaries and matrix, neutral chroma and [BT.2100 PQ](https://www.itu.int/dms_pubrec/itu-r/rec/bt/R-REC-BT.2100-3-202502-I%21%21PDF-E.pdf#page=6). The output is 8-bit BT.709 `420v`. These numbers are **output luma codes** at fixed input luminances.

| Transfer | 10 nits | 100 | 203 | 400 | 1,000 | 2,000 |
|---|---:|---:|---:|---:|---:|---:|
| Default or `HDREnable` alone | 20 | 37 | 46 | 59 | 84 | 112 |
| Operation 1, panel 100 | 93 | 235 | 255 | 255 | 255 | 255 |
| Operation 3, panel 100 | 70 | 149 | 178 | 204 | 235 | 255 |
| Operation 3, panel 400 | 49 | 114 | 145 | 180 | 235 | 255 |

Operation 3 retained highlight differences through 1,000 nits. Some brighter bands exceeded nominal video white (235). A player that clamps to that range will lose them. Retagging the same codes as HLG changed the curve. This controls for metadata only, since the HLG ramp no longer represents the same luminances.

[GBMilady’s implementation](https://github.com/GBMilady/flashcua-apple9/blob/67e9802605ce04cb2bc7831a9565ce75ebbe1cdc/src/flashcua_msr.mm#L229-L285) identified the type 3 configuration path. The probe reproduces it on this build in four steps.

1. Initialize the private `HDRProcessor` with engine 1 and explicit UI primaries. Leaving the primaries null caused a `CFEqual` trap during generation in an exploratory run.
2. Use the exported metadata constants. For example, `kHDRProcessingCurrentMaxPanelNitsKey` resolves to `CurrentMaxPanelNits`. The 400-nit case also changes EDR factor and maximum extended range from 1 to 4.
3. Generate the configuration for the actual source, destination and metadata. The framework returned `-17000` and 48,416 bytes. Its generator compares the validation result against `-0x4268` (−17000) before processing. The probe checks both status and data length.
4. Pass `HDREnable` and a type 3 descriptor under `kIOSurfaceAcceleratorComm`. The descriptor borrows the configuration bytes through the synchronous transfer. Regenerate when metadata changes. The private layout may vary by OS.

With operation 3 and panel 100, adding 2× directional scaling preserved all 16 sampled band centers. The combined run recorded one transfer, one interrupt and a PWR296 delta of 11,744. The six unscaled HDR transfers recorded six interrupts with no ASE counter changes. These are system-wide observations. They do not establish energy use, scene-adaptive behavior or quality on moving footage.

## FP16 limits

At 2×, `RGhA` → `RGhA` preserved the sampled gray levels −0.25, 0, 0.18, 0.5, 1 and 2 to FP16 precision. Both 4 and 8 became 2. This held with the default and directional filters, with either untagged buffers or matching linear BT.709 tags. For linear BT.709 → sRGB BGRA, even input zero produced 255 in the sampled red channel. All transfers returned success. Verify pixel values before using a scene-linear render target directly.

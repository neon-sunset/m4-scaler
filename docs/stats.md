# Frame analysis and adaptive enhancement

The M4 Max can return a **380-byte frame measurement** with each transfer. The data distinguishes horizontal and vertical detail, and feeding it back into Apple's control generator changes the next frame. The RGB histogram in [scaler.m](../scaler.m) is a separate interface.

Run `make stats && ./stats` from the repo root. The [probe](../probes/stats.m) uses generated 640×360 video-range NV12 frames and a 1280×720 destination. [Recorded output](../probes/stats.txt) is from macOS 27.3 (26C62) on T6041.

## What the measurements show

| Input luma | totalValid | maxAbsH1 | maxAbsV1 | H1 bin 7 | V1 bin 7 |
|---|---:|---:|---:|---:|---:|
| Constant 128 | 0 | 0 | 0 | 0 | 0 |
| Vertical bars | 208,884 | 205,668 | 0 | 208,884 | 0 |
| Horizontal bars | 208,884 | 0 | 205,668 | 0 | 208,884 |
| Uniform noise, 16–235 | 187,739 | 688,236 | 663,432 | 186,529 | 186,379 |
| Uniform noise, 112–143 | 208,884 | 101,580 | 98,495 | 199,915 | 199,642 |

The bars alternate between 60 and 190 every eight input pixels. Rotating them swaps the dominant axis. Both noise patterns returned `UINT32_MAX` for `sumAbsHV0`, so that field cannot rank their intensity. These are filter responses in raw hardware units. They do not identify objects or establish a calibrated noise scale.

**Analysis only.** Adding `kIOSurfaceAcceleratorReadOnly` returned byte-identical measurements for all five patterns and left all 1,382,400 visible destination bytes unchanged across the Y and UV planes. The probe still supplies a destination surface.

**Feedback.** Two fresh `AdaptiveControl` generators processed the same sequence. One received the previous transfer's measurements and the other always received zeros. The first outputs matched. With identical low-amplitude noise on frame 1, the control packets differed and 468,404 of 921,600 output luma samples changed. This demonstrates a feedback loop across frames. There is no motion-vector input in this test.

**Strength.** On the same noise, `DigitalZoom` strength 1.0 changed 831,897 luma samples relative to 0.0. No image quality metric was used.

## Reproducing the control path

[Zhuowei Zhang's 2023 probe](https://github.com/zhuowei/LearningIOSurfaceAccelerator/blob/ceadc09751537fe25f7ef63b637b1e8677c3f03c/snakes.swift#L4-L26) identified the communication record and type numbers. [@GBMilady's Probe 63](https://github.com/GBMilady/flashcua-apple9/blob/67e9802605ce04cb2bc7831a9565ce75ebbe1cdc/docs/ARCHITECTURE.md#L99) reported the five control entries. On the tested macOS build, QuartzCore's `CA::ASEScalerStatistics::create_iosa_params` constructs the record and `update_with_stats` copies 0x17c bytes back. These routines show a system integration path. They do not tell us how often it runs.

1. Initialize `ASEProcessing` with `{0, 4, width, height}` for adaptive control or type 2 for digital zoom. Set both destination dimensions. Keep a separate processor per sequence.
2. Pass the source and previous measurement to `processFrameWithInput:Measurement:outputData:`. Use zeros initially. QuartzCore treats −18000 as success. The returned 1,044-byte data object contains 988 occupied bytes, comprising an 8-byte header, five 8-byte headers (`fram` through `fraq`) and 940 bytes of payload. Pass the complete generated object unchanged.
3. Put the 40-byte communication record in an `NSData` within the `kIOSurfaceAcceleratorComm` array. Input type 4 references the generated data, output type 1 references the 380-byte measurement. Keep both alive through completion.
4. Set `kIOSurfaceAcceleratorEnhanceEnable`. With the control packet and enhancement enabled, the grain test returned directional detail regardless of the directional scaling and noise estimation flags. Without a packet all eight combinations left the measured fields zero.

The field layout follows the Objective-C method encoding and the loads in `-[ASEProcessingT0 printAseMeasurementOutput:]`, matched to its log strings. It contains 15 scalar words, four 8-bin distributions and three 16-bin distributions. This probe targets the T0 interface. T1 has a different measurement layout.

The framework also names a processing type 8, `EnhanceOnly`. A separate test of that type on this T0 build hit an assertion in `processPixelWithInput_V2`. The working probe uses types 2 and 4. The transfer option `EnhanceEnable` is independent of that type number.

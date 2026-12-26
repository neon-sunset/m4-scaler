# Who uses the scaler?

**VideoToolbox used MSR on this M4 Max.** A default NV12 transfer ran through the scaler with both ASE counters idle. These are separate observations. Neither tells us how often WindowServer, camera apps or games use ASE.

## macOS 27.3 (26C62)

[Probe](../probes/vt.m) · [Per-process runs with system-wide counters](../probes/vt.txt) · [Apple’s documented pixel transfer properties](https://developer.apple.com/documentation/videotoolbox/pixel-transfer-properties)

```sh
make observe vt
for mode in plain ase hist roi reuse sw pq auto 709; do
    ./observe ./vt "$mode"
done
```

The first six modes scale a 640×360 NV12 image with four distinct luma levels to 1280×720. The last three convert a 16-step BT.2020 PQ ramp from 10-bit `x420` to 8-bit `420v` at the original size.

| Mode | Observation |
|---|---|
| `plain`, `sw` | One MSR transfer by default. Disabling hardware and GPU transfers changed the edge samples and left both MSR usage counts flat. |
| `ase` | VideoToolbox exports `EnableASEDirectionalScaling`, `EnableASENoiseEstimation`, `ASEProcessingType` and `ASEEnhancementStrength` property keys. Setting and reading each on a pixel transfer session returned `kVTPropertyNotSupportedErr` (−12900). The subsequent transfer matched the default edge samples. |
| `hist` | The unlisted `EnableHistogram` property worked. `HistogramData` returned 1,536 bytes. All 128 luma bins matched a CPU count of the 921,600 output pixels. The other two channels each totaled 57,600. |
| `roi`, `reuse` | Four 320×120 `HistogramRectangle` requests read back correctly, yet only the top-left histogram matched the requested pixels. With fresh sessions all four matched a count at (Y, 0). Reusing a session gave the first region’s counts each time. These coordinates describe the observed matches on this chart. Use the [direct scaler probes](../probes/features.txt) to compare. |
| `pq` | The default transfer advanced MSR once, retained the PQ tag and reduced bit depth. |
| `auto`, `709` | The private automatic HDR conversion option and an explicit BT.709 destination produced the same 16 luma samples and BT.709 transfer tag. Neither advanced MSR. The [direct HDR test](color.md) did. |

On this Mac the scaler driver’s open clients included `WindowServer` and `mediaanalysisd`. An open client does not prove which operations it submits. The installed binaries reveal other possible clients. VideoToolbox imports directional scaling, enhancement, custom filters and histogram readback. QuartzCore imports shared events, HDR, film grain and the ASE processor class. CMImaging imports border fill, histogram, custom filters and shared events. Imports establish a dependency. They cannot establish that a specific feature ran.

```sh
for f in Frameworks/VideoToolbox Frameworks/QuartzCore PrivateFrameworks/CMImaging; do
    xcrun dyld_info -imports "/System/Library/$f.framework/${f##*/}" |
        grep -E 'from (IOSurfaceAccelerator|ASEProcessing)'
done
```

## Earlier work

- **2016.** [WebKit](https://github.com/WebKit/WebKit/commit/13327d1bb1c64e61ddb10ca179d8ac1a7483d1b8) already used asynchronous surface transforms. Its [completion structure](https://github.com/apple-oss-distributions/WebKit/blob/2331c43da3e7123e51ba8682d7ec023b8591460e/Source/WTF/wtf/spi/cocoa/IOSurfaceSPI.h#L153-L170) and [run-loop setup](https://github.com/WebKit/WebKit/blob/c489f044eb97d511db155205be295bb3c98a790e/Source/WebCore/platform/graphics/cocoa/IOSurface.mm#L901-L958) are useful ABI references. The [build condition](https://github.com/WebKit/WebKit/blob/c489f044eb97d511db155205be295bb3c98a790e/Source/WTF/wtf/PlatformHave.h#L401-L403) limits this path to iOS-family devices.
- **2018.** [KeenLab’s driver diagram](https://i.blackhat.com/us-18/Wed-August-8/us-18-Chen-KeenLab-iOS-Jailbreak-Internals.pdf#page=20) separates color conversion, scaling, dithering and color management on iOS.
- **2023.** [Asahi’s M2 device tree](https://github.com/torvalds/linux/blob/2d5ce3fbef324295f7c210f29d724b44b5642cb2/arch/arm64/boot/dts/apple/t8112-pmgr.dtsi#L788-L795) identifies an ASE power domain under MSR. [Zhuowei Zhang](https://github.com/zhuowei/LearningIOSurfaceAccelerator/blob/81f710d9b61ec017a102d23e210df0beffa662aa/snakes_bridging.h#L9-L25) published the directional flag and [reported an unsuccessful ASE experiment](https://github.com/zhuowei/LearningIOSurfaceAccelerator/blob/ceadc09751537fe25f7ef63b637b1e8677c3f03c/README.md) on a macOS 13 beta.
- **November 2026.** [Nik300’s A11 analysis](https://github.com/Nik300/viva-gpu/blob/0ae7192f9b9231219d40147cf13d216f4b0656e7/docs/ABI-IOSURFACEACCELERATOR.md) covers transform rectangles, histogram layout, callbacks and multiple iOS clients. Its offsets are build-specific.
- **December 2026.** [AetherEngine](https://github.com/superuser404notfound/AetherEngine/blob/389c85a9487612eb45aa762ec0a476b9e95073ad/docs/measurements.md#L1051-L1069) sampled an M1 Max playback thread inside `IOSurfaceAcceleratorTransformSurface`. Moving the copy to a separate queue reduced decoder stalls. [Z-tar’s Swift demo](https://github.com/Z-tar/MSRScalerDemo/blob/6e3652fec625f8592b6229c2dcf2b63667d051da/Sources/MSRScaler.swift#L62-L163) compares directional scaling, enhancement and bilinear filtering on NV12 video.

## @GBMilady’s M3 Pro work

The [original post](https://x.com/GBMilady/status/2136336299485200797) and [follow-up](https://x.com/GBMilady/status/2136445831070814435) led to this repo. The 26 December [FlashCUA source](https://github.com/GBMilady/flashcua-apple9/blob/67e9802605ce04cb2bc7831a9565ce75ebbe1cdc/src/flashcua_msr.mm#L411-L542) goes further. It combines fixed-point crop rectangles, transforms, remapping, pixel averaging and output-space histograms. It retries some failures without the requested filters, so transfer success alone cannot establish which options ran.

The same revision contains a [type 3 HDR configuration](https://github.com/GBMilady/flashcua-apple9/blob/67e9802605ce04cb2bc7831a9565ce75ebbe1cdc/src/flashcua_msr.mm#L229-L285), an [FP16 handoff to the ANE](https://github.com/GBMilady/flashcua-apple9/blob/67e9802605ce04cb2bc7831a9565ce75ebbe1cdc/src/flashcua_silicon_compute.mm#L515-L565) and a [C interface](https://github.com/GBMilady/flashcua-apple9/blob/67e9802605ce04cb2bc7831a9565ce75ebbe1cdc/src/flashcua_msr.h#L19-L67). Its [roadmap](https://github.com/GBMilady/flashcua-apple9/blob/67e9802605ce04cb2bc7831a9565ce75ebbe1cdc/docs/ARCHITECTURE.md#L95-L99) reports shared events and programmable ASE peaking. The M4 Max [event test](../probes/async.txt) checks synchronization independently.

A 26 December 2026 search of crates.io for `IOSurfaceAccelerator` and public Rust code for the transfer and transform symbols found no reusable macOS ASE crate. This search would miss bindings that resolve symbols indirectly.

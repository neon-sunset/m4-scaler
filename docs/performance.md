# When offloading scaling helps

For this 3D scene, try fused bilinear first when its image quality is acceptable. ASE was competitive with MetalFX Spatial in throughput when rendering ahead, but the results depend on frame pacing. None of these tests establishes a laptop battery-life advantage.

## CPU submission versus completion

[Probe](../probes/latency.m) · [Results](../probes/latency.txt) · `make latency && ./latency`

| Work, one command in flight | Median CPU submit | Median through completion |
|---|---:|---:|
| Conventional Metal, 4 KiB fill | 1.54 µs | 116.96 µs |
| Metal 4 API, 4 KiB fill | 1.38 µs | 96.17 µs |
| ASE 64² → 128² | 38.58 µs | 112.96 µs |
| ASE 64² → 128² with events | 39.88 µs | 120.83 µs |
| ASE 1080p → 4K | 94.71 µs | 3,469.46 µs |
| ASE 1080p → 4K with events | 140.46 µs | 3,494.88 µs |

501 iterations after 32 warmups. The GPU rows time the commit of an already encoded command, followed by callback delivery and a semaphore wakeup. The [Metal 4 queue](https://developer.apple.com/documentation/metal/mtl4commandqueue/commit%28_%3Aoptions%3A%29) reuses an allocator and command buffer. The test checks the last byte after each fill.

The ASE rows time the entire `msr_submit` call, including option construction, then `msr_wait` and callback delivery. The producer event is already signaled. These measure different amounts of work. CPU submission time alone cannot predict when the pixels are available. The separate [GPU handoff test](../probes/async.txt) submitted before committing its producer and measured 130 µs median.

## Pipelined 3D scene

[Recorded passes](../probes/pipeline.jsonl) · [Renderer](../demo/viewport.m) · [Runner](../probes/pipeline.py)

```sh
make viewport observe
./viewport --pipeline verify
./viewport --pipeline ase
./viewport --pipeline metalfx 60
/usr/bin/python3 probes/pipeline.py
```

All modes render the same camera sequence into a 3840×2160 output with the same static 4K HUD. The async modes use two slots. Metal renders the next frame while an earlier frame is in flight. The ASE path uses two producer surfaces, two destinations, two accelerator instances, and separate Metal queues for world and UI. The synchronous ASE path waits between every stage. Throughput includes draining both slots. Latency runs from CPU encoding start through the final completion callback, or the synchronous return. Neither includes display or input processing.

| World path | Frames/s | Median latency | p95 latency |
|---|---:|---:|---:|
| 1080p, bilinear sampling during HUD composition | 210.80 | 9.31 ms | 11.00 ms |
| 1080p, asynchronous directional ASE | 200.51 | 9.67 ms | 11.56 ms |
| 1080p, [MetalFX Spatial](https://developer.apple.com/documentation/metalfx/mtlfxspatialscaler) perceptual mode | 188.81 | 10.39 ms | 11.94 ms |
| 1080p, synchronous directional ASE | 72.75 | 13.67 ms | 16.82 ms |
| Native 4K | 55.16 | 36.18 ms | 52.39 ms |

Medians across three uncapped passes of 300 timed frames after 16 warmups per mode. The different filters do not produce equivalent images. The 2.76× throughput increase from synchronous to asynchronous ASE includes buffering, another scaler, and different scheduling. We did not isolate their individual contributions. The correctness run compared all visible BGRA bytes on twelve 4K outputs with the serial path. They matched. Separate from that check, the uncapped ASE passes each counted 158 transfers per scaler including warmup.

## At 60 frames/s

The three short paced passes per mode gave median p95 latency of 14.08 ms for fused bilinear, 14.09 ms for MetalFX and 27.52 ms for asynchronous ASE. These are offscreen completion times. With two frames in flight the pipeline can sustain the target rate even if one frame takes longer than 16.67 ms.

The whole-machine power counters refreshed in batches of roughly a minute. We ran two longer sequences in opposite orders and used 3,660 timed frames per pass. The two longer camera sequences use the same path in all three modes.

```sh
/usr/bin/python3 probes/power.py
/usr/bin/python3 probes/power.py --reverse
```

[Forward order](../probes/power.jsonl) · [Reverse order](../probes/power-reverse.jsonl)

| Mode | p95 frame time (ms) | GPU model (W) | Whole Mac estimate (W) |
|---|---:|---:|---:|
| Fused bilinear | 14.35 / 13.35 | 2.83 / 2.80 | 18.50 / 17.87 |
| Asynchronous ASE | 28.06 / 25.50 | 2.95 / 2.93 | 21.91 / 19.42 |
| MetalFX Spatial | 13.92 / 14.28 | 3.46 / 3.54 | 18.82 / 23.98 |

Each cell gives the first and second runs in order. All six averaged 60.00 fps. Fused bilinear had lower GPU readings and lower whole-machine estimates than ASE in both passes. ASE's GPU reading was below MetalFX's both times, while the whole-machine ordering reversed. These observations favor the fused path for this workload when its filtering is sufficient. They do not identify an energy cost for ASE in isolation.

The GPU value is the IOReport GPU Energy delta divided by the observed process lifetime, including setup and warmup. The MSR energy channel stayed flat in all six long passes even though both ASE activity counters advanced during ASE runs. One short native-4K trial recorded 8,460 mJ on the MSR channel with both ASE counters idle. We cannot attribute that delta to an individual transfer.

The whole-Mac estimate uses the change in `AccumulatedSystemLoad` divided by the change in `SystemLoadAccumulatorCount` and 1,000, treating samples as milliwatts. See the [independent SystemLoad check](https://deallocatedobjects.com/posts/reading-mac-battery-health-from-iokit) for evidence on units. Each pass spanned one batch of 59 or 60 samples. This undocumented telemetry updates in batches, so its window only approximately aligns with rendering. The laptop was on external power with other applications open. Background work, display, cooling, CPU and memory are included. The GPU reading is part of that total and must not be added again.

# msr-scaler

Experimental Apple Silicon library for asynchronous IOSurface transfers. The same Objective-C implementation backs the [C interface](msr.h) and [Rust crate](src/lib.rs). It loads the private IOSurfaceAccelerator framework at runtime. Tested on an M4 Max with macOS 27.3 (26C62). Keep a fallback for other machines, OS versions and sandboxes.

Use `Default` for scaling or pixel conversion, `Directional` for a 2× upscale, and `Enhance` for video-range NV12. The library intentionally exposes this small set. The [research probes](../docs/capabilities.md) cover additional private features.

## Rust

Use a path dependency from a sibling checkout. Building requires Xcode and no third-party crates.

```toml
[dependencies]
msr-scaler = { path = "../m4-scaler/msr" }
```

```rust
use msr_scaler::{Error, Events, Mode, Stream};
use std::ffi::c_void;

// The caller owns valid IOSurfaces and Metal shared events.
unsafe fn submit_frame(stream: &mut Stream, src: *mut c_void, dst: *mut c_void,
                       events: &Events) -> Result<(), Error> {
    unsafe { stream.submit(src, dst, Mode::Directional, Some(events)) }
}
```

Call `Stream::open()?` once per in-flight frame slot. Use `None` when the input is ready and the CPU will wait for completion. `stream.wait(0)` polls and `stream.wait(2000)` allows two seconds. A `TIMEOUT` leaves the transfer pending. A second submission to a busy stream returns `BUSY`. The stream is thread-affine. Drop drains outstanding work.

## Metal or C++

Build `make libmsr.a` in the repo root and link with Foundation and IOSurface. Allocate two distinct, compatible surfaces up front. The [renderer](../demo/viewport.m) creates a pair per slot, then runs this sequence with distinct shared events per slot and increasing values.

```objc
[producer encodeSignalEvent:ready value:v];
[producer commit];
msr_events events = {(__bridge void *)ready, v, (__bridge void *)done, v};
int status = msr_submit(stream, src.iosurface, dst.iosurface, MSR_DIRECTIONAL, &events);
if (status) return status;
[consumer encodeWaitForEvent:done value:v];
// Encode work that reads dst, then commit the consumer.
```

- Use `msr_open(&stream)` and check the result. Keep a stream on the same thread for its lifetime. The callback runs in a private CFRunLoop mode pumped by `msr_wait`.
- Submit retains both surfaces and the event objects until completion. An immediate error means the consumer must skip its wait. Verify event support on the target build before enabling this path. The private API offers no portable guarantee of a completion signal after a device error.
- The producer must signal even if the renderer abandons the frame. Never issue a GPU wait ahead of its producer on the same queue. The demo uses a second queue for composition.
- Check `msr_wait` before recycling a slot. Also wait for the last GPU consumer before overwriting its surface. A timeout does not cancel GPU work. `msr_close` can block indefinitely on an unsignaled dependency.

## Check the hardware

Run in an unsandboxed terminal from the repository root.

```sh
cargo test --manifest-path msr/Cargo.toml --offline -- --include-ignored
make async-test observe viewport
./observe ./async-test
./viewport --pipeline verify
```

The Rust test releases the source after submitting and checks every output byte for two uniform patterns. The [Metal test](../probes/async.m) withholds the producer, tests busy and timeout behavior, then validates a GPU readback on 120 frames. The viewport compares twelve complete 4K outputs with the synchronous path. [Measurements](../docs/performance.md)

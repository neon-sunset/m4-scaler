use msr_scaler::{BUSY, Mode, Stream};
use std::ffi::c_void;
use std::ptr::{null, null_mut};

type Ref = *mut c_void;

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    static kCFTypeDictionaryKeyCallBacks: u8;
    static kCFTypeDictionaryValueCallBacks: u8;
    fn CFRelease(object: Ref);
    fn CFDictionaryCreate(
        alloc: Ref,
        keys: *const Ref,
        values: *const Ref,
        count: isize,
        key_callbacks: *const u8,
        value_callbacks: *const u8,
    ) -> Ref;
}

#[link(name = "CoreVideo", kind = "framework")]
unsafe extern "C" {
    static kCVPixelBufferIOSurfacePropertiesKey: Ref;
    fn CVPixelBufferCreate(
        alloc: Ref,
        width: usize,
        height: usize,
        format: u32,
        attrs: Ref,
        pixel_buffer: *mut Ref,
    ) -> i32;
    fn CVPixelBufferGetIOSurface(pixel_buffer: Ref) -> Ref;
    fn CVPixelBufferLockBaseAddress(pixel_buffer: Ref, flags: u64) -> i32;
    fn CVPixelBufferUnlockBaseAddress(pixel_buffer: Ref, flags: u64) -> i32;
    fn CVPixelBufferGetBaseAddress(pixel_buffer: Ref) -> *mut u8;
    fn CVPixelBufferGetBytesPerRow(pixel_buffer: Ref) -> usize;
}

fn image(size: usize, value: u8) -> Ref {
    unsafe {
        let keys = &raw const kCFTypeDictionaryKeyCallBacks;
        let values = &raw const kCFTypeDictionaryValueCallBacks;
        let empty = CFDictionaryCreate(null_mut(), null(), null(), 0, keys, values);
        let attrs = CFDictionaryCreate(
            null_mut(),
            &kCVPixelBufferIOSurfacePropertiesKey,
            &empty,
            1,
            keys,
            values,
        );
        let mut image = null_mut();
        assert_eq!(
            CVPixelBufferCreate(
                null_mut(),
                size,
                size,
                u32::from_be_bytes(*b"BGRA"),
                attrs,
                &mut image
            ),
            0
        );
        CFRelease(attrs);
        CFRelease(empty);
        assert_eq!(CVPixelBufferLockBaseAddress(image, 0), 0);
        CVPixelBufferGetBaseAddress(image)
            .write_bytes(value, CVPixelBufferGetBytesPerRow(image) * size);
        assert_eq!(CVPixelBufferUnlockBaseAddress(image, 0), 0);
        image
    }
}

#[test]
#[ignore = "requires the M4 Max scaler outside the sandbox"]
fn transfer_and_reuse() {
    let mut stream = Stream::open().unwrap();
    unsafe {
        let dst = image(128, 0);
        for value in [64, 192] {
            let src = image(64, value);
            let a = CVPixelBufferGetIOSurface(src);
            let b = CVPixelBufferGetIOSurface(dst);
            stream.submit(a, b, Mode::Directional, None).unwrap();
            assert_eq!(stream.submit(a, b, Mode::Default, None), Err(BUSY));
            CFRelease(src);
            stream.wait(2000).unwrap();
            assert_eq!(CVPixelBufferLockBaseAddress(dst, 1), 0);
            let stride = CVPixelBufferGetBytesPerRow(dst);
            for y in 0..128 {
                let row = std::slice::from_raw_parts(
                    CVPixelBufferGetBaseAddress(dst).add(y * stride),
                    128 * 4,
                );
                assert!(row.iter().all(|&v| v == value));
            }
            assert_eq!(CVPixelBufferUnlockBaseAddress(dst, 1), 0);
        }
        CFRelease(dst);
    }
}

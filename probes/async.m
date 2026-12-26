#import "../msr/msr.h"
#import <CoreVideo/CoreVideo.h>
#import <IOKit/IOReturn.h>
#import <Metal/Metal.h>
#include <assert.h>

static id<MTLTexture> texture(id<MTLDevice> device, int width, int height) {
    CVPixelBufferRef p;
    NSDictionary *attr = @{(id)kCVPixelBufferIOSurfacePropertiesKey:@{},
                           (id)kCVPixelBufferMetalCompatibilityKey:@YES};
    int err = CVPixelBufferCreate(NULL, width, height, 'BGRA', (__bridge CFDictionaryRef)attr, &p);
    assert(!err);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                               width:width height:height mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    d.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> tex = [device newTextureWithDescriptor:d iosurface:CVPixelBufferGetIOSurface(p) plane:0];
    CVPixelBufferRelease(p);
    assert(tex);
    return tex;
}

int main(void) {
    @autoreleasepool {
        msr_stream *s;
        int err = msr_open(&s);
        if (err) { fprintf(stderr, "open 0x%x\n", err); return 1; }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> producer = [device newCommandQueue], consumer = [device newCommandQueue];
        id<MTLSharedEvent> ready = [device newSharedEvent], done = [device newSharedEvent];
        id<MTLTexture> src = texture(device, 1920, 1080), dst = texture(device, 3840, 2160);
        id<MTLBuffer> result = [device newBufferWithLength:256 options:MTLResourceStorageModeShared];
        assert(msr_submit(s, src.iosurface, src.iosurface, MSR_DEFAULT, NULL) == kIOReturnBadArgument);
        enum { count = 120 };
        uint64_t times[count];
        for (int i = 0; i < count; i++) @autoreleasepool {
            uint64_t value = (1ULL << 32) + i;
            msr_events events = {(__bridge void *)ready, value, (__bridge void *)done, value};
            int level = 16 + (i * 71) % 219;
            id<MTLCommandBuffer> draw = [producer commandBuffer];
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = src;
            pass.colorAttachments[0].loadAction = MTLLoadActionClear;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            pass.colorAttachments[0].clearColor = MTLClearColorMake(level / 255., 0, 0, 1);
            [[draw renderCommandEncoderWithDescriptor:pass] endEncoding];
            [draw encodeSignalEvent:ready value:value];

            uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            err = msr_submit(s, src.iosurface, dst.iosurface, MSR_DIRECTIONAL, &events);
            times[i] = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0;
            if (err) { fprintf(stderr, "submit 0x%x\n", err); return 1; }
            if (i == 0) {
                assert(msr_wait(s, 5) == kIOReturnTimeout);
                assert(done.signaledValue == 0);
                assert(msr_submit(s, src.iosurface, dst.iosurface, MSR_DEFAULT, NULL) == kIOReturnBusy);
            }
            id<MTLCommandBuffer> sample = [consumer commandBuffer];
            [sample encodeWaitForEvent:done value:value];
            id<MTLBlitCommandEncoder> blit = [sample blitCommandEncoder];
            [blit copyFromTexture:dst sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(1920,1080,0)
                       sourceSize:MTLSizeMake(1,1,1) toBuffer:result destinationOffset:0
           destinationBytesPerRow:256 destinationBytesPerImage:256];
            [blit endEncoding];
            [sample commit];
            [draw commit];
            err = msr_wait(s, 2000);
            if (err) { fprintf(stderr, "completion 0x%x\n", err); return 1; }
            assert(done.signaledValue == value);
            [sample waitUntilCompleted];
            assert(!draw.error && !sample.error);
            uint8_t *out = result.contents;
            assert(abs(out[2] - level) <= 1 && !out[0] && !out[1] && out[3] == 255);
        }
        qsort_b(times, count, sizeof(*times), ^int(const void *a, const void *b) {
            uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
            return (x > y) - (x < y);
        });
        printf("GPU -> ASE -> GPU 1080p to 4K, %d/120 center pixels verified, 64-bit events\n", count);
        printf("held input for 5 ms: timeout + busy + unsignaled output verified\n");
        printf("submit only p50 %.3f ms p95 %.3f ms\n", (times[59]+times[60])*5e-7, times[113]*1e-6);
        msr_close(s);
    }
}

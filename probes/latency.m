#import "../msr/msr.h"
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>
#include <assert.h>

enum { N = 501, warmup = 32 };
typedef struct {
    uint64_t submit[N], roundTrip[N];
} Samples;

static uint64_t now(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static void report(const char *name, Samples *data) {
    printf("%s", name);
    for (int i = 0; i < 2; i++) {
        uint64_t *p = i ? data->roundTrip : data->submit;
        qsort_b(p, N, sizeof(*p), ^int(const void *a, const void *b) {
            uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
            return (x > y) - (x < y);
        });
        printf(" %s_us=%.2f/%.2f", i ? "roundtrip" : "submit", p[N / 2] / 1e3, p[95 * N / 100] / 1e3);
    }
    puts("");
}

static void gpu(id<MTLDevice> device, BOOL modern) {
    id<MTLBuffer> buf = [device newBufferWithLength:4096 options:MTLResourceStorageModeShared];
    dispatch_semaphore_t complete = dispatch_semaphore_create(0);
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTL4CommandQueue> queue4 = [device newMTL4CommandQueue];
    id<MTL4CommandAllocator> allocator = [device newCommandAllocator];
    id<MTL4CommandBuffer> cmd4 = [device newCommandBuffer];
    assert(queue4 && allocator && cmd4);
    id<MTLResidencySet> residency = [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new]
                                                                    error:nil];
    [residency addAllocation:buf];
    [residency commit];
    [queue4 addResidencySet:residency];
    Samples s;
    for (int i = -warmup; i < N; i++)
        @autoreleasepool {
            uint8_t byte = (uint8_t)(i + warmup);
            uint64_t t;
            if (modern) {
                MTL4CommitOptions *options = [MTL4CommitOptions new];
                [options addFeedbackHandler:^(id<MTL4CommitFeedback> feedback) {
                    assert(!feedback.error);
                    dispatch_semaphore_signal(complete);
                }];
                [allocator reset];
                [cmd4 beginCommandBufferWithAllocator:allocator];
                id<MTL4ComputeCommandEncoder> enc = [cmd4 computeCommandEncoder];
                [enc fillBuffer:buf range:NSMakeRange(0, 4096) value:byte];
                [enc endEncoding];
                [cmd4 endCommandBuffer];
                t = now();
                [queue4 commit:&cmd4 count:1 options:options];
            } else {
                id<MTLCommandBuffer> cmd = [queue commandBuffer];
                id<MTLBlitCommandEncoder> enc = [cmd blitCommandEncoder];
                [enc fillBuffer:buf range:NSMakeRange(0, 4096) value:byte];
                [enc endEncoding];
                [cmd addCompletedHandler:^(id<MTLCommandBuffer> c) {
                    assert(!c.error);
                    dispatch_semaphore_signal(complete);
                }];
                t = now();
                [cmd commit];
            }
            uint64_t sent = now();
            long err = dispatch_semaphore_wait(complete, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
            uint64_t finished = now();
            if (err || ((uint8_t *)buf.contents)[4095] != byte) {
                fprintf(stderr, "iteration %d wait=%ld expected=%u got=%u\n", i, err, byte,
                        ((uint8_t *)buf.contents)[4095]);
                exit(1);
            }
            if (i >= 0) {
                s.submit[i] = sent - t;
                s.roundTrip[i] = finished - t;
            }
        }
    report(modern ? "MTL4" : "MTL", &s);
}

static CVPixelBufferRef surface(int w, int h) {
    CVPixelBufferRef p;
    NSDictionary *attrs = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    int err = CVPixelBufferCreate(NULL, w, h, 'BGRA', (__bridge CFDictionaryRef)attrs, &p);
    assert(!err);
    return p;
}

static void scale(id<MTLDevice> device, int w, int h, BOOL events) {
    msr_stream *stream;
    int err = msr_open(&stream);
    assert(!err);
    CVPixelBufferRef src = surface(w, h), dst = surface(2 * w, 2 * h);
    IOSurfaceRef a = CVPixelBufferGetIOSurface(src), b = CVPixelBufferGetIOSurface(dst);
    id<MTLSharedEvent> ready = [device newSharedEvent], done = [device newSharedEvent];
    Samples s;
    for (int i = -warmup; i < N; i++)
        @autoreleasepool {
            uint8_t byte = (uint8_t)(i + warmup);
            IOSurfaceLock(a, 0, NULL);
            memset(IOSurfaceGetBaseAddress(a), byte, IOSurfaceGetAllocSize(a));
            IOSurfaceUnlock(a, 0, NULL);
            uint64_t v = i + warmup + 1;
            msr_events sync = {(__bridge void *)ready, v, (__bridge void *)done, v};
            if (events) ready.signaledValue = v;
            uint64_t t = now();
            err = msr_submit(stream, a, b, MSR_DIRECTIONAL, events ? &sync : NULL);
            uint64_t sent = now();
            if (!err) err = msr_wait(stream, 2000);
            uint64_t finished = now();
            assert(!err && (!events || done.signaledValue == v));
            IOSurfaceLock(b, kIOSurfaceLockReadOnly, NULL);
            assert(((uint8_t *)IOSurfaceGetBaseAddress(b))[0] == byte);
            IOSurfaceUnlock(b, kIOSurfaceLockReadOnly, NULL);
            if (i >= 0) {
                s.submit[i] = sent - t;
                s.roundTrip[i] = finished - t;
            }
        }
    printf("%dx%d->%dx%d ", w, h, 2 * w, 2 * h);
    report(events ? "ASE+events" : "ASE", &s);
    msr_close(stream);
    CVPixelBufferRelease(src);
    CVPixelBufferRelease(dst);
}

int main(void) {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        printf("N=%d warmup=%d p50/p95, one in flight. Metal fills 4096 bytes.\n", N, warmup);
        gpu(device, NO);
        gpu(device, YES);
        scale(device, 64, 64, NO);
        scale(device, 64, 64, YES);
        scale(device, 1920, 1080, NO);
        scale(device, 1920, 1080, YES);
    }
}

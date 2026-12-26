#import "../ase.h"
#import <CoreVideo/CoreVideo.h>

typedef struct { int version; uint32_t type, width, height; } Config;

typedef struct {
    uint32_t valid, value, activity, maxH[3], maxV[3], maxHV[3], sumHV[3];
    uint32_t h1[8], h2[8], v1[8], v2[8], hv[3][16];
} Stats;

typedef struct {
    uint32_t inType;
    const void *in;
    uint32_t inSize, outType;
    Stats *out;
    uint32_t outSize;
} Comm;

_Static_assert(sizeof(Stats) == 0x17c, "ASE T0 measurements");
_Static_assert(sizeof(Comm) == 0x28, "IOSurfaceAcceleratorComm");

@interface ASEProcessing : NSObject
- (instancetype)initWithConfig:(const Config *)config;
- (void)setDestinationWidth:(uint32_t)w;
- (void)setDestinationHeight:(uint32_t)h;
- (void)setEnhancementStrength:(float)strength;
- (NSInteger)processFrameWithInput:(IOSurfaceRef)src Measurement:(Stats *)stats outputData:(NSData **)data;
@end

extern NSString *const kIOSurfaceAcceleratorComm;
extern NSString *const kIOSurfaceAcceleratorReadOnly;
extern uint32_t getCurrentProductType(void), isT1OrNewer(uint32_t product);

enum { Width = 640, Height = 360, DigitalZoom = 2, AdaptiveControl = 4 };
enum { Flat, Vertical, Horizontal, Noise, Grain };
enum { Directional = 1, Enhance = 2, Estimate = 4, ReadOnly = 8 };

static void check(int result, const char *name) {
    if (result) {
        fprintf(stderr, "%s failed (0x%08x)\n", name, result);
        exit(1);
    }
}

static CVPixelBufferRef buffer(int factor) {
    CVPixelBufferRef pb;
    NSDictionary *attrs = @{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{} };
    check(CVPixelBufferCreate(NULL, factor * Width, factor * Height, '420v',
                              (__bridge CFDictionaryRef)attrs, &pb), "buffer");
    return pb;
}

static void fill(CVPixelBufferRef src, int pattern) {
    check(CVPixelBufferLockBaseAddress(src, 0), "lock");
    memset(CVPixelBufferGetBaseAddressOfPlane(src, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(src, 1) * Height / 2);
    uint32_t seed = 1;
    for (int y = 0; y < Height; y++) {
        uint8_t *line = CVPixelBufferGetBaseAddressOfPlane(src, 0) + y * CVPixelBufferGetBytesPerRowOfPlane(src, 0);
        for (int x = 0; x < Width; x++) {
            seed = seed * 1664525 + 1013904223;
            switch (pattern) {
            case Flat:       line[x] = 128; break;
            case Vertical:   line[x] = (x & 8) ? 190 : 60; break;
            case Horizontal: line[x] = (y & 8) ? 190 : 60; break;
            case Noise:      line[x] = 16 + (((seed >> 16) * 220) >> 16); break;
            case Grain:      line[x] = 112 + (seed >> 27); break;
            }
        }
    }
    check(CVPixelBufferUnlockBaseAddress(src, 0), "unlock");
}

static ASEProcessing *processor(uint32_t type) {
    Config config = {0, type, Width, Height};
    ASEProcessing *p = [[ASEProcessing alloc] initWithConfig:&config];
    [p setDestinationWidth:Width * 2];
    [p setDestinationHeight:Height * 2];
    return p;
}

static NSData *generate(ASEProcessing *p, CVPixelBufferRef src, Stats *previous) {
    NSData *data = nil;
    NSInteger result = [p processFrameWithInput:CVPixelBufferGetIOSurface(src) Measurement:previous outputData:&data];
    // QuartzCore uses -18000 as the success value on this path.
    if (result != -18000 || data.length != 0x414) {
        fprintf(stderr, "unexpected ASE result %ld, %zu bytes\n", (long)result, data.length);
        exit(1);
    }
    return data;
}

static Stats transfer(CFTypeRef acc, CVPixelBufferRef src, CVPixelBufferRef dst, NSData *data, int flags) {
    Stats stats = {};
    Comm comm = {data ? 4u : 0u, data.bytes, (uint32_t)data.length, 1, &stats, sizeof(stats)};
    NSDictionary *options = @{
        kIOSurfaceAcceleratorDirectionalScalingEnable: @((flags & Directional) != 0),
        kIOSurfaceAcceleratorEnhanceEnable: @((flags & Enhance) != 0),
        kIOSurfaceAcceleratorNoiseEstimationEnable: @((flags & Estimate) != 0),
        kIOSurfaceAcceleratorReadOnly: @((flags & ReadOnly) != 0),
        kIOSurfaceAcceleratorComm: @[[NSData dataWithBytes:&comm length:sizeof(comm)]],
    };
    check(IOSurfaceAcceleratorTransferSurface(acc, CVPixelBufferGetIOSurface(src), CVPixelBufferGetIOSurface(dst),
              (__bridge CFDictionaryRef)options, NULL, NULL, NULL), "transfer");
    return stats;
}

static int readOnlyChanges(CFTypeRef acc, CVPixelBufferRef src, CVPixelBufferRef dst, NSData *hcu, Stats expected) {
    check(CVPixelBufferLockBaseAddress(dst, 0), "lock destination");
    for (int p = 0; p < 2; p++) {
        size_t bytes = CVPixelBufferGetBytesPerRowOfPlane(dst, p) * CVPixelBufferGetHeightOfPlane(dst, p);
        memset(CVPixelBufferGetBaseAddressOfPlane(dst, p), 0xcd, bytes);
    }
    check(CVPixelBufferUnlockBaseAddress(dst, 0), "unlock destination");
    Stats actual = transfer(acc, src, dst, hcu, Directional | Enhance | ReadOnly);
    check(memcmp(&expected, &actual, sizeof(Stats)), "read-only measurements differ");
    check(CVPixelBufferLockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "lock destination");
    int changed = 0;
    for (int p = 0; p < 2; p++) {
        uint8_t *base = CVPixelBufferGetBaseAddressOfPlane(dst, p);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(dst, p);
        for (size_t y = 0; y < CVPixelBufferGetHeightOfPlane(dst, p); y++)
            for (int x = 0; x < Width * 2; x++) changed += base[y * stride + x] != 0xcd;
    }
    check(CVPixelBufferUnlockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "unlock destination");
    return changed;
}

static int difference(CVPixelBufferRef a, CVPixelBufferRef b) {
    check(CVPixelBufferLockBaseAddress(a, kCVPixelBufferLock_ReadOnly), "lock A");
    check(CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly), "lock B");
    int changed = 0;
    for (int y = 0; y < Height * 2; y++) {
        const uint8_t *left = CVPixelBufferGetBaseAddressOfPlane(a, 0) + y * CVPixelBufferGetBytesPerRowOfPlane(a, 0);
        const uint8_t *right = CVPixelBufferGetBaseAddressOfPlane(b, 0) + y * CVPixelBufferGetBytesPerRowOfPlane(b, 0);
        for (int x = 0; x < Width * 2; x++) changed += left[x] != right[x];
    }
    check(CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly), "unlock B");
    check(CVPixelBufferUnlockBaseAddress(a, kCVPixelBufferLock_ReadOnly), "unlock A");
    return changed;
}

int main(void) {
    @autoreleasepool {
        if (isT1OrNewer(getCurrentProductType())) {
            fprintf(stderr, "This probe requires ASEProcessingT0.\n");
            return 1;
        }
        CFTypeRef acc;
        check(IOSurfaceAcceleratorCreate(NULL, NULL, &acc), "create");
        CVPixelBufferRef src = buffer(1), a = buffer(2), b = buffer(2);
        Stats blank = {};
        fill(src, Grain);
        NSData *hcu = generate(processor(AdaptiveControl), src, &blank);
        const uint32_t *words = hcu.bytes;
        printf("NV12 640x360 -> 1280x720 HCU bytes=%zu count=%u payload=%u\n", hcu.length, words[0], words[1]);
        size_t offset = 2;
        for (unsigned n = 0; n < words[0]; n++) {
            if (offset + 2 > hcu.length / 4) return 1;
            uint32_t tag = words[offset], bytes = words[offset + 1];
            printf("%c%c%c%c %u\n", tag >> 24, tag >> 16 & 255, tag >> 8 & 255, tag & 255, bytes);
            offset += 2 + bytes / 4;
        }
        printf("occupied=%zu\n", offset * 4);
        puts("HCU directional enhance estimate valid value activity maxH1 maxV1");
        for (int input = 0; input <= 1; input++) {
            for (int flags = 0; flags < 8; flags++) {
                Stats s = transfer(acc, src, a, input ? hcu : nil, flags);
                printf("%d %d %d %d %u %u %u %u %u\n", input, !!(flags & Directional), !!(flags & Enhance),
                       !!(flags & Estimate), s.valid, s.value, s.activity, s.maxH[1], s.maxV[1]);
            }
        }
        const char *names[] = {"flat", "vertical", "horizontal", "noise", "grain"};
        puts("pattern valid value activity maxH1 maxV1 sumHV0 H1[7] V1[7] read_only_changed_bytes");
        for (int pattern = Flat; pattern <= Grain; pattern++) {
            fill(src, pattern);
            Stats s = transfer(acc, src, a, hcu, Directional | Enhance);
            int changed = readOnlyChanges(acc, src, b, hcu, s);
            printf("%s %u %u %u %u %u %u %u %u %d\n", names[pattern], s.valid, s.value, s.activity,
                   s.maxH[1], s.maxV[1], s.sumHV[0], s.h1[7], s.v1[7], changed);
            check(changed, "read-only writes");
            if (pattern == Vertical) check(!s.maxH[1] || s.maxV[1], "vertical bars");
            if (pattern == Horizontal) check(s.maxH[1] || !s.maxV[1], "horizontal bars");
        }
        ASEProcessing *zoom = processor(DigitalZoom);
        for (int i = 0; i <= 4; i++) {
            [zoom setEnhancementStrength:i / 4.0f];
            NSData *data = generate(zoom, src, &blank);
            transfer(acc, src, i == 0 ? a : b, data, Directional | Enhance);
            printf("zoom strength=%.2f changed_from_zero=%d/%d\n", i / 4.0, i ? difference(a, b) : 0, Width * Height * 4);
        }
        ASEProcessing *adaptive = processor(AdaptiveControl), *control = processor(AdaptiveControl);
        Stats previous = {};
        puts("frame pattern hcu_changed Y_changed_with_feedback");
        for (int i = 0; i < 36; i++) @autoreleasepool {
            int pattern = i < 32 ? Grain : Vertical;
            fill(src, pattern);
            NSData *feedback = generate(adaptive, src, &previous);
            NSData *baseline = generate(control, src, &blank);
            previous = transfer(acc, src, a, feedback, Directional | Enhance);
            transfer(acc, src, b, baseline, Directional | Enhance);
            int changed = difference(a, b);
            printf("%d %s %d %d\n", i, names[pattern], ![feedback isEqual:baseline], changed);
            if (i == 0) check(changed, "feedback baseline mismatch");
        }
        CVPixelBufferRelease(src);
        CVPixelBufferRelease(a);
        CVPixelBufferRelease(b);
        CFRelease(acc);
    }
}

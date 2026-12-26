#import "../ase.h"
#import <CoreVideo/CoreVideo.h>
#include <assert.h>

typedef struct {
    uint64_t src[4];
    uint32_t dst[4];
} Rects;
_Static_assert(sizeof(Rects) == 48, "transform ABI");
extern int IOSurfaceAcceleratorTransformSurface(CFTypeRef, IOSurfaceRef, IOSurfaceRef, CFDictionaryRef,
                                                const Rects *, void *, void *, uint32_t *);

static CFTypeRef acc;
static IOSurfaceRef surface(int w, int h) {
    CVPixelBufferRef p;
    NSDictionary *opts = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    int err = CVPixelBufferCreate(NULL, w, h, 'BGRA', (__bridge CFDictionaryRef)opts, &p);
    assert(!err);
    IOSurfaceRef s = CVPixelBufferGetIOSurface(p);
    CFRetain(s);
    CVPixelBufferRelease(p);
    return s;
}

static uint32_t *row(IOSurfaceRef s, int y) {
    return (uint32_t *)((uint8_t *)IOSurfaceGetBaseAddress(s) + y * IOSurfaceGetBytesPerRow(s));
}

static int transfer(IOSurfaceRef src, IOSurfaceRef dst, NSDictionary *opts) {
    return IOSurfaceAcceleratorTransferSurface(acc, src, dst, (__bridge CFDictionaryRef)opts, NULL, NULL,
                                               NULL);
}

static void geometry(void) {
    IOSurfaceRef s = surface(128, 128), d = surface(128, 128);
    IOSurfaceLock(s, 0, NULL);
    for (int y = 0; y < 128; y++)
        for (int x = 0; x < 128; x++)
            row(s, y)[x] = 0xff000000 | ((x / 64 + 2 * (y / 64) + 1) * 0x303030);
    IOSurfaceUnlock(s, 0, NULL);
    for (int t = 0; t < 8; t++) {
        int err = transfer(s, d, @{@"Transform" : @(t)});
        printf("Transform %d status=%08x ", t, err);
        if (!err) {
            IOSurfaceLock(d, kIOSurfaceLockReadOnly, NULL);
            for (int i = 0; i < 4; i++)
                printf("%u", (row(d, 32 + 64 * (i / 2))[32 + 64 * (i % 2)] & 255) / 48);
            IOSurfaceUnlock(d, kIOSurfaceLockReadOnly, NULL);
        }
        puts("");
    }
    Rects r = {{64ULL << 16, 0, 64ULL << 16, 64ULL << 16}, {16, 16, 96, 96}};
    IOSurfaceLock(d, 0, NULL);
    memset(IOSurfaceGetBaseAddress(d), 0, IOSurfaceGetAllocSize(d));
    IOSurfaceUnlock(d, 0, NULL);
    int err = IOSurfaceAcceleratorTransformSurface(acc, s, d, NULL, &r, NULL, NULL, NULL);
    int inside = 0, outside = 0;
    IOSurfaceLock(d, kIOSurfaceLockReadOnly, NULL);
    for (int y = 0; y < 128; y++)
        for (int x = 0; x < 128; x++) {
            bool in = x >= 16 && x < 112 && y >= 16 && y < 112;
            if (in)
                inside += row(d, y)[x] == 0xff606060;
            else
                outside += row(d, y)[x] != 0;
        }
    IOSurfaceUnlock(d, kIOSurfaceLockReadOnly, NULL);
    printf("crop status=%08x correct_inside=%d/9216 writes_outside=%d\n", err, inside, outside);
    for (int mode = 0; mode <= 2; mode++) {
        NSMutableDictionary *opt = [@{
            @"HistogramBinMode" : @(mode),
            @"HistogramWidth" : @48,
            @"HistogramHeight" : @32,
            @"HistogramOffsetX" : @72,
            @"HistogramOffsetY" : @80
        } mutableCopy];
        if (mode == 2) opt[@"HistogramPixelBins"] = @[ @16, @32, @64, @96, @128, @160, @192, @224 ];
        Histogram hist = {};
        err = transfer(s, d, opt);
        if (!err) err = IOSurfaceAcceleratorGetHistogram(acc, &hist);
        printf("bottom-right hist mode=%d status=%08x count=%u", mode, err, hist.count);
        if (!err) {
            assert(hist.count <= 128);
            for (int ch = 0; ch < 3; ch++) {
                printf(" %c:", "RGB"[ch]);
                for (uint32_t b = 0; b < hist.count; b++)
                    if (hist.channel[ch][b]) printf("%u=%u,", b, hist.channel[ch][b]);
            }
        }
        puts("");
    }
    CFRelease(s);
    CFRelease(d);
}

static void options(void) {
    IOSurfaceRef s = surface(128, 128), d = surface(256, 256), ref = surface(256, 256);
    IOSurfaceLock(s, 0, NULL);
    for (int y = 0; y < 128; y++)
        for (int x = 0; x < 128; x++)
            row(s, y)[x] = 0xff000000 | (((x * 91 ^ y * 17) & 255) * 0x010101);
    IOSurfaceUnlock(s, 0, NULL);
    int err = transfer(s, ref, @{});
    assert(!err);
    IOSurfaceLock(ref, kIOSurfaceLockReadOnly, NULL);
    IOSurfaceLock(s, kIOSurfaceLockReadOnly, NULL);
    uint32_t original[128][128];
    for (int y = 0; y < 128; y++)
        memcpy(original[y], row(s, y), 128 * 4);
    IOSurfaceUnlock(s, kIOSurfaceLockReadOnly, NULL);
    NSDictionary *tests = @{
        @"control" : @{},
        @"zero" : @{@"ZeroFill" : @1},
        @"alpha" : @{@"AlphaOverride" : @128},
        @"solid" : @{
            @"WriteOnlyModeAlpha" : @255,
            @"WriteOnlyModeRedLuma" : @192,
            @"WriteOnlyModeGreenCb" : @128,
            @"WriteOnlyModeBlueCr" : @64
        },
        @"border" : @{
            @"BorderFillX" : @0,
            @"BorderFillY" : @0,
            @"BorderFillWidth" : @32,
            @"BorderFillHeight" : @32,
            @"BorderFillRedY" : @255,
            @"BorderFillGreenCb" : @0,
            @"BorderFillBlueCr" : @0,
            @"BorderFillAlpha" : @255
        },
        @"dither" : @{@"DitherControl" : @1}
    };
    NSMutableDictionary *cases = [tests mutableCopy];
    for (NSString *key in @[
             @"NearestFilter", @"DirectionalScalingEnable", @"FixUpscaling", @"DisablePseudoLinearScaling",
             @"EdgeMirroring", @"PixelAveraging", @"EnhanceEnable", @"FilmGrainEnable",
             @"NoiseEstimationEnable", @"SymmetricScaling", @"ReadOnly", @"HDREnable", @"ForceMaxSpeed",
             @"ITUVariantCSCEnable"
         ])
        cases[key] = @{key : @YES};
    for (NSString *name in [cases.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        IOSurfaceLock(d, 0, NULL);
        memset(IOSurfaceGetBaseAddress(d), 0xcd, IOSurfaceGetAllocSize(d));
        IOSurfaceUnlock(d, 0, NULL);
        err = transfer(s, d, cases[name]);
        printf("%s status=%08x", name.UTF8String, err);
        if (!err) {
            int changed = 0, nearest = 0, untouched = 0;
            IOSurfaceLock(d, kIOSurfaceLockReadOnly, NULL);
            for (int y = 0; y < 256; y++)
                for (int x = 0; x < 256; x++) {
                    uint32_t pixel = row(d, y)[x];
                    changed += pixel != row(ref, y)[x];
                    nearest += pixel == original[y / 2][x / 2];
                    untouched += pixel == 0xcdcdcdcd;
                }
            printf(" changed=%d nearest=%d untouched=%d samples=%08x,%08x", changed, nearest, untouched,
                   row(d, 0)[0], row(d, 121)[131]);
            IOSurfaceUnlock(d, kIOSurfaceLockReadOnly, NULL);
        }
        puts("");
    }
    IOSurfaceUnlock(ref, kIOSurfaceLockReadOnly, NULL);
    CFRelease(s);
    CFRelease(d);
    CFRelease(ref);
}

static void dimensions(void) {
    const int sizes[][4] = {
        {16, 16, 32, 32},        {31, 32, 62, 64},        {32, 32, 64, 64},         {32, 32, 65, 65},
        {64, 64, 64, 64},        {64, 64, 32, 32},        {64, 64, 64, 128},        {64, 64, 128, 64},
        {64, 64, 128, 256},      {64, 64, 256, 128},      {64, 64, 256, 256},       {64, 64, 512, 512},
        {64, 64, 576, 576},      {512, 512, 64, 128},     {512, 512, 64, 64},       {640, 360, 1920, 1080},
        {1280, 720, 1920, 1080}, {1280, 720, 3840, 2160}, {2560, 1440, 3840, 2160}, {1920, 1080, 3840, 2160}};
    for (size_t i = 0; i < sizeof(sizes) / sizeof(*sizes); i++) {
        const int *p = sizes[i];
        IOSurfaceRef s = surface(p[0], p[1]), d = surface(p[2], p[3]);
        IOSurfaceLock(s, 0, NULL);
        memset(IOSurfaceGetBaseAddress(s), 0x77, IOSurfaceGetAllocSize(s));
        IOSurfaceUnlock(s, 0, NULL);
        printf("%dx%d->%dx%d", p[0], p[1], p[2], p[3]);
        for (int flag = 0; flag < 2; flag++) {
            IOSurfaceLock(d, 0, NULL);
            memset(IOSurfaceGetBaseAddress(d), 0, IOSurfaceGetAllocSize(d));
            IOSurfaceUnlock(d, 0, NULL);
            int err = transfer(s, d, flag ? @{@"DirectionalScalingEnable" : @YES} : @{});
            printf(" %s=%08x", flag ? "dir" : "plain", err);
            if (!err) {
                IOSurfaceLock(d, kIOSurfaceLockReadOnly, NULL);
                printf("/%08x", row(d, p[3] / 2)[p[2] / 2]);
                IOSurfaceUnlock(d, kIOSurfaceLockReadOnly, NULL);
            }
        }
        puts("");
        CFRelease(s);
        CFRelease(d);
    }
}

// Coefficient order follows the QuartzCore reconstruction linked in docs/capabilities.md.
extern int IOSurfaceAcceleratorSetCustomFilter(CFTypeRef, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t,
                                               uint32_t, const int32_t *);
static int setFilter(int dim, bool blur, bool shift) {
    enum { vTaps = 9, hTaps = 15, phases = 32, one = 4096 };
    int32_t coeffs[2 * (vTaps + hTaps) * phases];
    memset(coeffs, 0, sizeof(coeffs));
    int base = 0;
    for (int bank = 0; bank < 4; bank++) {
        int taps = bank < 2 ? vTaps : hTaps;
        for (int phase = 0; phase < phases; phase++) {
            int tap = taps / 2 - (shift && phase >= phases / 2);
            int idx = (base + tap) * phases + phase;
            coeffs[idx] = blur ? one / 2 : one;
            if (blur) coeffs[idx - phases] = coeffs[idx + phases] = one / 4;
        }
        base += taps;
    }
    uint32_t ratio = (dim << 15) / 128;
    return IOSurfaceAcceleratorSetCustomFilter(acc, ratio, vTaps, phases, ratio, hTaps, phases, coeffs);
}

static void filters(void) {
    IOSurfaceRef s = surface(128, 128);
    IOSurfaceLock(s, 0, NULL);
    for (int y = 0; y < 128; y++)
        for (int x = 0; x < 128; x++)
            row(s, y)[x] = x < 64 ? 0xff404040 : 0xffc0c0c0;
    IOSurfaceUnlock(s, 0, NULL);
    for (int dim = 64; dim <= 256; dim *= 2) {
        IOSurfaceRef d = surface(dim, dim);
        for (int blur = -1; blur <= 1; blur++) {
            int err = 0;
            if (blur >= 0) {
                err = setFilter(dim, blur, false);
            }
            printf("128->%d %s set=%08x", dim, blur < 0 ? "default" : (blur ? "blur" : "center"), err);
            if (!err) {
                err = transfer(s, d, blur < 0 ? @{} : @{@"CustomFilter" : @YES});
                printf(" transfer=%08x", err);
                if (!err) {
                    IOSurfaceLock(d, kIOSurfaceLockReadOnly, NULL);
                    for (int x = dim / 2 - 6; x < dim / 2 + 6; x++)
                        printf(" %u", row(d, dim / 2)[x] & 255);
                    IOSurfaceUnlock(d, kIOSurfaceLockReadOnly, NULL);
                }
            }
            puts("");
        }
        CFRelease(d);
    }
    CFRelease(s);
}

static uint32_t pattern(int x, int y, bool ramp) {
    if (ramp) return 0xff000000 | (x * 2) << 16 | (y * 2) << 8 | (x + y);
    return 0xff000000 | ((x * 71 + y * 93) % 256) << 16 | ((x * 13 + y * 7) % 256) << 8 |
           ((x * 11 + y * 31) % 256);
}

static void replication(void) {
    IOSurfaceRef s = surface(128, 128), d = surface(256, 256);
    int err = setFilter(256, false, true);
    for (int ramp = 1; ramp >= 0; ramp--) {
        IOSurfaceLock(s, 0, NULL);
        for (int y = 0; y < 128; y++)
            for (int x = 0; x < 128; x++)
                row(s, y)[x] = pattern(x, y, ramp);
        IOSurfaceUnlock(s, 0, NULL);
        if (!err) err = transfer(s, d, @{@"CustomFilter" : @YES, @"DisablePseudoLinearScaling" : @YES});
        if (err) {
            printf("replication status=%08x\n", err);
            break;
        }
        int matches = 0, maxError = 0;
        IOSurfaceLock(d, kIOSurfaceLockReadOnly, NULL);
        for (int y = 0; y < 256; y++)
            for (int x = 0; x < 256; x++) {
                uint32_t a = row(d, y)[x], b = pattern(x / 2, y / 2, ramp);
                matches += a == b;
                for (int shift = 0; shift < 24; shift += 8) {
                    int delta = abs((int)((a >> shift) & 255) - (int)((b >> shift) & 255));
                    maxError = MAX(maxError, delta);
                }
            }
        IOSurfaceUnlock(d, kIOSurfaceLockReadOnly, NULL);
        printf("replication %s match=%d/65536 worst=%d\n", ramp ? "ramp" : "high", matches, maxError);
    }
    CFRelease(s);
    CFRelease(d);
}

int main(void) {
    @autoreleasepool {
        int err = IOSurfaceAcceleratorCreate(NULL, NULL, &acc);
        if (err) {
            fprintf(stderr, "create=0x%x\n", err);
            return 1;
        }
        geometry();
        options();
        dimensions();
        filters();
        replication();
        CFRelease(acc);
    }
}

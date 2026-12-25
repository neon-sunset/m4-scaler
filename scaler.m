#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <VideoToolbox/VideoToolbox.h>

// Private userspace ABI observed on macOS 27.3 (26C62).
typedef struct {
    uint32_t count, values[3 * 128];
    uint32_t *channel[3];
} Histogram;
_Static_assert(offsetof(Histogram, channel) == 0x608, "histogram ABI");

extern int IOSurfaceAcceleratorCreate(CFAllocatorRef, CFDictionaryRef, CFTypeRef *);
extern int IOSurfaceAcceleratorTransferSurface(CFTypeRef, IOSurfaceRef, IOSurfaceRef,
                                             CFDictionaryRef, void *, void *, void *);
extern int IOSurfaceAcceleratorGetHistogram(CFTypeRef, Histogram *);
extern NSString *const kIOSurfaceAcceleratorDirectionalScalingEnable;
extern NSString *const kIOSurfaceAcceleratorEnhanceEnable;
extern NSString *const kIOSurfaceAcceleratorNoiseEstimationEnable;
extern NSString *const kIOSurfaceAcceleratorForceMaxSpeedKey;
extern NSString *const kIOSurfaceAcceleratorDisablePseudoLinearScaling;
extern NSString *const kIOSurfaceAcceleratorHistogramBinMode;
extern NSString *const kIOSurfaceAcceleratorHistogramOffsetX;
extern NSString *const kIOSurfaceAcceleratorHistogramWidth;
extern NSString *const kIOSurfaceAcceleratorHistogramHeight;

typedef struct {
    CFTypeRef accelerator;
    VTPixelTransferSessionRef vt;
    CVPixelBufferRef src[2], intermediate, dst;
    Histogram hist;
} Stream;

enum {
    Directional = 1, Enhance = 2, FullHistogram = 4, Region = 8, VideoToolbox = 16,
    Noise = 32, MaxSpeed = 64, Coded = 128, TwoPass = 256
};

typedef struct {
    const char *name;
    int sw, sh, dw, dh;
    OSType input, output;
    int flags;
} Test;

static const Test tests[] = {
    {"plain",       1920, 1080, 3840, 2160, 'BGRA', 'BGRA', 0},
    {"dir",         1920, 1080, 3840, 2160, 'BGRA', 'BGRA', Directional},
    {"dir-fast",    1920, 1080, 3840, 2160, 'BGRA', 'BGRA', Directional | MaxSpeed},
    {"dir-coded",   1920, 1080, 3840, 2160, 'BGRA', 'BGRA', Directional | Coded},
    {"dir-down",    1920, 1080,  960,  540, 'BGRA', 'BGRA', Directional},
    {"dir-4x",       960,  540, 3840, 2160, 'BGRA', 'BGRA', Directional},
    {"chain",        960,  540, 3840, 2160, 'BGRA', 'BGRA', Directional | TwoPass},
    {"plain-y",     1920, 1080, 3840, 2160, '420v', '420v', 0},
    {"dir-y",       1920, 1080, 3840, 2160, '420v', '420v', Directional},
    {"both",        1920, 1080, 3840, 2160, '420v', '420v', Directional | Enhance},
    {"vt",          1920, 1080, 3840, 2160, '420v', '420v', VideoToolbox},
    {"copy",        3840, 2160, 3840, 2160, '420v', '420v', 0},
    {"enhance",     3840, 2160, 3840, 2160, '420v', '420v', Enhance},
    {"enhance-ne",  3840, 2160, 3840, 2160, '420v', '420v', Enhance | Noise | MaxSpeed},
    {"dir-1x",      3840, 2160, 3840, 2160, '420v', '420v', Directional},
    {"both-1x",     3840, 2160, 3840, 2160, '420v', '420v', Directional | Enhance},
    {"enhance-rgb", 3840, 2160, 3840, 2160, 'BGRA', 'BGRA', Enhance},
    {"hist",        1920, 1080, 1920, 1080, 'BGRA', 'BGRA', FullHistogram},
    {"roi",         1920, 1080,  960,  540, 'BGRA', 'BGRA', Region},
    {"down",        3840, 2160, 1920, 1080, 'BGRA', '420v', 0},
    {"crop",         200,  180,  400,  360, 'BGRA', 'BGRA', Directional},
};

static void check(int status, const char *op) {
    if (status) {
        fprintf(stderr, "%s failed (0x%08x)\n", op, status);
        exit(1);
    }
}

static CVPixelBufferRef buffer(int w, int h, OSType format) {
    CVPixelBufferRef pb;
    NSDictionary *attrs = @{ (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{} };
    check(CVPixelBufferCreate(NULL, w, h, format, (__bridge CFDictionaryRef)attrs, &pb), "create buffer");
    return pb;
}

static uint8_t *row(CVPixelBufferRef pb, int y) {
    if (CVPixelBufferIsPlanar(pb))
        return (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pb, 0) + y * CVPixelBufferGetBytesPerRowOfPlane(pb, 0);
    return (uint8_t *)CVPixelBufferGetBaseAddress(pb) + y * CVPixelBufferGetBytesPerRow(pb);
}

static void fill(CVPixelBufferRef pb, int phase, bool colorROI) {
    int w = (int)CVPixelBufferGetWidth(pb), h = (int)CVPixelBufferGetHeight(pb);
    bool nv12 = CVPixelBufferIsPlanar(pb);
    uint32_t seed = 42;
    check(CVPixelBufferLockBaseAddress(pb, 0), "lock input");
    for (int y = 0; y < h; y++) {
        uint8_t *p = row(pb, y);
        int edge = w / 2 + (y < h / 4 ? 0 : (y - h / 4) / 3);
        for (int x = 0; x < w; x++) {
            int v = x < edge ? 64 : 192;
            if (y >= 3 * h / 4) v = 32 + ((x * 13 + y * 7 + (x ^ y) * 3) % 192);
            if (phase) v = 256 - v;
            if (y >= h / 2 && y < 3 * h / 4) {
                seed = 1664525u * seed + 1013904223u;
                v = 16 + (((seed >> 16) * 220) >> 16);
                if (phase) v = 251 - v;
            }
            if (nv12) p[x] = v;
            else if (colorROI) ((uint32_t *)p)[x] = 0xff008000u | ((256 - v) << 16) | v;
            else ((uint32_t *)p)[x] = 0xff000000u | (v * 0x010101u);
        }
    }
    if (nv12)
        memset(CVPixelBufferGetBaseAddressOfPlane(pb, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * (h / 2));
    check(CVPixelBufferUnlockBaseAddress(pb, 0), "unlock input");
}

static void transfer(Stream *s, int phase, NSDictionary *options, bool histogram) {
    if (s->vt) {
        check(VTPixelTransferSessionTransferImage(s->vt, s->src[phase], s->dst), "VT transfer");
    } else {
        IOSurfaceRef src = CVPixelBufferGetIOSurface(s->src[phase]);
        CFDictionaryRef opts = (__bridge CFDictionaryRef)options;
        if (s->intermediate) {
            IOSurfaceRef mid = CVPixelBufferGetIOSurface(s->intermediate);
            check(IOSurfaceAcceleratorTransferSurface(s->accelerator, src, mid, opts, NULL, NULL, NULL), "first pass");
            src = mid;
        }
        check(IOSurfaceAcceleratorTransferSurface(s->accelerator, src, CVPixelBufferGetIOSurface(s->dst),
                                                 opts, NULL, NULL, NULL), "transfer");
        if (histogram) check(IOSurfaceAcceleratorGetHistogram(s->accelerator, &s->hist), "histogram");
    }
}

static void verify(Stream *s, int phase, int flags) {
    CVPixelBufferRef dst = s->dst;
    int w = (int)CVPixelBufferGetWidth(dst), h = (int)CVPixelBufferGetHeight(dst);
    int stride = CVPixelBufferIsPlanar(dst) ? 1 : 4;
    check(CVPixelBufferLockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "lock output");
    uint8_t *p = row(dst, h / 8);
    int left = p[w / 4 * stride], right = p[3 * w / 4 * stride];
    bool conversion = CVPixelBufferIsPlanar(dst) && !CVPixelBufferIsPlanar(s->src[phase]);
    int low = conversion ? 71 : 64, high = conversion ? 181 : 192;
    if (abs(left - (phase ? high : low)) > 1 || abs(right - (phase ? low : high)) > 1) {
        fprintf(stderr, "unexpected phase %d pixels %d %d\n", phase, left, right);
        exit(1);
    }
    check(CVPixelBufferUnlockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "unlock output");
    if (flags & (FullHistogram | Region)) {
        Histogram *hist = &s->hist;
        bool roi = flags & Region;
        int bins[] = {phase ? 96 : 32, 64, phase ? 32 : 96};
        for (int c = 0; c < 3; c++) {
            uint64_t sum = 0;
            for (int i = 0; i < 128; i++) sum += hist->channel[c][i];
            if (hist->count != 128 || sum != (roi ? 320 * 120 : 1920 * 1080) ||
                (roi && hist->channel[c][bins[c]] != sum)) {
                fprintf(stderr, "channel %d bins=%u sum=%llu\n", c, hist->count, sum);
                exit(1);
            }
        }
    }
}

static void analyze(Stream *s, int phase) {
    CVPixelBufferRef dst = s->dst, src = s->src[phase];
    int w = (int)CVPixelBufferGetWidth(dst), h = (int)CVPixelBufferGetHeight(dst);
    int stride = CVPixelBufferIsPlanar(dst) ? 1 : 4;
    check(CVPixelBufferLockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "lock output");
    printf("edge");
    for (int x = w / 2 - 8; x < w / 2 + 8; x++) printf(" %u", row(dst, h / 8)[x * stride]);
    for (int band = 0; band < 2; band++) {
        int lo = 255, hi = 0;
        for (int y = band * h / 4 + 16; y < (band + 1) * h / 4 - 16; y++) {
            uint8_t *p = row(dst, y);
            for (int x = 0; x < w; x++) {
                int v = p[x * stride];
                if (v < lo) lo = v;
                if (v > hi) hi = v;
            }
        }
        printf(" %s=%d..%d", band ? "sloped" : "vertical", lo, hi);
    }
    putchar('\n');
    if (CVPixelBufferGetWidth(src) == (size_t)w && stride == 1) {
        check(CVPixelBufferLockBaseAddress(src, kCVPixelBufferLock_ReadOnly), "lock reference");
        int changed[4] = {}, maxDelta = 0;
        for (int y = 0; y < h; y++) {
            uint8_t *a = row(src, y), *b = row(dst, y);
            for (int x = 0; x < w; x++) {
                int delta = abs(a[x] - b[x]);
                changed[4 * y / h] += delta != 0;
                if (delta > maxDelta) maxDelta = delta;
            }
        }
        int total = changed[0] + changed[1] + changed[2] + changed[3];
        printf("changed_Y=%d/%d (%.3f%%) max_abs_delta=%d bands=%d,%d,%d,%d\n",
               total, w*h, 100.0*total/(w*h), maxDelta, changed[0], changed[1], changed[2], changed[3]);
        check(CVPixelBufferUnlockBaseAddress(src, kCVPixelBufferLock_ReadOnly), "unlock reference");
    }
    check(CVPixelBufferUnlockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "unlock output");
    if (s->hist.count) printf("histogram=3x128 sum_per_channel=%d verified_every_frame\n",
                              w == 960 ? 320 * 120 : w * h);
}

static void edges(CFTypeRef acc, OSType format, bool ratios) {
    // Each 32x32 tile has a vertical step between two known gray levels.
    bool yuv = format == '420v';
    int level[64];
    for (int i = 0; i < 64; i++) level[i] = yuv ? 16 + 219 * i / 63 : 255 * i / 63;
    Stream s = {.accelerator = acc};
    CVPixelBufferRef src = s.src[0] = buffer(2048, 2048, format);
    check(CVPixelBufferLockBaseAddress(src, 0), "lock input");
    for (int y = 0; y < 2048; y++) {
        uint8_t *p = row(src, y);
        for (int x = 0; x < 2048; x++) {
            int v = level[x % 32 < 16 ? y / 32 : x / 32];
            if (yuv) p[x] = v;
            else ((uint32_t *)p)[x] = 0xff000000u | (v * 0x010101u);
        }
    }
    if (yuv) memset(CVPixelBufferGetBaseAddressOfPlane(src, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(src, 1)*1024);
    check(CVPixelBufferUnlockBaseAddress(src, 0), "unlock input");
    const double scales[] = {1, 2, 1.125, 1.25, 1.5, 1.75, 1.875, 2.125, 2.5, 3, 4};
    size_t end = ratios ? sizeof(scales)/sizeof(*scales) : 2;
    for (size_t i = ratios ? 2 : 0; i < end; i++) {
        double scale = scales[i];
        s.dst = buffer(2048 * scale, 2048 * scale, format);
        for (int passes = 0; passes <= (scale == 4 ? 2 : 1); passes++) {
            if (passes == 2) s.intermediate = buffer(4096, 4096, format);
            transfer(&s, 0, passes ? @{kIOSurfaceAcceleratorDirectionalScalingEnable: @YES} : @{}, false);
            check(CVPixelBufferLockBaseAddress(s.dst, kCVPixelBufferLock_ReadOnly), "lock output");
            int outside = 0, worst = 0;
            for (int a = 0; a < 64; a++) {
                uint8_t *p = row(s.dst, (32 * a + 16) * scale);
                for (int b = 0; b < 64; b++) {
                    if (a == b) continue;
                    int lo = MIN(level[a], level[b]), hi = MAX(level[a], level[b]);
                    int peak = 0, center = (32 * b + 16) * scale;
                    for (int x = center - 8; x < center + 8; x++) {
                        int v = p[x * (yuv ? 1 : 4)];
                        peak = MAX(peak, MAX(lo - v, v - hi));
                    }
                    outside += peak > 0;
                    worst = MAX(worst, peak);
                }
            }
            printf("%s %gx dir=%d outside=%d/4032 worst=%d\n", yuv ? "420v" : "BGRA", scale, passes, outside, worst);
            check(CVPixelBufferUnlockBaseAddress(s.dst, kCVPixelBufferLock_ReadOnly), "unlock output");
        }
        CVPixelBufferRelease(s.dst);
    }
    CVPixelBufferRelease(s.intermediate);
    CVPixelBufferRelease(src);
}

static void enhancement(CFTypeRef acc) {
    Stream s = {.accelerator = acc};
    s.src[0] = buffer(3840, 2160, '420v');
    fill(s.src[0], 0, false);
    CVPixelBufferRef first = buffer(3840, 2160, '420v'), second = buffer(3840, 2160, '420v');
    for (int dir = 0; dir <= 1; dir++) {
        NSMutableDictionary *opts = [NSMutableDictionary dictionary];
        if (dir) opts[kIOSurfaceAcceleratorDirectionalScalingEnable] = @YES;
        s.dst = first;
        transfer(&s, 0, opts, false);
        opts[kIOSurfaceAcceleratorEnhanceEnable] = @YES;
        s.dst = second;
        transfer(&s, 0, opts, false);
        check(CVPixelBufferLockBaseAddress(first, kCVPixelBufferLock_ReadOnly), "lock A");
        check(CVPixelBufferLockBaseAddress(second, kCVPixelBufferLock_ReadOnly), "lock B");
        int changed = 0, peak = 0, levels[256] = {};
        for (int y = 0; y < 2160; y++) {
            uint8_t *a = row(first, y), *b = row(second, y);
            for (int x = 0; x < 3840; x++) {
                if (a[x] == b[x]) continue;
                changed++;
                peak = MAX(peak, abs(a[x] - b[x]));
                if (!dir && levels[a[x]] && levels[a[x]] != b[x] - a[x]) {
                    fprintf(stderr, "nonuniform enhancement at Y=%u\n", a[x]);
                    exit(1);
                }
                levels[a[x]] = b[x] - a[x];
            }
        }
        printf("420v 1x dir=%d toggling_enhance_changed=%d/8294400 max_abs_delta=%d", dir, changed, peak);
        if (!dir) {
            for (int v = 0; v < 256; v++)
                if (levels[v]) printf(" %d->%d", v, v + levels[v]);
        }
        putchar('\n');
        check(CVPixelBufferUnlockBaseAddress(first, kCVPixelBufferLock_ReadOnly), "unlock A");
        check(CVPixelBufferUnlockBaseAddress(second, kCVPixelBufferLock_ReadOnly), "unlock B");
    }
    CVPixelBufferRelease(first);
    CVPixelBufferRelease(second);
    CVPixelBufferRelease(s.src[0]);
}

static int compare(const void *a, const void *b) {
    uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
    return (x > y) - (x < y);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        const char *mode = argc > 1 ? argv[1] : "dir";
        bool ratios = !strcmp(mode, "ratios");
        if ((!strcmp(mode, "check") || ratios) && argc == 2) {
            CFTypeRef acc;
            check(IOSurfaceAcceleratorCreate(NULL, NULL, &acc), "accelerator create");
            edges(acc, 'BGRA', ratios);
            edges(acc, '420v', ratios);
            if (!ratios) enhancement(acc);
            CFRelease(acc);
            return 0;
        }
        int frames = argc > 2 ? [@(argv[2]) intValue] : 300;
        int streams = argc > 3 ? [@(argv[3]) intValue] : 1;
        const Test *test = NULL;
        for (size_t i = 0; i < sizeof(tests)/sizeof(*tests); i++)
            if (!strcmp(mode, tests[i].name)) test = &tests[i];
        if (!test || frames < 1 || frames > 1000000 || argc > 4 || (streams != 1 && streams != 2)) {
            fprintf(stderr, "usage: %s [mode] [frames per stream] [1|2]\nmodes: check ratios", argv[0]);
            for (size_t i = 0; i < sizeof(tests)/sizeof(*tests); i++) fprintf(stderr, " %s", tests[i].name);
            fprintf(stderr, "\n");
            return 2;
        }
        int flags = test->flags;
        bool hist = flags & (FullHistogram | Region);
        NSMutableDictionary *options = [NSMutableDictionary dictionary];
        if (flags & Directional) options[kIOSurfaceAcceleratorDirectionalScalingEnable] = @YES;
        if (flags & Enhance) options[kIOSurfaceAcceleratorEnhanceEnable] = @YES;
        if (flags & MaxSpeed) options[kIOSurfaceAcceleratorForceMaxSpeedKey] = @YES;
        if (flags & Noise) options[kIOSurfaceAcceleratorNoiseEstimationEnable] = @YES;
        if (flags & Coded) options[kIOSurfaceAcceleratorDisablePseudoLinearScaling] = @YES;
        if (hist) {
            bool roi = flags & Region;
            options[kIOSurfaceAcceleratorHistogramBinMode] = @1;
            options[kIOSurfaceAcceleratorHistogramOffsetX] = @(roi ? 600 : 0);
            options[kIOSurfaceAcceleratorHistogramWidth] = @(roi ? 320 : test->dw);
            options[kIOSurfaceAcceleratorHistogramHeight] = @(roi ? 120 : test->dh);
        }
        Stream pool[2] = {};
        Stream *jobs = pool;
        for (int i = 0; i < streams; i++) {
            Stream *s = &pool[i];
            if (flags & VideoToolbox) check(VTPixelTransferSessionCreate(NULL, &s->vt), "VT create");
            else check(IOSurfaceAcceleratorCreate(NULL, NULL, &s->accelerator), "accelerator create");
            for (int p = 0; p < 2; p++) {
                s->src[p] = buffer(test->sw, test->sh, test->input);
                fill(s->src[p], p, flags & Region);
            }
            if (flags & TwoPass) s->intermediate = buffer(2 * test->sw, 2 * test->sh, test->input);
            s->dst = buffer(test->dw, test->dh, test->output);
        }
        int total = frames * streams;
        uint64_t *ns = calloc(total, sizeof(*ns));
        for (int pass = 0; pass < 2; pass++) {
            uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            dispatch_apply(streams, DISPATCH_APPLY_AUTO, ^(size_t i) {
                Stream *s = &jobs[i];
                for (int j = 0; j < (pass ? frames : 16); j++) {
                    uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                    transfer(s, j & 1, options, hist);
                    if (pass) ns[i * frames + j] = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t;
                    verify(s, j & 1, flags);
                }
            });
            if (pass) {
                double seconds = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) * 1e-9;
                qsort(ns, total, sizeof(*ns), compare);
                printf("%s %dx%d %s -> %dx%d %s streams=%d frames=%d fps=%.2f p50_ms=%.3f p95_ms=%.3f p99_ms=%.3f\n",
                       mode, test->sw, test->sh, test->input == '420v' ? "420v" : "BGRA",
                       test->dw, test->dh, test->output == '420v' ? "420v" : "BGRA",
                       streams, total, total / seconds, ns[(total-1)/2]*1e-6, ns[(total*95-1)/100]*1e-6,
                       ns[(total*99-1)/100]*1e-6);
            }
        }
        analyze(&pool[0], (frames - 1) & 1);
        free(ns);
        for (int i = 0; i < streams; i++) {
            Stream *s = &pool[i];
            if (s->vt) {
                VTPixelTransferSessionInvalidate(s->vt);
                CFRelease(s->vt);
            } else {
                CFRelease(s->accelerator);
            }
            CVPixelBufferRelease(s->src[0]);
            CVPixelBufferRelease(s->src[1]);
            CVPixelBufferRelease(s->intermediate);
            CVPixelBufferRelease(s->dst);
        }
    }
}

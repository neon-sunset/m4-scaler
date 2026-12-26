#import "../ase.h"
#import <CoreVideo/CoreVideo.h>

extern NSString *const kDisplayColorRemapModeKey;
extern NSString *const kIOSurfaceAcceleratorComm;
extern NSString *const kIOSurfaceAcceleratorHDREnable;

static void check(int status, const char *op) {
    if (status) {
        fprintf(stderr, "%s failed (0x%08x)\n", op, status);
        exit(1);
    }
}

static CVPixelBufferRef buffer(int w, int h, OSType format) {
    CVPixelBufferRef pb;
    NSDictionary *attrs = @{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{} };
    check(CVPixelBufferCreate(NULL, w, h, format, (__bridge CFDictionaryRef)attrs, &pb), "buffer");
    return pb;
}

static void tag(CVPixelBufferRef pb, CFStringRef matrix, CFStringRef primaries, CFStringRef tf) {
    if (matrix) CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, matrix, kCVAttachmentMode_ShouldPropagate);
    if (primaries) CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, primaries, kCVAttachmentMode_ShouldPropagate);
    if (tf) CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, tf, kCVAttachmentMode_ShouldPropagate);
}

static uint8_t *row(CVPixelBufferRef pb, int plane, int y) {
    if (CVPixelBufferIsPlanar(pb))
        return (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pb, plane) + y * CVPixelBufferGetBytesPerRowOfPlane(pb, plane);
    return (uint8_t *)CVPixelBufferGetBaseAddress(pb) + y * CVPixelBufferGetBytesPerRow(pb);
}

static void transfer(CFTypeRef acc, CVPixelBufferRef src, CVPixelBufferRef dst, NSDictionary *options) {
    check(IOSurfaceAcceleratorTransferSurface(acc, CVPixelBufferGetIOSurface(src), CVPixelBufferGetIOSurface(dst),
              (__bridge CFDictionaryRef)options, NULL, NULL, NULL), "transfer");
}

// 8 levels per channel, 32x32 pixels per patch, 32 columns.
static void color(int i, int *rgb) {
    for (int c = 0; c < 3; c++) rgb[c] = (((i >> (6 - c * 3)) & 7) * 255 + 3) / 7;
}

static int compare(CVPixelBufferRef pb, double kr, double kb, int remap) {
    int worst = 0, changed = 0;
    check(CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly), "lock");
    for (int i = 0; i < 512; i++) {
        int x = (i % 32) * 32 + 16, y = (i / 32) * 32 + 16;
        int rgb[3], expected[3], sample[3];
        color(i, rgb);
        uint8_t *p = row(pb, 0, y);
        if (CVPixelBufferIsPlanar(pb)) {
            uint8_t *uv = row(pb, 1, y / 2);
            sample[0] = p[x];
            sample[1] = uv[x];
            sample[2] = uv[x+1];
            double luma = kr * rgb[0] + (1 - kr - kb) * rgb[1] + kb * rgb[2];
            expected[0] = lrint(16 + 219 * luma / 255);
            expected[1] = lrint(128 + 112 * (rgb[2] - luma) / (255 * (1 - kb)));
            expected[2] = lrint(128 + 112 * (rgb[0] - luma) / (255 * (1 - kr)));
        } else {
            int gray = lrint(0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2]);
            for (int c = 0; c < 3; c++) {
                sample[c] = p[x * 4 + 2 - c];
                switch (remap) {
                    case 1: expected[c] = 255 - rgb[c]; break;
                    case 2: expected[c] = gray; break;
                    case 3: expected[c] = lrint((rgb[0] + rgb[1] + rgb[2]) / 3.0); break;
                    case 4: expected[c] = 255 - gray; break;
                    default: expected[c] = rgb[c];
                }
            }
        }
        if (i == 7 || i == 56 || i == 448)
            printf(" %c=%d,%d,%d", i == 7 ? 'B' : i == 56 ? 'G' : 'R', sample[0], sample[1], sample[2]);
        int error = 0;
        for (int c = 0; c < 3; c++) error = MAX(error, abs(sample[c] - expected[c]));
        changed += error != 0;
        worst = MAX(worst, error);
    }
    check(CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly), "unlock");
    printf(" differing=%d/512 max_delta=%d\n", changed, worst);
    return worst;
}

static void sdr(CFTypeRef acc) {
    CVPixelBufferRef src = buffer(1024, 512, 'BGRA'), back = buffer(1024, 512, 'BGRA');
    check(CVPixelBufferLockBaseAddress(src, 0), "lock");
    for (int y = 0; y < 512; y++) {
        uint32_t *p = (uint32_t *)row(src, 0, y);
        for (int x = 0; x < 1024; x++) {
            int rgb[3];
            color(y / 32 * 32 + x / 32, rgb);
            p[x] = 0xff000000u | (rgb[0] << 16) | (rgb[1] << 8) | rgb[2];
        }
    }
    check(CVPixelBufferUnlockBaseAddress(src, 0), "unlock");
    const struct { const char *name; CFStringRef tag; double kr, kb; } matrices[] = {
        {"untagged", NULL, 0.299, 0.114},
        {"601", kCVImageBufferYCbCrMatrix_ITU_R_601_4, 0.299, 0.114},
        {"709", kCVImageBufferYCbCrMatrix_ITU_R_709_2, 0.2126, 0.0722},
        {"2020", kCVImageBufferYCbCrMatrix_ITU_R_2020, 0.2627, 0.0593}
    };
    for (int i = 0; i < 4; i++) {
        CVPixelBufferRef yuv = buffer(1024, 512, '420v');
        tag(yuv, matrices[i].tag, NULL, NULL);
        transfer(acc, src, yuv, nil);
        printf("BGRA->420v %s", matrices[i].name);
        check(compare(yuv, matrices[i].kr, matrices[i].kb, 0) > 1, "YCbCr matrix");
        transfer(acc, yuv, back, nil);
        printf("round trip %s", matrices[i].name);
        check(compare(back, 0, 0, 0) > 2, "RGB round trip");
        CVPixelBufferRelease(yuv);
    }
    for (int mode = 0; mode <= 4; mode++) {
        transfer(acc, src, back, @{ kDisplayColorRemapModeKey: @(mode) });
        printf("BGRA remap=%d", mode);
        check(compare(back, 0, 0, mode) > 1, "remap");
    }
    tag(src, NULL, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunction_ITU_R_709_2);
    CFStringRef primaries[] = {NULL, kCVImageBufferColorPrimaries_ITU_R_709_2,
                              kCVImageBufferColorPrimaries_P3_D65, kCVImageBufferColorPrimaries_ITU_R_2020};
    for (int i = 0; i < 4; i++) {
        if (primaries[i]) tag(back, NULL, primaries[i], kCVImageBufferTransferFunction_ITU_R_709_2);
        transfer(acc, src, back, nil);
        printf("709->%s vs source", (const char *[]){"untagged","709","P3","2020"}[i]);
        int delta = compare(back, 0, 0, 0);
        check(i == 1 ? delta > 1 : delta == 0, "color tags");
    }
    CVPixelBufferRelease(src);
    CVPixelBufferRelease(back);
}

static void fp16(CFTypeRef acc) {
    const float level[] = {-0.25, 0, 0.18, 0.5, 1, 2, 4, 8};
    CVPixelBufferRef src = buffer(1024, 128, kCVPixelFormatType_64RGBAHalf);
    check(CVPixelBufferLockBaseAddress(src, 0), "lock");
    for (int y = 0; y < 128; y++) {
        __fp16 *p = (__fp16 *)row(src, 0, y);
        for (int x = 0; x < 1024; x++, p += 4) {
            p[0] = p[1] = p[2] = level[x / 128];
            p[3] = 1;
        }
    }
    check(CVPixelBufferUnlockBaseAddress(src, 0), "unlock");
    puts("RGBA16F 2x input: -0.25 0 0.18 0.5 1 2 4 8");
    for (int tagged = 0; tagged < 2; tagged++) {
        if (tagged) tag(src, NULL, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunction_Linear);
        for (int bgra = 0; bgra < 2; bgra++) {
            CVPixelBufferRef dst = buffer(2048, 256, bgra ? 'BGRA' : kCVPixelFormatType_64RGBAHalf);
            if (tagged) tag(dst, NULL, kCVImageBufferColorPrimaries_ITU_R_709_2,
                            bgra ? kCVImageBufferTransferFunction_sRGB : kCVImageBufferTransferFunction_Linear);
            for (int dir = 0; dir < 2; dir++) {
                transfer(acc, src, dst, dir ? @{ kIOSurfaceAcceleratorDirectionalScalingEnable: @YES } : nil);
                printf("to %s tagged=%d dir=%d", bgra ? "BGRA" : "RGBA16F", tagged, dir);
                check(CVPixelBufferLockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "lock");
                uint8_t *base = row(dst, 0, 128);
                for (int x = 128; x < 2048; x += 256) {
                    if (bgra) printf(" %u", base[4 * x + 2]);
                    else printf(" %.5g", (float)((__fp16 *)base)[4 * x]);
                }
                puts("");
                check(CVPixelBufferUnlockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "unlock");
            }
            CVPixelBufferRelease(dst);
        }
    }
    CVPixelBufferRelease(src);
}

typedef struct {
    uint32_t width, height, unknown, targetNits, reserved0;
    CFStringRef uiPrimaries;
    uint32_t reserved1, engine;
} HDRConfig;

@interface HDRProcessor : NSObject
- (instancetype)initWithConfig:(HDRConfig *)cfg;
- (long)generateMSRColorConfigWithOperation:(uint32_t)op inputSurface:(IOSurfaceRef)src
                             outputSurface:(IOSurfaceRef)dst metadata:(NSDictionary *)metadata
                                 histogram:(void *)hist config:(NSData **)data;
@end

extern NSString *const kHDRProcessingEDRFactorKey;
extern NSString *const kHDRProcessingMaximumExtendedDynamicRangeColorComponentValueKey;
extern NSString *const kHDRProcessingCurrentMaxPanelNitsKey;
extern NSString *const kHDRProcessingSDRMaxBrightnessInNits;
extern NSString *const kHDRProcessingAmbientLightInNitsKey;

typedef struct {
    uint32_t inputType;
    const void *input;
    uint32_t inputSize, outputType;
    void *output;
    uint64_t outputSize;
} Comm;
_Static_assert(sizeof(Comm) == 40, "Comm ABI");

static int pqCode(double nits) {
    double x = pow(nits / 10000, 2610.0 / 16384.0);
    double pq = pow((0.8359375 + 18.8515625 * x) / (1 + 18.6875 * x), 78.84375);
    return lrint(64 + 876 * pq);
}

static void hdr(CFTypeRef acc, bool combined) {
    const double nits[] = {0, 0.1, 1, 10, 30, 50, 100, 203, 300, 400, 600, 1000, 1500, 2000, 4000, 10000};
    CVPixelBufferRef src = buffer(1024, 128, 'x420');
    const int scale = combined ? 2 : 1;
    CVPixelBufferRef dst = buffer(1024 * scale, 128 * scale, '420v');
    tag(dst, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVImageBufferColorPrimaries_ITU_R_709_2,
        kCVImageBufferTransferFunction_ITU_R_709_2);
    check(CVPixelBufferLockBaseAddress(src, 0), "lock");
    printf("PQ input nits");
    for (int i = 0; i < 16; i++) {
        printf(" %g", nits[i]);
        uint16_t code = pqCode(nits[i]) << 6;
        for (int y = 0; y < 128; y++) {
            uint16_t *p = (uint16_t *)row(src, 0, y);
            for (int x = 64 * i; x < 64 * (i + 1); x++) p[x] = code;
        }
    }
    puts("");
    for (int y = 0; y < 64; y++) {
        uint16_t *uv = (uint16_t *)row(src, 1, y);
        for (int x = 0; x < 1024; x++) uv[x] = 512 << 6;
    }
    check(CVPixelBufferUnlockBaseAddress(src, 0), "unlock");
    enum { Plain, Enable, Op1, Op3, Brighter, RetagHLG, Combined };
    uint8_t samples[7][16];
    for (int i = combined ? Combined : Plain; i <= (combined ? Combined : RetagHLG); i++) @autoreleasepool {
        tag(src, kCVImageBufferYCbCrMatrix_ITU_R_2020, kCVImageBufferColorPrimaries_ITU_R_2020,
            i == RetagHLG ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ);
        NSMutableDictionary *opts = [NSMutableDictionary dictionary];
        if (i != Plain) opts[kIOSurfaceAcceleratorHDREnable] = @YES;
        if (combined) opts[kIOSurfaceAcceleratorDirectionalScalingEnable] = @YES;
        // Comm contains a borrowed pointer to the framework's configuration bytes.
        __attribute__((objc_precise_lifetime)) NSData *data = nil;
        printf("x420->420v %dx %s", scale, i == RetagHLG ? "HLG-retag" : "PQ");
        if (i >= Op1) {
            HDRConfig cfg = { .width = 1024, .height = 128, .targetNits = 100,
                              .uiPrimaries = kCVImageBufferColorPrimaries_ITU_R_709_2, .engine = 1 };
            HDRProcessor *processor = [[HDRProcessor alloc] initWithConfig:&cfg];
            int panel = i == Brighter ? 400 : 100;
            NSDictionary *meta = @{
                kHDRProcessingEDRFactorKey: @(panel / 100.0),
                kHDRProcessingMaximumExtendedDynamicRangeColorComponentValueKey: @(panel / 100.0),
                kHDRProcessingCurrentMaxPanelNitsKey: @(panel),
                kHDRProcessingSDRMaxBrightnessInNits: @100,
                kHDRProcessingAmbientLightInNitsKey: @5
            };
            int op = i == Op1 ? 1 : 3;
            long status = [processor generateMSRColorConfigWithOperation:op
                    inputSurface:CVPixelBufferGetIOSurface(src) outputSurface:CVPixelBufferGetIOSurface(dst)
                    metadata:meta histogram:NULL config:&data];
            printf(" op=%d panel=%d generator=%ld bytes=%lu", op, panel, status, data.length);
            check(status != -17000 || !data.length, "HDR config");
            Comm c = { .inputType = 3, .input = data.bytes, .inputSize = (uint32_t)data.length };
            opts[kIOSurfaceAcceleratorComm] = @[[NSData dataWithBytes:&c length:sizeof(c)]];
        } else printf(" %s", i == Plain ? "plain" : "HDREnable-only");
        transfer(acc, src, dst, opts);
        check(CVPixelBufferLockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "lock");
        for (int j = 0; j < 16; j++) {
            samples[i][j] = row(dst, 0, scale * 64)[scale * (64 * j + 32)];
            printf(" %u", samples[i][j]);
            if (j) check(samples[i][j] < samples[i][j-1], "non-monotone ramp");
        }
        puts("");
        check(CVPixelBufferUnlockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "unlock");
    }
    if (!combined) {
        check(memcmp(samples[Plain], samples[Enable], 16), "HDREnable alone changed PQ samples");
        check(samples[Op1][6] <= samples[Op3][6] || samples[Op3][6] <= samples[Brighter][6] ||
              samples[Brighter][6] <= samples[Plain][6], "PQ curve separation");
    }
    CVPixelBufferRelease(src);
    CVPixelBufferRelease(dst);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        const char *scope = argc == 1 ? "all" : argv[1];
        bool all = !strcmp(scope, "all");
        if (argc > 2 || (!all && strcmp(scope, "sdr") && strcmp(scope, "fp16") &&
                          strcmp(scope, "hdr") && strcmp(scope, "combined"))) {
            fprintf(stderr, "usage: %s [all|sdr|fp16|hdr|combined]\n", argv[0]);
            return 2;
        }
        CFTypeRef acc;
        check(IOSurfaceAcceleratorCreate(NULL, NULL, &acc), "create");
        if (all || !strcmp(scope, "sdr")) sdr(acc);
        if (all || !strcmp(scope, "fp16")) fp16(acc);
        if (all || !strcmp(scope, "hdr")) hdr(acc, false);
        if (all || !strcmp(scope, "combined")) hdr(acc, true);
        CFRelease(acc);
    }
}

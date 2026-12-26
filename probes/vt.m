#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>

static void check(int status, const char *op) {
    if (status) {
        fprintf(stderr, "%s failed: %d\n", op, status);
        exit(1);
    }
}

static CVPixelBufferRef buffer(OSType format, int w, int h) {
    CVPixelBufferRef pb;
    NSDictionary *attrs = @{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}};
    check(CVPixelBufferCreate(NULL, w, h, format, (__bridge CFDictionaryRef)attrs, &pb), "buffer");
    return pb;
}

// Four quadrants with distinct luma levels, or 16 video-range PQ steps.
static void fill(CVPixelBufferRef src, bool pq) {
    check(CVPixelBufferLockBaseAddress(src, 0), "lock input");
    for (int plane = 0; plane < 2; plane++) {
        uint8_t *p = CVPixelBufferGetBaseAddressOfPlane(src, plane);
        for (size_t y = 0; y < CVPixelBufferGetHeightOfPlane(src, plane); y++) {
            for (int x = 0; x < 640; x++) {
                if (pq) ((uint16_t *)p)[x] = (plane ? 512 : 64 + (x / 40) * 876 / 15) << 6;
                else p[x] = plane ? 128 : (x < 320 ? 64 : 192) + (y < 180 ? 0 : 24);
            }
            p += CVPixelBufferGetBytesPerRowOfPlane(src, plane);
        }
    }
    check(CVPixelBufferUnlockBaseAddress(src, 0), "unlock input");
    if (pq) {
        CVBufferSetAttachment(src, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(src, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(src, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, kCVAttachmentMode_ShouldPropagate);
    }
}

static bool matches(const uint32_t *bins, CVPixelBufferRef dst, int x, int y, int w, int h) {
    uint32_t expected[128] = {};
    size_t stride = CVPixelBufferGetBytesPerRowOfPlane(dst, 0);
    uint8_t *row = CVPixelBufferGetBaseAddressOfPlane(dst, 0);
    for (int j = y; j < y + h; j++)
        for (int i = x; i < x + w; i++) expected[row[j * stride + i] >> 1]++;
    return !memcmp(expected, bins, sizeof(expected));
}

static void histogram(VTPixelTransferSessionRef vt, CVPixelBufferRef dst, int x, int y, int w, int h) {
    CFTypeRef result = NULL;
    check(VTSessionCopyProperty(vt, CFSTR("HistogramData"), NULL, &result), "HistogramData");
    NSData *data = CFBridgingRelease(result);
    printf("region=(%d,%d %dx%d) bytes=%zu", x, y, w, h, data.length);
    if (data.length != 3 * 128 * sizeof(uint32_t)) exit(1);
    const uint32_t *bins = data.bytes;
    uint32_t sums[3] = {};
    for (int c = 0; c < 3; c++)
        for (int b = 0; b < 128; b++) sums[c] += bins[c * 128 + b];
    printf(" sums=%u,%u,%u Y_matches(x,y)=%d Y_matches(y,0)=%d Y_matches(0,0)=%d\n",
           sums[0], sums[1], sums[2], matches(bins, dst, x, y, w, h),
           matches(bins, dst, y, 0, w, h), matches(bins, dst, 0, 0, w, h));
}

static void properties(VTPixelTransferSessionRef vt, NSDictionary *keys) {
    CFDictionaryRef info;
    check(VTSessionCopySupportedPropertyDictionary(vt, &info), "properties");
    for (NSString *key in [keys.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        CFStringRef k = (__bridge CFStringRef)key;
        int status = VTSessionSetProperty(vt, k, (__bridge CFTypeRef)keys[key]);
        CFTypeRef value = NULL;
        int copy = VTSessionCopyProperty(vt, k, NULL, &value);
        printf("%s listed=%d set=%d get=%d matches=%d\n", key.UTF8String,
               CFDictionaryContainsKey(info, k), status, copy, [CFBridgingRelease(value) isEqual:keys[key]]);
    }
    CFRelease(info);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSDictionary *options = @{
            @"plain": @{},
            @"ase": @{@"EnableASEDirectionalScaling": @YES, @"ASEProcessingType": @1,
                      @"EnableASENoiseEstimation": @YES, @"ASEEnhancementStrength": @0.5},
            @"hist": @{@"EnableHistogram": @YES},
            @"roi": @{@"EnableHistogram": @YES},
            @"reuse": @{@"EnableHistogram": @YES},
            @"sw": @{@"EnableHardwareAcceleratedTransfer": @NO, @"EnableGPUAcceleratedTransfer": @NO},
            @"pq": @{},
            @"auto": @{@"Convert10BitHDRToSDRFor8BitDestinationWithUnspecifiedColorProperties": @YES},
            @"709": @{(id)kVTPixelTransferPropertyKey_DestinationTransferFunction: (id)kCVImageBufferTransferFunction_ITU_R_709_2,
                      (id)kVTPixelTransferPropertyKey_DestinationColorPrimaries: (id)kCVImageBufferColorPrimaries_ITU_R_709_2,
                      (id)kVTPixelTransferPropertyKey_DestinationYCbCrMatrix: (id)kCVImageBufferYCbCrMatrix_ITU_R_709_2}
        };
        NSString *mode = argc == 2 ? @(argv[1]) : @"";
        if (!options[mode]) {
            fprintf(stderr, "usage: %s plain|ase|hist|roi|reuse|sw|pq|auto|709\n", argv[0]);
            return 2;
        }
        bool pq = [@[@"pq", @"auto", @"709"] containsObject:mode];
        bool reuse = [mode isEqual:@"reuse"];
        bool roi = reuse || [mode isEqual:@"roi"];
        VTPixelTransferSessionRef vt = NULL;
        CVPixelBufferRef src = buffer(pq ? 'x420' : '420v', 640, 360);
        CVPixelBufferRef dst = buffer('420v', pq ? 640 : 1280, pq ? 360 : 720);
        fill(src, pq);
        for (int i = 0; i < (roi ? 4 : 1); i++) {
            if (!reuse || i == 0) {
                if (vt) CFRelease(vt);
                check(VTPixelTransferSessionCreate(NULL, &vt), "session");
                properties(vt, options[mode]);
            }
            int x = (i % 2) * 768, y = (i / 2) * 440;
            if (roi) {
                NSDictionary *rect = @{@"X": @(x), @"Y": @(y), @"Width": @320, @"Height": @120};
                properties(vt, @{@"HistogramRectangle": rect});
            }
            check(VTPixelTransferSessionTransferImage(vt, src, dst), "transfer");
            check(CVPixelBufferLockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "lock output");
            if (roi) histogram(vt, dst, x, y, 320, 120);
            else if ([mode isEqual:@"hist"]) histogram(vt, dst, 0, 0, 1280, 720);
            if (i == 0) {
                uint8_t *row = CVPixelBufferGetBaseAddressOfPlane(dst, 0);
                printf("Y:");
                for (int j = 0; j < 16; j++) printf(" %d", row[pq ? j * 40 + 20 : 632 + j]);
                puts("");
            }
            check(CVPixelBufferUnlockBaseAddress(dst, kCVPixelBufferLock_ReadOnly), "unlock output");
        }
        if (pq) {
            CFTypeRef tf = CVBufferCopyAttachment(dst, kCVImageBufferTransferFunctionKey, NULL);
            NSString *transfer = CFBridgingRelease(tf);
            printf("transfer_function=%s\n", transfer.UTF8String ?: "unset");
        }
        CVPixelBufferRelease(src);
        CVPixelBufferRelease(dst);
        CFRelease(vt);
    }
}

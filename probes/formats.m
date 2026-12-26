#import "../ase.h"
#import <CoreVideo/CoreVideo.h>

// Feed two neutral gray fields through each route, then inspect the output
// via a plain BGRA conversion. Status alone cannot distinguish stale output.
static CFTypeRef acc;

static CVPixelBufferRef image(OSType fmt, int size) {
    CVPixelBufferRef pb = NULL;
    NSDictionary *opts = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    CVPixelBufferCreate(NULL, size, size, fmt, (__bridge CFDictionaryRef)opts, &pb);
    return pb;
}

static int movePixels(CVPixelBufferRef a, CVPixelBufferRef b, NSDictionary *opts) {
    return IOSurfaceAcceleratorTransferSurface(acc, CVPixelBufferGetIOSurface(a),
                                               CVPixelBufferGetIOSurface(b), (__bridge CFDictionaryRef)opts,
                                               NULL, NULL, NULL);
}

static int readCenter(CVPixelBufferRef pb) {
    CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    int size = (int)CVPixelBufferGetWidth(pb);
    uint8_t *base = CVPixelBufferGetBaseAddress(pb);
    int b = base[size / 2 * CVPixelBufferGetBytesPerRow(pb) + 4 * (size / 2)];
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    return b;
}

static void test(OSType fmt) {
    CVPixelBufferRef gray = image('BGRA', 128), converted = image(fmt, 128);
    CVPixelBufferRef dest = image(fmt, 256), back = image('BGRA', 256);
    char name[5] = {(char)(fmt >> 24), (char)(fmt >> 16), (char)(fmt >> 8), (char)fmt, 0};
    printf("%s", fmt == 32 ? "ARGB" : name);
    if (!converted || !dest)
        printf(" allocation failed");
    else
        for (int opt = 0; opt < 3; opt++) {
            NSDictionary *opts = @[ @{},
                                    @{@"DirectionalScalingEnable" : @YES},
                                    @{@"EnhanceEnable" : @YES} ][opt];
            printf(" %s=", (const char *[]){"plain", "dir", "enhance"}[opt]);
            for (int i = 0; i < 2; i++) {
                uint8_t value = i ? 192 : 64;
                CVPixelBufferLockBaseAddress(gray, 0);
                for (int y = 0; y < 128; y++) {
                    uint32_t *row = (uint32_t *)((uint8_t *)CVPixelBufferGetBaseAddress(gray) +
                                                 y * CVPixelBufferGetBytesPerRow(gray));
                    for (int x = 0; x < 128; x++)
                        row[x] = 0xff000000 | value * 0x010101;
                }
                CVPixelBufferUnlockBaseAddress(gray, 0);
                int err = movePixels(gray, converted, @{});
                if (err) {
                    printf("in:%08x", err);
                    break;
                }
                err = movePixels(converted, dest, opts);
                if (err) {
                    printf("scale:%08x", err);
                    break;
                }
                err = movePixels(dest, back, @{});
                if (err) {
                    printf("out:%08x", err);
                    break;
                }
                printf("%s%d", i ? "/" : "", readCenter(back));
            }
        }
    puts("");
    if (converted) CVPixelBufferRelease(converted);
    if (dest) CVPixelBufferRelease(dest);
    CVPixelBufferRelease(gray);
    CVPixelBufferRelease(back);
}

int main(void) {
    @autoreleasepool {
        int err = IOSurfaceAcceleratorCreate(NULL, NULL, &acc);
        if (err) {
            fprintf(stderr, "create: 0x%x\n", err);
            return 1;
        }
        OSType formats[] = {'BGRA', 'RGBA', 32,     'ABGR', 'l10r', 'w30r', 'w40a', 'w40m',
                            'l64r', 'RGhA', 'RGfA', 'L565', 'L008', 'L010', 'L012', 'L016',
                            'L00h', '2vuy', 'yuvs', 'y420', '420v', '420f', '422v', '422f',
                            '444v', '444f', 'x420', 'xf20', 'x422', 'xf22', 'x444', 'xf44'};
        for (size_t i = 0; i < sizeof(formats) / sizeof(*formats); i++)
            test(formats[i]);
        CFRelease(acc);
    }
}

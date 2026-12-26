#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <MetalKit/MetalKit.h>
#import "../ase.h"
#import "../msr/msr.h"
#import <MetalFX/MetalFX.h>
#include <unistd.h>

extern id<MTLTexture> makeHUD(id<MTLDevice>, NSUInteger, NSUInteger);
typedef enum { Full, Split, Native, Linear } Mode;

static void check(int status, const char *operation) {
    if (status) {
        fprintf(stderr, "%s failed (0x%08x)\n", operation, status);
        exit(1);
    }
}

static id<MTLTexture> surface(id<MTLDevice> device, NSUInteger w, NSUInteger h) {
    NSDictionary *props = @{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
                              (id)kCVPixelBufferMetalCompatibilityKey: @YES };
    CVPixelBufferRef pixels;
    check(CVPixelBufferCreate(NULL, w, h, kCVPixelFormatType_32BGRA,
                              (__bridge CFDictionaryRef)props, &pixels), "pixel buffer");
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:w height:h mipmapped:NO];
    desc.storageMode = MTLStorageModeShared;
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> tex = [device newTextureWithDescriptor:desc iosurface:CVPixelBufferGetIOSurface(pixels) plane:0];
    CVPixelBufferRelease(pixels);
    if (!tex) { fprintf(stderr, "Cannot wrap IOSurface in a Metal texture\n"); exit(1); }
    return tex;
}

static id<MTLComputePipelineState> pipeline(id<MTLLibrary> library, NSString *name) {
    NSError *error;
    id<MTLComputePipelineState> state = [library.device newComputePipelineStateWithFunction:[library newFunctionWithName:name]
                                                                                     error:&error];
    if (!state) { NSLog(@"%@: %@", name, error); exit(1); }
    return state;
}

static void finish(id<MTLCommandBuffer> cmd) {
    [cmd commit];
    [cmd waitUntilCompleted];
    if (cmd.error) { NSLog(@"%@", cmd.error); exit(1); }
}

static void sortTimes(double *ms, int count) {
    qsort_b(ms, count, sizeof(double), ^int(const void *a, const void *b) {
        double x = *(const double *)a, y = *(const double *)b;
        return (x > y) - (x < y);
    });
}

static int compareFrames(id<MTLTexture> a, id<MTLTexture> b) {
    IOSurfaceRef x = a.iosurface, y = b.iosurface;
    IOSurfaceLock(x, kIOSurfaceLockReadOnly, NULL);
    IOSurfaceLock(y, kIOSurfaceLockReadOnly, NULL);
    int different = 0;
    for (size_t row = 0; row < a.height; row++) {
        different |= memcmp((char *)IOSurfaceGetBaseAddress(x) + row * IOSurfaceGetBytesPerRow(x),
                            (char *)IOSurfaceGetBaseAddress(y) + row * IOSurfaceGetBytesPerRow(y), a.width * 4);
    }
    IOSurfaceUnlock(y, kIOSurfaceLockReadOnly, NULL);
    IOSurfaceUnlock(x, kIOSurfaceLockReadOnly, NULL);
    return different;
}

@interface Renderer : NSObject
@end

@implementation Renderer {
    id<MTLCommandQueue> queue;
    id<MTLComputePipelineState> world, composite;
    id<MTLTexture> small, large, hudHD, hud4K, lowFrame, frame;
    CFTypeRef scaler;
    NSDictionary *options;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device {
    if ((self = [super init])) {
        NSError *error;
        NSString *source = [NSString stringWithContentsOfFile:@"demo/world.metal" encoding:NSUTF8StringEncoding error:&error];
        if (!source) { NSLog(@"%@", error); exit(1); }
        id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
        if (!library) { NSLog(@"%@", error); exit(1); }
        queue = [device newCommandQueue];
        world = pipeline(library, @"world");
        composite = pipeline(library, @"composite");
        check(IOSurfaceAcceleratorCreate(NULL, NULL, &scaler), "accelerator");
        options = @{kIOSurfaceAcceleratorDirectionalScalingEnable: @YES};
        small = surface(device, 1920, 1080);
        large = surface(device, 3840, 2160);
        lowFrame = surface(device, 1920, 1080);
        frame = surface(device, 3840, 2160);
        hudHD = makeHUD(device, 1920, 1080);
        hud4K = makeHUD(device, 3840, 2160);
    }
    return self;
}

- (void)dealloc { CFRelease(scaler); }

- (void)scale:(id<MTLTexture>)src into:(id<MTLTexture>)dst {
    check(IOSurfaceAcceleratorTransferSurface(scaler, src.iosurface, dst.iosurface,
                                            (__bridge CFDictionaryRef)options, NULL, NULL, NULL), "ASE");
}

- (void)encodeWorld:(id<MTLCommandBuffer>)cmd scene:(id<MTLTexture>)scene time:(float)time {
    MTLSize group = MTLSizeMake(16, 16, 1);
    id<MTLComputeCommandEncoder> encoder = [cmd computeCommandEncoder];
    [encoder setComputePipelineState:world];
    [encoder setTexture:scene atIndex:0];
    [encoder setBytes:&time length:sizeof(time) atIndex:0];
    [encoder dispatchThreads:MTLSizeMake(scene.width, scene.height, 1) threadsPerThreadgroup:group];
    [encoder endEncoding];
}

- (void)encodeHUD:(id<MTLCommandBuffer>)cmd scene:(id<MTLTexture>)scene hud:(id<MTLTexture>)hud
           output:(id<MTLTexture>)output {
    MTLSize group = MTLSizeMake(16, 16, 1);
    id<MTLComputeCommandEncoder> encoder = [cmd computeCommandEncoder];
    [encoder setComputePipelineState:composite];
    [encoder setTexture:scene atIndex:0];
    [encoder setTexture:hud atIndex:1];
    [encoder setTexture:output atIndex:2];
    [encoder dispatchThreads:MTLSizeMake(output.width, output.height, 1) threadsPerThreadgroup:group];
    [encoder endEncoding];
}

- (id<MTLTexture>)render:(Mode)mode time:(float)time {
    id<MTLTexture> scene = mode == Native ? large : small;
    id<MTLTexture> output = mode == Full ? lowFrame : frame;
    id<MTLCommandBuffer> cmd = [queue commandBuffer];
    [self encodeWorld:cmd scene:scene time:time];
    // ASE reads immediately. A committed Metal buffer alone does not order the two engines.
    if (mode == Split) {
        finish(cmd);
        [self scale:small into:large];
        scene = large;
        cmd = [queue commandBuffer];
    }
    [self encodeHUD:cmd scene:scene hud:mode == Full ? hudHD : hud4K output:output];
    finish(cmd);
    if (mode == Full) [self scale:lowFrame into:frame];
    return frame;
}

- (void)runPipeline:(NSString *)name cap:(int)cap frames:(int)frames {
    BOOL verify = [name isEqual:@"verify"];
    BOOL ase = [name isEqual:@"ase"] || verify;
    BOOL fx = [name isEqual:@"metalfx"];
    BOOL native = [name isEqual:@"native"];
    BOOL serial = [name isEqual:@"serial"];
    if (!ase && !fx && !native && !serial && ![name isEqual:@"linear"]) {
        fprintf(stderr, "choose ase, serial, metalfx, native, linear or verify\n");
        exit(2);
    }
    id<MTLDevice> device = queue.device;
    id<MTLCommandQueue> post = [device newCommandQueue];
    enum { slots = 2 };
    id<MTLTexture> src[slots], dst[slots], output[slots];
    id<MTLSharedEvent> ready[slots], done[slots];
    id<MTLCommandBuffer> pending[slots] = {};
    msr_stream *streams[slots] = {};
    id<MTLFXSpatialScaler> scalerFX = nil;
    if (fx) {
        MTLFXSpatialScalerDescriptor *desc = [MTLFXSpatialScalerDescriptor new];
        desc.colorTextureFormat = desc.outputTextureFormat = MTLPixelFormatBGRA8Unorm;
        desc.inputWidth = 1920;
        desc.inputHeight = 1080;
        desc.outputWidth = 3840;
        desc.outputHeight = 2160;
        desc.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
        scalerFX = [desc newSpatialScalerWithDevice:device];
        if (!scalerFX) { fprintf(stderr, "MetalFX unavailable\n"); exit(1); }
    }
    for (int i = 0; i < slots; i++) {
        src[i] = native ? surface(device, 3840, 2160) : surface(device, 1920, 1080);
        output[i] = surface(device, 3840, 2160);
        if (ase) {
            check(msr_open(&streams[i]), "open");
            ready[i] = [device newSharedEvent];
            done[i] = [device newSharedEvent];
            dst[i] = surface(device, 3840, 2160);
        } else if (fx) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:3840 height:2160 mipmapped:NO];
            d.storageMode = MTLStorageModePrivate;
            d.usage = scalerFX.outputTextureUsage | MTLTextureUsageShaderRead;
            dst[i] = [device newTextureWithDescriptor:d];
            assert((src[i].usage & scalerFX.colorTextureUsage) == scalerFX.colorTextureUsage);
        }
    }

    double *latency = calloc(frames, sizeof(double));
    uint64_t start = 0;
    int count = verify ? 12 : frames;
    for (int pass = verify ? 1 : 0; pass < 2; pass++) {
        int n = pass ? count : 16;
        start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        for (int f = 0; f < n + slots; f++) @autoreleasepool {
            int i = f % slots;
            if (pending[i]) {
                if (ase) check(msr_wait(streams[i], 2000), "completion");
                [pending[i] waitUntilCompleted];
                if (pending[i].error) { NSLog(@"%@", pending[i].error); exit(1); }
                pending[i] = nil;
                if (verify) {
                    [self render:Split time:(f - slots) / 60.0f];
                    check(compareFrames(frame, output[i]), "serial/async pixel mismatch");
                }
            }
            if (f >= n) continue;
            if (cap) {
                uint64_t target = start + (uint64_t)f * 1000000000 / cap;
                uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                if (now < target) usleep((useconds_t)((target - now) / 1000));
            }
            float t = f / 60.0f;
            uint64_t began = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            if (serial) {
                [self render:Split time:t];
                latency[f] = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) * 1e-6;
                continue;
            }
            id<MTLCommandBuffer> cmd = [queue commandBuffer];
            [self encodeWorld:cmd scene:src[i] time:t];
            if (ase) {
                uint64_t v = pass * frames + f + 1;
                [cmd encodeSignalEvent:ready[i] value:v];
                [cmd commit];
                msr_events signals = {(__bridge void *)ready[i], v, (__bridge void *)done[i], v};
                check(msr_submit(streams[i], src[i].iosurface, dst[i].iosurface, MSR_DIRECTIONAL, &signals), "submit");
                cmd = [post commandBuffer];
                [cmd encodeWaitForEvent:done[i] value:v];
            } else if (fx) {
                scalerFX.colorTexture = src[i];
                scalerFX.outputTexture = dst[i];
                [scalerFX encodeToCommandBuffer:cmd];
            }
            [self encodeHUD:cmd scene:(ase || fx) ? dst[i] : src[i] hud:hud4K output:output[i]];
            double *sample = &latency[f];
            [cmd addCompletedHandler:^(id<MTLCommandBuffer> __unused buffer) {
                *sample = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - began) * 1e-6;
            }];
            [cmd commit];
            pending[i] = cmd;
        }
    }
    double seconds = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) * 1e-9;
    if (verify) printf("%d complete BGRA frames matched the serial ASE path byte for byte\n",count);
    else {
        sortTimes(latency, count);
        printf("%s cap=%d frames=%d fps=%.2f latency_p50_ms=%.3f latency_p95_ms=%.3f\n",
               name.UTF8String,cap,count,count/seconds,(latency[count/2-1]+latency[count/2])*0.5,latency[count*95/100-1]);
    }
    free(latency);
    if (ase) for (int i = 0; i < slots; i++) msr_close(streams[i]);
}

- (void)present:(id<CAMetalDrawable>)drawable {
    id<MTLCommandBuffer> cmd = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
    [blit copyFromTexture:frame toTexture:drawable.texture];
    [blit endEncoding];
    [cmd presentDrawable:drawable];
    [cmd commit];
}
@end

static void benchmark(Renderer *renderer) {
    const char *names[] = {"full", "split", "native", "linear"};
    enum { rounds = 4, frames = 120, warmup = 16, count = rounds * frames };
    double times[4][count];
    for (int round = 0; round < rounds; round++) {
        for (int i = 0; i < 4; i++) {
            Mode mode = (i + round) % 4;
            for (int n = -warmup; n < frames; n++) @autoreleasepool {
                float t = (round * frames + MAX(n, 0)) / 60.0f;
                uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                [renderer render:mode time:t];
                uint64_t end = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
                if (n >= 0) times[mode][round * frames + n] = (end - start) * 1e-6;
            }
        }
    }
    puts("Offscreen render to completion, excluding presentation");
    puts("mode frames p50_ms p95_ms");
    for (Mode mode = Full; mode <= Linear; mode++) {
        double *ms = times[mode];
        sortTimes(ms, count);
        printf("%s %d %.3f %.3f\n", names[mode], count,
               (ms[count / 2 - 1] + ms[count / 2]) * 0.5, ms[count * 95 / 100 - 1]);
    }
}

static void writePNG(id<MTLTexture> texture, NSURL *url) {
    NSUInteger w = texture.width, h = texture.height;
    CGColorSpaceRef color = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(NULL, w, h, 8, w*4, color,
                                                  kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    [texture getBytes:CGBitmapContextGetData(context) bytesPerRow:w*4
           fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    if (!dst) { NSLog(@"Cannot create %@", url.path); exit(1); }
    CGImageDestinationAddImage(dst, image, NULL);
    if (!CGImageDestinationFinalize(dst)) { NSLog(@"Cannot write %@", url.path); exit(1); }
    CFRelease(dst);
    CGImageRelease(image);
    CGContextRelease(context);
    CGColorSpaceRelease(color);
}

@interface FlightView : MTKView <NSWindowDelegate>
@property Renderer *renderer;
@end

@implementation FlightView {
    Mode mode;
    double origin, sceneTime;
}
- (BOOL)acceptsFirstResponder { return YES; }
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    mode = Split;
    origin = NSProcessInfo.processInfo.systemUptime;
    [self updateTitle];
}
- (void)updateTitle {
    NSString *label = @[@"ASE full frame", @"ASE world + 4K HUD", @"Native 4K", @"Bilinear + 4K HUD"][mode];
    self.window.title = [NSString stringWithFormat:@"Kestrel Pass    /    %d   %@    ·    1–4 compare    ·    Space %@",
                         mode + 1, label, self.paused ? @"resume" : @"pause"];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = event.charactersIgnoringModifiers;
    if (key.integerValue >= 1 && key.integerValue <= 4) mode = (Mode)(key.integerValue - 1);
    else if ([key isEqual:@" "]) {
        if (self.paused) origin = NSProcessInfo.processInfo.systemUptime - sceneTime;
        self.paused = !self.paused;
    } else if ([key isEqual:@"q"] || event.keyCode == 53) [self.window close];
    else { [super keyDown:event]; return; }
    [self updateTitle];
    if (self.paused) [self draw];
}
- (void)drawRect:(NSRect)rect {
    id<CAMetalDrawable> drawable = self.currentDrawable;
    if (!drawable) return;
    if (!self.paused) sceneTime = NSProcessInfo.processInfo.systemUptime - origin;
    [_renderer render:mode time:sceneTime];
    [_renderer present:drawable];
}
- (void)windowWillClose:(NSNotification *)notification { [NSApp terminate:nil]; }
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        BOOL bench = argc == 2 && !strcmp(argv[1], "--bench");
        BOOL pipe = argc >= 3 && argc <= 5 && !strcmp(argv[1], "--pipeline");
        if (argc != 1 && !pipe && !bench && (argc != 3 || strcmp(argv[1], "--export"))) {
            fprintf(stderr, "usage: %s [--bench | --export directory | --pipeline mode [fps [frames]]]\n", argv[0]);
            return 2;
        }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) { fprintf(stderr, "No Metal device available\n"); return 1; }
        Renderer *renderer = [[Renderer alloc] initWithDevice:device];
        if (pipe) {
            int cap = argc >= 4 ? atoi(argv[3]) : 0;
            int frames = argc == 5 ? atoi(argv[4]) : 300;
            if (cap < 0 || cap > 1000 || frames < 16 || frames > 100000 || frames % 2) return 2;
            [renderer runPipeline:@(argv[2]) cap:cap frames:frames];
            return 0;
        }
        if (bench) {
            benchmark(renderer);
            return 0;
        }
        if (argc == 3) {
            NSURL *dir = [NSURL fileURLWithPath:@(argv[2]) isDirectory:YES];
            NSError *error;
            if (![NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:&error]) {
                NSLog(@"%@", error);
                return 1;
            }
            NSArray *names = @[@"full.png", @"split.png", @"native.png", @"linear.png"];
            for (Mode mode = Full; mode <= Linear; mode++) @autoreleasepool {
                writePNG([renderer render:mode time:0], [dir URLByAppendingPathComponent:names[mode]]);
            }
            return 0;
        }
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSRect bounds = NSMakeRect(0, 0, 1280, 720);
        FlightView *view = [[FlightView alloc] initWithFrame:bounds device:device];
        view.renderer = renderer;
        view.framebufferOnly = NO;
        view.autoResizeDrawable = NO;
        view.drawableSize = NSMakeSize(3840, 2160);
        NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable;
        NSWindow *window = [[NSWindow alloc] initWithContentRect:bounds styleMask:style backing:NSBackingStoreBuffered defer:NO];
        window.contentAspectRatio = bounds.size;
        window.contentView = view;
        window.delegate = view;
        [window makeFirstResponder:view];
        [window center];
        [window makeKeyAndOrderFront:nil];
        [NSApp activate];
        [NSApp run];
    }
}

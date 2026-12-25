#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <MetalKit/MetalKit.h>
#import "../ase.h"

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

- (id<MTLTexture>)render:(Mode)mode time:(float)time {
    id<MTLTexture> scene = mode == Native ? large : small;
    id<MTLTexture> output = mode == Full ? lowFrame : frame;
    MTLSize group = MTLSizeMake(16, 16, 1);
    id<MTLCommandBuffer> cmd = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [cmd computeCommandEncoder];
    [encoder setComputePipelineState:world];
    [encoder setTexture:scene atIndex:0];
    [encoder setBytes:&time length:sizeof(time) atIndex:0];
    [encoder dispatchThreads:MTLSizeMake(scene.width, scene.height, 1) threadsPerThreadgroup:group];
    [encoder endEncoding];

    // ASE reads immediately. A committed Metal buffer alone does not order the two engines.
    if (mode == Split) {
        finish(cmd);
        [self scale:small into:large];
        scene = large;
        cmd = [queue commandBuffer];
    }
    encoder = [cmd computeCommandEncoder];
    [encoder setComputePipelineState:composite];
    [encoder setTexture:scene atIndex:0];
    [encoder setTexture:mode == Full ? hudHD : hud4K atIndex:1];
    [encoder setTexture:output atIndex:2];
    [encoder dispatchThreads:MTLSizeMake(output.width, output.height, 1) threadsPerThreadgroup:group];
    [encoder endEncoding];
    finish(cmd);
    if (mode == Full) [self scale:lowFrame into:frame];
    return frame;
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
        qsort_b(ms, count, sizeof(double), ^int(const void *a, const void *b) {
            double x = *(const double *)a, y = *(const double *)b;
            return (x > y) - (x < y);
        });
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
        if (argc != 1 && !bench && (argc != 3 || strcmp(argv[1], "--export"))) {
            fprintf(stderr, "usage: %s [--bench | --export directory]\n", argv[0]);
            return 2;
        }
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) { fprintf(stderr, "No Metal device available\n"); return 1; }
        Renderer *renderer = [[Renderer alloc] initWithDevice:device];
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

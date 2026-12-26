#import "msr.h"
#import <Foundation/Foundation.h>
#import <IOKit/IOReturn.h>
#include <dlfcn.h>

@interface NSObject (MSREvent)
- (id)IOSurfaceSharedEvent;
@end

typedef void (*Completion)(void *, int, void *);
typedef int (*Transfer)(CFTypeRef, IOSurfaceRef, IOSurfaceRef, CFDictionaryRef, Completion, void *, void *);

struct msr_stream {
    CFTypeRef accelerator;
    CFRunLoopSourceRef source;
    Transfer transfer;
    IOSurfaceRef src, dst;
    CFTypeRef ready, done;
    bool pending;
    int result;
};

static CFStringRef const modeName = CFSTR("msr.transfer");

int msr_open(msr_stream **out) {
    *out = NULL;
    static int (*create)(CFAllocatorRef, CFDictionaryRef, CFTypeRef *);
    static CFRunLoopSourceRef (*getSource)(CFTypeRef);
    static Transfer transfer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *lib =
            dlopen("/System/Library/PrivateFrameworks/IOSurfaceAccelerator.framework/IOSurfaceAccelerator",
                   RTLD_LOCAL | RTLD_NOW);
        if (!lib) return;
        create = dlsym(lib, "IOSurfaceAcceleratorCreate");
        getSource = dlsym(lib, "IOSurfaceAcceleratorGetRunLoopSource");
        transfer = dlsym(lib, "IOSurfaceAcceleratorTransferSurface");
    });
    if (!create || !getSource || !transfer) return kIOReturnUnsupported;
    msr_stream *s = calloc(1, sizeof(*s));
    if (!s) return kIOReturnNoMemory;
    int err = create(NULL, NULL, &s->accelerator);
    if (err) {
        free(s);
        return err;
    }
    s->source = getSource(s->accelerator);
    if (!s->source) {
        CFRelease(s->accelerator);
        free(s);
        return kIOReturnUnsupported;
    }
    s->transfer = transfer;
    CFRunLoopAddSource(CFRunLoopGetCurrent(), s->source, modeName);
    *out = s;
    return 0;
}

static void complete(void *context, int status, void *unused) {
    (void)unused;
    msr_stream *s = context;
    s->result = status;
    s->pending = false;
    CFRelease(s->src);
    CFRelease(s->dst);
    if (s->ready) CFRelease(s->ready);
    if (s->done) CFRelease(s->done);
    s->ready = s->done = NULL;
}

int msr_submit(msr_stream *s, IOSurfaceRef src, IOSurfaceRef dst, msr_mode mode, const msr_events *events) {
    if (s->pending) return kIOReturnBusy;
    if (!src || !dst || src == dst) return kIOReturnBadArgument;
    @autoreleasepool {
        NSMutableDictionary *opts = [NSMutableDictionary dictionary];
        switch (mode) {
            case MSR_DEFAULT:
                break;
            case MSR_DIRECTIONAL:
                opts[@"DirectionalScalingEnable"] = @YES;
                break;
            case MSR_ENHANCE:
                opts[@"EnhanceEnable"] = @YES;
                break;
            default:
                return kIOReturnBadArgument;
        }
        if (events) {
            id ready = (__bridge id)events->ready, done = (__bridge id)events->done;
            if (!ready || !done || ready == done || !events->signal_value) return kIOReturnBadArgument;
            if (![ready respondsToSelector:@selector(IOSurfaceSharedEvent)] ||
                ![done respondsToSelector:@selector(IOSurfaceSharedEvent)])
                return kIOReturnUnsupported;
            id input = [ready IOSurfaceSharedEvent], output = [done IOSurfaceSharedEvent];
            if (!input || !output) return kIOReturnUnsupported;
            s->ready = CFBridgingRetain(input);
            s->done = CFBridgingRetain(output);
            // The framework unboxes each IOSurfaceSharedEvent address to look up its port.
            opts[@"SharedEventSrcRef"] = @((uintptr_t)s->ready);
            opts[@"SharedEventSrcWait"] = @(events->wait_value);
            opts[@"SharedEventDstRef"] = @((uintptr_t)s->done);
            opts[@"SharedEventDstSignal"] = @(events->signal_value);
        }
        s->src = (IOSurfaceRef)CFRetain(src);
        s->dst = (IOSurfaceRef)CFRetain(dst);
        s->pending = true;
        int err = s->transfer(s->accelerator, src, dst, (__bridge CFDictionaryRef)opts, complete, s, NULL);
        if (err) complete(s, err, NULL);
        return err;
    }
}

int msr_wait(msr_stream *s, uint32_t timeout_ms) {
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + timeout_ms * 1000000ULL;
    while (s->pending) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        CFRunLoopRunInMode(modeName, now < deadline ? (deadline - now) * 1e-9 : 0, true);
        if (s->pending && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= deadline) return kIOReturnTimeout;
    }
    return s->result;
}

void msr_close(msr_stream *s) {
    while (s->pending)
        msr_wait(s, 1000);
    CFRunLoopRemoveSource(CFRunLoopGetCurrent(), s->source, modeName);
    CFRelease(s->accelerator);
    free(s);
}

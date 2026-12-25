#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>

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

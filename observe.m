#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#include <spawn.h>
#include <sys/wait.h>

extern char **environ;

// libIOReport ships a link stub but no user-space header.
extern NSDictionary *IOReportCopyChannelsInGroup(NSString *, NSString *, uint64_t, uint64_t, uint64_t) NS_RETURNS_RETAINED;
extern NSString *IOReportChannelGetChannelName(NSDictionary *);
extern NSString *IOReportChannelGetSubGroup(NSDictionary *);
extern NSString *IOReportChannelGetUnitLabel(NSDictionary *);
extern id IOReportCreateSubscription(void *, NSMutableDictionary *, NSMutableDictionary **, uint64_t, void *) NS_RETURNS_RETAINED;
extern NSDictionary *IOReportCreateSamples(id, NSDictionary *, void *) NS_RETURNS_RETAINED;
extern NSDictionary *IOReportCreateSamplesDelta(NSDictionary *, NSDictionary *, void *) NS_RETURNS_RETAINED;
extern int64_t IOReportSimpleGetIntegerValue(NSDictionary *, int);
extern int IOReportStateGetCount(NSDictionary *);
extern NSString *IOReportStateGetNameForIndex(NSDictionary *, int);
extern int64_t IOReportStateGetResidency(NSDictionary *, int);

static NSDictionary *properties(io_service_t driver) {
    CFMutableDictionaryRef props;
    if (IORegistryEntryCreateCFProperties(driver, &props, NULL, 0) != KERN_SUCCESS) {
        fprintf(stderr, "Cannot read scaler driver properties\n");
        exit(1);
    }
    return CFBridgingRelease(props);
}

static id subscribe(NSMutableDictionary **active) {
    NSMutableArray *wanted = [NSMutableArray array];
    // T6041 pmgr perf-counters. See hardware.py for the device names.
    NSArray *pmgr = @[@"DEV072", @"DEV073", @"CLK183", @"PWR295", @"PWR296",
                      @"DEV127", @"DEV128", @"CLK188", @"PWR337", @"PWR338"];
    for (NSString *group in @[@"SoC Stats", @"Energy Model", @"GPU Stats", @"Interrupt Statistics (by index)"]) {
        NSDictionary *channels = IOReportCopyChannelsInGroup(group, nil, 0, 0, 0);
        for (NSDictionary *ch in channels[@"IOReportChannels"]) {
            NSString *name = IOReportChannelGetChannelName(ch);
            NSString *sub = IOReportChannelGetSubGroup(ch);
            if (([sub isEqual:@"PMGR Counters"] && [pmgr containsObject:name]) ||
                [name isEqual:@"MSR"] || [name isEqual:@"GPU Energy"] || [name isEqual:@"GPUPH"] ||
                ([sub hasPrefix:@"scaler"] && [sub hasSuffix:@" 0"] &&
                 [name hasSuffix:@"First Level Interrupt Handler Count"])) {
                [wanted addObject:ch];
            }
        }
    }
    return IOReportCreateSubscription(NULL, [@{@"IOReportChannels": wanted} mutableCopy], active, 0, NULL);
}

static void report(NSDictionary *delta, double seconds) {
    for (NSDictionary *ch in delta[@"IOReportChannels"]) {
        NSString *name = IOReportChannelGetChannelName(ch);
        if ([name isEqual:@"GPUPH"]) {
            int64_t off = 0, total = 0;
            for (int i = 0; i < IOReportStateGetCount(ch); i++) {
                int64_t ticks = IOReportStateGetResidency(ch, i);
                total += ticks;
                if ([IOReportStateGetNameForIndex(ch, i) isEqual:@"OFF"]) off = ticks;
            }
            if (total > 0) fprintf(stderr, "GPUPH non-OFF=%.2f%%\n", 100.0 * (total - off) / total);
        } else if ([name hasSuffix:@"Handler Count"]) {
            fprintf(stderr, "%s IRQs=%lld\n", IOReportChannelGetSubGroup(ch).UTF8String,
                    IOReportSimpleGetIntegerValue(ch, 0));
        } else if ([IOReportChannelGetSubGroup(ch) isEqual:@"PMGR Counters"]) {
            fprintf(stderr, "%s=%lld\n", name.UTF8String, IOReportSimpleGetIntegerValue(ch, 0));
        } else {
            NSString *unit = IOReportChannelGetUnitLabel(ch);
            int64_t energy = IOReportSimpleGetIntegerValue(ch, 0);
            fprintf(stderr, "%s=%lld %s", name.UTF8String, energy, unit.UTF8String);
            NSNumber *scale = @{@"mJ": @1, @"uJ": @1e-3, @"nJ": @1e-6}[unit];
            if (!energy) fprintf(stderr, " (no change)");
            else if (scale) fprintf(stderr, " (%.2f mW)", energy * scale.doubleValue / seconds);
            fputc('\n', stderr);
        }
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "usage: %s command [args ...]\n", argv[0]);
            return 2;
        }
        io_service_t driver = IOServiceGetMatchingService(kIOMainPortDefault,
                                                          IOServiceMatching("AppleM2ScalerCSCDriver"));
        NSMutableDictionary *active = nil;
        id sub = subscribe(&active);
        NSDictionary *before = properties(driver);
        NSDictionary *first = sub ? IOReportCreateSamples(sub, active, NULL) : nil;
        uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        pid_t pid;
        int err = posix_spawnp(&pid, argv[1], NULL, NULL, argv + 1, environ);
        if (err) {
            fprintf(stderr, "%s: %s\n", argv[1], strerror(err));
            return 127;
        }
        int status;
        while (waitpid(pid, &status, 0) < 0) {
            if (errno == EINTR) continue;
            perror("waitpid");
            return 1;
        }
        double seconds = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) * 1e-9;
        NSDictionary *last = first ? IOReportCreateSamples(sub, active, NULL) : nil;
        NSDictionary *after = properties(driver);
        IOObjectRelease(driver);
        fprintf(stderr, "System-wide deltas over %.4f s (includes process startup and exit)\n", seconds);
        for (int i = 0; i < [before[@"NumScalers"] intValue]; i++) {
            NSString *usage = [NSString stringWithFormat:@"ScalerUsage_%d", i];
            NSString *load = [NSString stringWithFormat:@"ScalerLoad_%d", i];
            fprintf(stderr, "%s=%lld %s=%lld\n", usage.UTF8String,
                    [after[usage] longLongValue] - [before[usage] longLongValue], load.UTF8String,
                    [after[load] longLongValue] - [before[load] longLongValue]);
        }
        NSDictionary *delta = last ? IOReportCreateSamplesDelta(first, last, NULL) : nil;
        if (delta) report(delta, seconds);
        else fprintf(stderr, "IOReport unavailable\n");
        return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
    }
}

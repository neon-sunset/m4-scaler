#pragma once

#include <IOSurface/IOSurface.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct msr_stream msr_stream;
typedef enum { MSR_DEFAULT, MSR_DIRECTIONAL, MSR_ENHANCE } msr_mode;

typedef struct {
    void *ready;  // id<MTLSharedEvent>, signaled by the producer
    uint64_t wait_value;
    void *done;   // distinct id<MTLSharedEvent>, signaled by the scaler
    uint64_t signal_value;
} msr_events;

// One pending transfer per stream. Use the stream on its creating thread.
int msr_open(msr_stream **out);
int msr_submit(msr_stream *stream, IOSurfaceRef src, IOSurfaceRef dst,
               msr_mode mode, const msr_events *events);
// Zero polls. A timeout leaves the transfer in flight.
int msr_wait(msr_stream *stream, uint32_t timeout_ms);
// Drains a pending transfer. The producer must eventually signal ready.
void msr_close(msr_stream *stream);

#ifdef __cplusplus
}
#endif

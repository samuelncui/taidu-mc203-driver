#ifndef MC203SE_VIRTUAL_MOUSE_BACKEND_H
#define MC203SE_VIRTUAL_MOUSE_BACKEND_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Real and effective UID 0 required. Starts asynchronously; never waits for
// daemon readiness on the USB loop. Recreate a failed backend without releasing
// the receiver's USB interfaces. Uses the installed signed Karabiner daemon.
int native_mouse_start(void);
int native_mouse_failed(void);
int native_mouse_ready(void);

// Exact eight-byte internal layout, native buttons 1..5 plus helper markers
// 6..8, signed16 XY, signed8 wheel/pan. Physical reports are validated upstream.
// Splits each axis into the minimum number of balanced [-127,127] reports.
// Startup held-button suppression belongs to the physical receiver boundary.
// 1 means submitted, NOT OS delivery. 0 is a permanent session
// failure (including whole-frame backpressure); reset the output session.
// This does not require releasing USB ownership or stopping the receiver service.
int native_mouse_report(const uint8_t *bytes, size_t length);

// Serialized with start/ready/report. Best-effort zero report and termination;
// waits at most one second for daemon response/readiness change, then disconnects.
// No system daemon shutdown, per-report device ACK, or native USB rebind promise.
// Not signal-handler safe.
void native_mouse_close(void);

#ifdef __cplusplus
}
#endif
#endif

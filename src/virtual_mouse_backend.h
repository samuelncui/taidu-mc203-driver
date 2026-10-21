#ifndef MC203SE_VIRTUAL_MOUSE_BACKEND_H
#define MC203SE_VIRTUAL_MOUSE_BACKEND_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Real and effective UID 0 required. Timeout must be finite and in (0, 30].
// One active session; a completed close permits a fresh session. No automatic
// reconnect within a session. Uses the installed signed Karabiner daemon.
int native_mouse_open(double timeout_seconds);
int native_mouse_ready(void);

// Exact eight-byte internal layout, native buttons 1..5 plus helper markers
// 6..8, signed16 XY, signed8 wheel/pan. Physical reports are validated upstream.
// Splits each axis into the minimum number of balanced [-127,127] reports.
// Initial held-button frames are accepted but discarded until all buttons up.
// 1 means discarded or submitted, NOT OS delivery. 0 is a permanent session
// failure (including whole-frame backpressure); caller must stop and close.
int native_mouse_report(const uint8_t *bytes, size_t length);

// Serialized with open/ready/report. Best-effort zero report and termination;
// waits at most one second for daemon response/readiness change, then disconnects.
// No system daemon shutdown, per-report device ACK, or native USB rebind promise.
// Not signal-handler safe.
void native_mouse_close(void);

#ifdef __cplusplus
}
#endif
#endif

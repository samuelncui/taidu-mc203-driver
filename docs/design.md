# Design and evidence

## Observed trigger

One receiver, one continuous USB capture, all three interfaces acquired before
native HID binding:

| Stage | USB reports | Primary buttons | Motion / wheel |
| --- | ---: | --- | --- |
| Before request | 1,271 | Correct press and release | Present |
| After `SET_PROTOCOL(1)` on interface 0 | 977 | Bits remained zero | Present |

The exact control setup packet was:

```text
21 0B 01 00 00 00 00 00
```

That is a host-to-device HID class request addressed to interface 0, request
`SET_PROTOCOL`, value 1 (report protocol), with no data stage. The request was
the sole explicit control write between the two stages.

The first input after the request was approximately 114 seconds later. No
equal-duration no-request control was performed. Native macOS HID code includes
this request; the available Windows wired initialization trace did not contain
it. These are useful clues, not a complete passive capture of macOS startup or
a Windows receiver comparison. Firmware source is unavailable.

Correct eight-byte reports were already present before the request. Their
format alone does not prove the device's internal protocol state. A conforming
device must handle report-protocol selection correctly regardless. Sending
`SET_PROTOCOL(0)` after the failure did not restore normal buttons in a separate
native-bound test.

## Runtime boundary

```text
MC203SE receiver → three interfaces held by adapter
                → interrupt IN 0x81, eight-byte default mouse report
                → decode / bounded splitting
                → official Karabiner daemon
                → official VirtualHIDDevice driver → macOS HID → applications
```

The adapter performs no control transfers, firmware updates or key remapping.
It matches `A8A5:2255`, revision `0100`, configuration 1 with exactly three
interfaces. Cached descriptors must match the known endpoint shape and HID
report lengths. This is a compatibility guard, not cryptographic device
authentication or a hash of the fetched HID report descriptor.

All three interfaces must be acquired without native HID bindings. Capturing
only auxiliary interfaces did not solve the fault. If native initialization
has already happened, the service waits for a fresh insertion rather than
assuming a late takeover resets the receiver.

Only endpoint `0x81` is read. Its eight-byte layout:

| Bytes | Meaning |
| --- | --- |
| 0–1 | Little-endian button mask, bits 0–4 supported |
| 2–3 | Signed 16-bit X |
| 4–5 | Signed 16-bit Y |
| 6 | Signed 8-bit vertical wheel |
| 7 | Signed 8-bit horizontal wheel |

Unknown button bits or report lengths stop capture. A new session ignores
initial held-button reports until all buttons have been released.

## Output and lifecycle

The pinned official transport and protocol definitions connect to the signed
daemon. The high-level client hides its queue acknowledgments, so this adapter
uses the official lower-level transport and a small request budget. There are
at most 512 unresolved ordinary requests and four reserved cleanup slots.
Each input frame reserves capacity for all of its fragments before submitting
any. Request timeout is one second. This budget covers unresolved adapter
requests, not work already acknowledged and queued inside the official daemon
or macOS; it is not an end-to-end latency guarantee.

An input/backend fault, unplug or sleep ends the session. Cleanup attempts a
zero-button report and virtual mouse termination, then aborts/drains USB reads
and releases the three interfaces. Abrupt power loss or a dead transport cannot
guarantee an acknowledged release. No old input is replayed into a new session.

launchd restarts failed sessions, but the adapter still needs an insertion it
can capture before native HID initialization. A clean foreground duration or
signal stop exits successfully. No always-running administrative shell is
installed; the installed executable and service files are root-owned.

The signed Karabiner components are reused unchanged. Moving all capture into a
custom signed driver could improve attachment control, but that is outside the
current implementation and requires Apple's driver permissions.

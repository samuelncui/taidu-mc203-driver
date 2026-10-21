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
                → native button mapping / remap-source markers 6/7/8
                → bounded movement splitting → official Karabiner daemon
                → official VirtualHIDDevice driver → macOS HID
                → exact-sender user-session CGHID tap → applications
                                      ↳ button/gesture recognition, wheel transform
                                      ↳ macOS desktop / gesture events

Receiver ↔ authenticated local session helper: configuration, readiness, status
CLI      ↔ local session helper: control queries and configuration
```

The adapter performs no control transfers, firmware updates or device-side key
mapping writes. Configured remapping happens in software after report decoding.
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

## Configuration and user-session actions

The root receiver owns USB capture and native mappings. It places remapped
middle/rear/front sources on fixed HID buttons 6/7/8, keeping their transitions,
motion and wheel in the same virtual-HID stream. The logged-in user's helper
uses an exact-sender `kCGHIDEventTap` for ordered button recognition, pointer-space
gestures and system-wheel transformations. Its control socket carries no raw
motion, button or wheel frames. YAML parsing and application queries do not run
inside the USB callback; ordinary reports require no helper round trip.

The tap identifies exactly one matching Karabiner virtual pointing service by
product, vendor/product IDs and usage, then checks each pointer event's HID
sender ID. Anonymous kernel button events instead require an exact match to a
read-only HID button observation: original timestamp, button number and direction.
Only the selected virtual device's registry ID is eligible. Multiple object
references to that same ID are aliases; different observed sources sharing one
key are ambiguous and pass unchanged. The 64-record matcher consumes each match
once, evicts whole records and clears on configuration/device lifecycle changes.
It never guesses from temporal proximity or reattributes nonzero-sender or
process-generated events. On the tested macOS, HID-head button timestamps are
raw Mach ticks matching IOHIDValue; session timestamps have already changed.
The helper waits for observed input before declaring readiness and rechecks
the service identity every 0.5 seconds. Other senders pass through; modifier
changes update session context. Accessibility permission and private source APIs
are required. Missing/ambiguous devices, a changed service or a disabled tap
prevent readiness or fail enhancements. An unmatched individual event passes
unchanged rather than matching an arbitrary mouse.
This identifies the virtual service, not individual physical mice behind another
utility sharing that same service; avoid transforming the same output elsewhere.

### Input provenance review — not yet implemented

Physical drag acceptance exposed an incomplete contract: a recognized press can
enter the recognizer while anonymous motion passes unchanged. On release, the
recognizer interprets the missing motion as no motion and emits a click. The
single `observed_sender` readiness flag also lets one identified event stand in
for every input family. Action tests with a supplied sender bypass this failure.

The replacement contract must cover an interaction, not just isolated events:

- One attribution module owns buttons, ordinary movement, all three dragged
  event types, vertical/horizontal wheel and lifecycle resets. Its result
  distinguishes target, other and unresolved input, with an evidence/reason
  field; a numeric zero must not erase those distinctions. A supplied nonzero
  sender remains authoritative. Unresolved or other-device input passes through
  and cannot advance TAIDU recognition.
- A positively established failure in the target input path cancels affected
  recognition before a timer or release can select another action. Cancellation
  discards pending clicks/holds and cancels continuous output; it does not invent
  a release, finish a gesture or release another source's native hold. An unknown
  global event alone is not evidence of target-path failure and cannot cancel
  the target interaction.
- Configuration activation, transport readiness and evidence for each input
  family are different facts. Status must not imply that buttons, motion and
  wheel all work because one event was identified. Lack of observation is
  unverified, not success or failure. This must not become a manual calibration
  requirement at every startup.

Exact HID/CG timestamp correlation is a candidate implementation, not a general
proof of identity or completeness. The current draft motion cache handles
duplicates, observed conflicts and replay, but cannot establish callback order,
late cross-device collisions, coalescing or one-to-one correspondence. Relative
X/Y evidence must never authorize a wheel event. Nor does each raw HID axis value
necessarily require a distinct CG event; absence cannot be diagnosed using an
arbitrary timeout or a global unknown-event count.

Retain macOS-processed pointer units for MMF behavior. Moving recognition directly
to raw USB would establish source identity but change gesture distance and DPI
behavior. A device-scoped, system-accelerated HID stream is a research candidate,
not an available implementation. Before choosing it, a bounded read-only probe
must establish service identity, available units, ordering and permissions on
the supported macOS. Wheel replacement additionally needs a way to suppress
only the corresponding original wheel event. Do not add another driver or
deploy the draft matcher merely to avoid resolving this evidence gap.

Acceptance must exercise the actual input callback for each family, including
direct, missing, foreign, ambiguous, replayed and synthetic identities; pending
click/hold, active drag and lifecycle cancellation; and unrelated-mouse activity
during a target hold. Pure tests can guarantee classification and cancellation
given evidence. They cannot establish the OS's delivery contract. An unsupported
path must remain explicitly unavailable or unverified rather than being reported
as working. This review does not claim that the draft has closed that gap.

Both control channels use bounded local Unix sockets with peer-UID checks. Only the
current console user may configure the root receiver. A configuration is parsed
and validated before it becomes pending. At button idle the receiver prepares a
switch; the helper finishes its gesture/momentum, acknowledges readiness, and
the receiver commits with all buttons released. Status exposes pending and
active revisions. The helper saves only an activated configuration.

Native button mappings resolve directly from physical sources; they do not
recursively transform another mapping's output. Multiple sources holding one
target keep that target pressed until every source releases. Helper loss
preserves native mappings and their HID holds for the same user; inputs already
consumed by a gesture remain suppressed until physical release. A remap source
with no matching consuming rule can instead be rewritten by the tap to its
ordinary down/up and drag; this fallback is not a native HID hold. Orderly tap
shutdown releases rewritten fallback targets where no native hold remains.
An abrupt helper/tap failure cannot reconstruct every withheld click or guarantee
that every rewritten application hold receives its release. Changing console
users clears the previous user's policy for new presses while preserving the
release of already-held native targets.

The CLI asks the helper to check/request its own Accessibility permission;
permission granted to a terminal does not prove the helper can post events.
Missing permission or an action/tap failure stops enhancements while native input
continues where possible. Regranting permission recovers a permission failure;
other action failures require a configuration retry. Private macOS gesture APIs
still require application acceptance, independent of successful IPC delivery.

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

The project is unreleased. Receiver/session protocol and installation receipt
readers accept only the current format; update both executables together.
Current source behavior and physical acceptance are separate: see
[validation](validation.md) for the installed build and pending gesture/scroll tests.

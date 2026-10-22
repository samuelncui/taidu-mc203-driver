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
                   ↳ selected pre-split frames → authenticated session socket
                                              → button/gesture recognition
                                              → macOS desktop / gesture events
                → bounded movement splitting → official Karabiner daemon
                → official VirtualHIDDevice driver → macOS HID
                → source-scoped CGHID tap → marker/wheel handling → applications

Receiver ↔ authenticated local session helper: configuration, readiness, status
Receiver → authenticated local session helper: selected complete input frames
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
middle/rear/front sources on fixed HID buttons 6/7/8, preserving them with motion
and wheel in the virtual-HID stream. Ordinary pointer input requires no helper
round trip. The existing authenticated socket also carries selected complete
receiver frames to the session: the first active baseline, button changes, and
X/Y while a remap marker is held in receiver mode. System-pointer mode sends
only baseline/button changes. Unchanged ordinary movement, wheel and native
button dragging add no messages. Sends are one-way and nonblocking; native
output never waits for a helper acknowledgement.

### Input provenance and interaction cancellation

The receiver already owns the exact physical USB source. After validating and
mapping its eight-byte frame, it sends those same bytes to the session before
native output splits X/Y into signed-byte fragments. This preserves signed
16-bit raw movement and the complete button state. The session accepts input
only from its UID-0-authenticated receiver connection, after configuration
activation and outside a prepare barrier. Its user-facing CLI socket cannot
inject input. The decoder requires eight bytes and a zero reserved second byte;
HID markers 6/7/8 become physical middle/rear/front in the recognizer.

**Each motion mode has one recognition ordering owner.**
In the default receiver mode, receiver frames own button/gesture recognition.
Each report supplies marker state and X/Y together. Report order determines
press, motion and release; CG movement cannot add distance, release a button or
turn missing movement into a click. No one-to-one HID/CG motion relation is
assumed. A malformed report, stream error, changed/removed target or disabled
tap stops enhancements and orderly shutdown cancels an active gesture once.
Other mice never enter the receiver's captured USB stream. Channel failure or
queue exhaustion disables new remap output; a still-held consumed source stays
suppressed until release, and existing native holds retain their release path.

Gesture distance uses raw counts, with `gestures.activation_counts` and
`gestures.full_swipe_counts`. It depends on DPI and is independent of macOS
pointer acceleration; this is an explicitly accepted departure from MMF 2.2.5's
active pointer-unit path.

The optional `system_pointer` mode instead recognizes source-verified CG marker
press/releases and global CG deltas in that same event stream. Movement is
accepted only while a TAIDU remapped marker is held, allowing another mouse or
trackpad to contribute to an eligible gesture. Foreign button/wheel events keep
their source gates; foreign/unknown movement events themselves remain unchanged.
Raw receiver frames authorize physical marker edges and track native idle state;
raw X/Y never enters this recognizer. A CG marker arriving first blocks later
CG recognition snapshots until its physical edge arrives. Snapshots retain
callback time/order, and tick cannot advance past blocked input. Pending raw/CG
edges prevent configuration switching. Forced marker releases have no physical
edge and cannot complete actions before shutdown cancels recognition. Session
cancels input before sending Context0; disconnect also stops input. Pixel
activation defaults to strict >7; continuous output uses
MMF's Spaces factor / (main-screen width +63), multiplied once by configurable
`pointer_scale` (default0.95). Display dimensions are sampled at activation.

Native pointer motion and the existing wheel path are
unchanged. Keyboard modifiers bootstrap from current flags when the tap opens;
subsequent changes use delivered `flagsChanged` events on the same session loop.
Report and display callbacks never resample global keyboard state. This does
not claim a universal ordering contract between separate keyboard/mouse queues.

The session independently selects exactly one Karabiner VirtualHIDPointing 1.8.0
device/service by product, vendor/product IDs and usage, deduplicating registry
aliases. Its nonexclusive HID value observer and CGHID tap hide private markers, deliver unclaimed
native fallback holds, and selectively replace wheel input. A direct nonzero
HID sender is authoritative. Anonymous kernel buttons require an exact
HID timestamp/button/direction match to the selected registry ID. The matcher
keeps separate bounded button/axis evidence, rejects consumed aliases and never
uses nearest-time or held-window attribution. Foreign/synthetic events cannot
consume a pending target button record. Other, ambiguous and unmatched CG
input passes unchanged. Wheel transformation requires its own direct sender;
X/Y evidence never authorizes a wheel.

A native CG edge may pass before its HID identity callback. The matcher retains
that exact native key as consumed history, distinguishing missing identity from
conflicting identities. Late target identity updates native hold bookkeeping in
CG delivery order without reposting the event or authorizing a later CG alias.
Older HID aliases cannot undo newer native transitions. Private remap markers
still require positive identity before consumption; losing genuinely pending
target evidence still stops enhancements and balances owned output.

In receiver mode, a report decides whether each private button transition represents an unclaimed
native fallback. Up to 64 such decisions and 64 positively attributed CG marker
copies can wait for their counterpart in either callback order. The bridge pairs
transitions by physical button and direction, preserving each button's sequence;
it does not compare receiver and virtual-HID timestamps. Matching copies
preserve original fields, are rewritten to their physical button and posted at
the session tap only when a fallback transition changes the delivered hold.
Consumed transitions stay private. Overflow fails explicitly; pending releases
are never evicted silently. Shutdown releases only delivered fallback holds not
also held by this virtual device's native input, then drops queued copies.
This small bridge concerns button transitions, not gesture distance or motion.
System mode decides fallback from the raw-authorized CG transition, without a
second recognition edge. If recognition is blocked, target native buttons 2–4
queue in that same CG order to preserve the native/fallback union. Left/right
and foreign buttons stay immediate. Stop/error drains queued native output
before balancing fallback holds; pending remap actions are cancelled.
An anonymous same-button native edge cannot overtake retained native output:
the owned queue is drained and recognition cancelled before that edge passes.

Outside the explicit system-mode held interval, CG motion is used only for
fallback drag-type repair. Anonymous motion must have
both exact target evidence and the noncoalesced flag; a matching timestamp alone
cannot establish the source of every contribution to a coalesced delta.
Unattributed motion is left untouched. Native passthrough/button modes retain
real HID holds; fallback drags through an unattributed system event are not a
substitute for those native modes.

Status separates configuration activation from buttons, movement, dragged input
and both wheel axes. Button/motion observations come from the selected recognition
stream; system-mode motion observations include the accepted global input.
Wheel observations come from attributed CG input. Observed input is not
a guarantee of future complete delivery. Diagnostics report actual stream or
routing faults. Readiness needs permission, live observers/tap and a unique target,
not manual movement. Service identity is rechecked every 0.5 seconds. CG routing
cannot distinguish another utility writing to that same virtual service;
avoid simultaneously transforming its output elsewhere.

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

The session checks permission when enabling configuration and in its existing
half-second readiness poll, so unavailable enhancements stop consuming input.
Effects attempt output without permission prechecks; macOS enforces posting.
Input updates, display callbacks, cancellation and delayed completion neither
query TCC nor read a permission snapshot. Explicit capability queries still
report permission. Reapplying configuration or reconnecting invalidates cached
capability results, including a failure for the same YAML revision.

Installed session apps use a persistent certificate and a designated requirement
that pins both `org.mc203se.input` and the leaf certificate. Local signing setup
keeps the private key in the user's Keychain; only its public fingerprint and
keychain path are saved in an ignored Make profile. Code-signing trust is scoped
to that user's certificate and policy. No system/TLS trust or TCC grant is added.
Apple describes designated requirements as the identity that updates must satisfy
in [TN2206](https://developer.apple.com/library/archive/technotes/tn2206/).

Offline CI may use ad-hoc signing, but installation refuses it. Before modifying
services/files, the installer verifies the candidate's strict certificate pin and
requires it to satisfy the installed app's complete requirement. It repeats the
check after staging and compares both identity and code hash before replacement.
Signing configuration is checked on every bundle build, and a signing failure
invalidates the output instead of reusing a stale package or falling back.
App and receiver copies are staged before writing a fresh installation receipt.
Ordinary staging/publication failures clean owned temporary files and preserve
the previous app, allowing a normal retry without weakening signing checks.

`--allow-signing-change` explicitly authorizes one identity migration; it cannot
allow an ad-hoc candidate or bypass signature validation. A receipt without the
original app fails closed. This migration needs one manual Accessibility grant;
normal upgrades keep the identity. Install/setup never edit or reset TCC data.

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
The receiver alone gates initial held physical buttons; the backend converts
valid frames immediately. Backend close alone owns the final release report.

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
[validation](validation.md) for the installed build and remaining acceptance.

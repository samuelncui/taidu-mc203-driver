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
key are ambiguous and pass unchanged. Movement and dragged events use a separate
exact-timestamp key backed by relative X/Y observations; wheel events still
require a direct sender and cannot borrow axis evidence. The matcher keeps
separate 64-record button and axis caches, so movement cannot evict a pending
button release. It consumes each match once, retains consumed records to reject
replay, evicts whole keys and clears on configuration/device lifecycle changes.
Directly identified CG buttons are remembered as consumed even before their HID
aliases arrive. Losing an unconsumed target button record fails enhancements
explicitly; orderly shutdown balances only the helper's delivered fallback holds.
It never guesses from temporal proximity or reattributes nonzero-sender or
process-generated events. On the tested macOS, HID-head button timestamps are
raw Mach ticks matching IOHIDValue; session timestamps have already changed.
The helper requires a live tap, permission and one matching virtual service for
readiness; it does not require manual movement at startup. It rechecks service
identity every 0.5 seconds. Other senders pass through; modifier
changes update session context. Accessibility permission and private source APIs
are required. Missing/ambiguous devices, a changed service or a disabled tap
prevent readiness or fail enhancements. An unmatched individual event passes
unchanged rather than matching an arbitrary mouse.
This identifies the virtual service, not individual physical mice behind another
utility sharing that same service; avoid transforming the same output elsewhere.

### Input provenance and interaction cancellation

Physical drag acceptance exposed an incomplete contract: a recognized press can
enter the recognizer while anonymous motion passes unchanged. On release, the
recognizer interprets the missing motion as no motion and emits a click. The
single `observed_sender` readiness flag also lets one identified event stand in
for every input family. Action tests with a supplied sender bypass this failure.

The input callback now owns attribution and recognition; there is no public
entry accepting a pretrusted sender. Classification distinguishes target, other
and unknown input, retaining exact-match conflict evidence. A direct nonzero
sender is authoritative. Unknown and foreign events pass unchanged and cannot
advance target recognition. Callback tests use this same boundary.

Status separates configuration activation from five input observations:
buttons, ordinary movement, dragged movement, vertical wheel and horizontal
wheel. Each starts `unobserved`; target input makes its family `observed`, while
a detected conflict or motion gap makes it `fault` until configuration resets.
`input_diagnostic` explains a detected failure. One observed button cannot
certify motion or wheel delivery.

During a held remap-source button, a bounded continuity ledger records nonzero
target HID movement and exact attributed CG confirmations, accepting either
arrival order. Before an action, timer decision or final release, already
observed movement without confirmation cancels recognition. Final release retires
only timestamps through that release; already-buffered later observations and
confirmations belong to future presses. Evicted pending evidence is retained as
a bounded timestamp interval, including loss before a CG press arrives. Only
intersecting interaction decisions are cancelled; gaps within that interval can
be conservatively rejected. Released timestamps cannot return through late HID
aliases. Gesture distances still use macOS-processed deltas; raw HID counts are
only evidence.

Cancellation discards pending clicks, holds and directions, and cancels an
actually started continuous output exactly once. It preserves already delivered
native/fallback holds and their physical releases. A target-involved identity
conflict on an owned button fails enhancements explicitly, allowing orderly
shutdown to balance fallback holds instead of leaving a stuck press. An unknown
global event without target evidence cannot cancel a target interaction.

These guarantees cover evidence already received by the callback. They do not
establish macOS callback ordering, one-to-one delivery or the impossibility of a
later cross-device collision. Coalescing may conservatively cancel valid motion;
late evidence arriving after an action cannot undo that action. The matcher is
therefore not a general proof of complete input. There is no arbitrary timeout
or global unknown-event count used to assign other mice's events to TAIDU.

Retain macOS-processed pointer units for MMF behavior. Moving recognition directly
to raw USB would establish source identity but change gesture distance and DPI
behavior. A device-scoped, system-accelerated HID stream is a research candidate,
not a qualified implementation. The bounded read-only `hid-stream-probe` saw
service callbacks but no positive target movement control while the receiver
was unavailable; this does not establish accelerated units or permission to
receive them. Wheel replacement additionally needs a way to suppress only the
corresponding original wheel event. No extra driver is installed for this probe.

Automated callback checks cover direct, missing, foreign, ambiguous, replayed
and synthetic identities; delayed click/hold, active drag and lifecycle
cancellation; and unrelated-mouse activity during a target hold. They guarantee
classification and cancellation given evidence, not the OS's delivery contract.
This source change is not installed or physically accepted. Timestamp ordering,
coalescing and usable continuous gestures remain an explicit acceptance gate.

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

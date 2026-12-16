# Validation and remaining acceptance

The project is unreleased. Through 0.2.21 the adapter also ran a per-user session helper for gestures, button remapping and smooth scrolling. On 2026-12-04, under 0.2.21 with a forwarding-only policy, the user confirmed that Mac Mouse Fix 2.2.6 with [one extra device match](design.md#gestures-and-scrolling) handles the side-button gestures, and the helper was removed on 2026-12-05. Revision `2b2f597` was installed on 2026-12-05 on macOS 27.2.1 with the receiver unplugged, after removing 0.2.21 with its own uninstaller; installed bytes matched the tested build and status reported `waiting-for-receiver`. On 2026-12-07 a hot-plug was acquired on the early path 11 ms after publication (`lateCapture=0 nativeKept=0`), output was ready 1.1 s later, and the user confirmed the mouse works. Gestures over longer use are not yet accepted. Older records below mention Accessibility, signing identity, YAML policy and gesture checks; those belong to the removed helper and stay only where they describe the receiver. Builds are no longer numbered; new records cite the source revision.

The latest physical acceptance of the receiver path is 0.2.21 / build 23 on macOS 27.2.1. It requires only interface 0 when native HID has taken the others and wakes on interface publication. 0.2.16 stalled for 10 s on a macOS 27.2.1 hot-plug where native HID held interface 1 while the receiver held interface 0; a second insertion lost all interfaces and needed a replug. On 2026-12-02 one hot-plug under 0.2.17 acquired all three interfaces early (`nativeKept=0`) and the user confirmed movement and both main buttons. The interface-0-only path, sleep and boot insertion on macOS 27 remain unaccepted.

## Repeatable evidence

`make -j4 check` builds with warnings as errors and runs the maintained C++/Objective-C++ and Python suites, Clang analysis, shell syntax and plist checks. It does not open the receiver, install services or post input. The gate covers report splitting and transport bounds, the production owner loop with inert USB, registry, power and output, and inert installer rollback fixtures.

Physical acceptance on this MC203SE in 2.4 GHz mode covers ordinary five-button input, hold/drag, double-click and wheel. Extended use remains unverified.

On 2026-12-03 a 7.6 h forwarding interval under 0.2.19 (3.66 million reports) logged `maxEnqueueUs=36574` and `pendingHighWater=35` while every input-path thread of the receiver and session ran at priority 31. A second interval on 2026-12-04 (8.8 h, 2.63 million reports) logged `maxEnqueueUs=61661` and `pendingHighWater=26`. 0.2.20, installed 2026-12-04, raised only the two main threads to 37 (`ps -M`); the transport's library threads stayed at 31. A throwaway `Interactive` launchd job had appeared to show inheritance, but only because the creating thread was joining the new one; the same kind of job confirmed that a precedence of +6 moves an unjoined `std::thread` from 31 to 37, leaves dispatch worker threads unchanged, and that `Nice -10` changes nothing. When idle under 0.2.20, each of the two processes polled at 120 Hz (about 1% of a core and 680 context switches per second each, sampled 2026-12-04). 0.2.21, installed 2026-12-04, raises the library threads and slows both idle loops: `ps -M` showed the receiver's main thread, both transport threads and the session's main thread at 37, and the quietest 2 s window had 78 (receiver) and 63 (session) context switches per second at 0.0% CPU. Dispatch worker threads that hand USB completions and socket events to the main queue still alternate between 31 and 37. Status reported `forwarding` with active enhancements after reinsertion; gestures under 0.2.21 and its effect on stalls under load are not yet accepted.

On 2026-12-05, after about 15 h in `waiting-for-receiver` under 0.2.21 (receiver unplugged), two 10 s samples showed the receiver at 0.3–0.4% of a core with about 68 context switches per second, the session helper at 0.4% with about 60, and the Karabiner daemon at 0.2%. In the same state under revision `2b2f597`, three 10 s samples showed the receiver at 0.0% with about 5 context switches per second and 3 threads, the Karabiner daemon at 0.0%, no session helper and no virtual pointing device.

On 2026-12-07 under revision `2b2f597` (M3 Pro, load average about 5), a throwaway read-only observer of the virtual mouse's report timestamps ran for 120 s of ordinary use beside per-second `top` samples. The mouse reports at 1000 Hz (full-speed endpoint, median gap 1.01 ms, peak 799 reports per second). Per-second CPU followed the report count (r = 0.91): about 281 µs of CPU per report in the receiver, 204 µs in the Karabiner daemon and 261 µs in its driver extension. The busiest second cost 26%, 20% and 25% of a core; the 120 s averaged 3.6%, 2.7% and 3.2%. In a 90 s window the receiver spent 43% of its CPU on the main thread (USB), 46% on the two transport threads and 11% on dispatch workers, with about 12 context switches per report; those workers still alternate between priority 31 and 37. With the mouse connected but still, the receiver used about 0.1% with 59 context switches per second. Four gaps of 4–7 ms were followed by back-to-back delivery (a stall after the USB read); no gap above 8 ms occurred during fast movement. Replaying the captured timing with at most one movement forward per 4 ms would forward 33% of the reports (57% at 2 ms, 18% at 8 ms). The raw capture was deleted.

On 2026-12-16 the same observer measured about 125 Hz instead: 60 s through an HID Remapper board (which declares 1 ms polling to the Mac and polls the receiver every 1 ms) and 30 s of fast movement with the receiver connected directly under revision `2b2f597`. Both paths had report gaps clustered at 7–8 ms and 10 ms, so the board added no visible irregularity; the receiver itself was reporting more slowly than on 2026-12-07. After the user charged the mouse, a further 30 s direct measurement still showed about 128 Hz with the same gap clusters, so battery state is an unlikely cause. Reading the configuration through the vendor channel (the official web configurator's read command) returned 1000 Hz on seven reads, so the stored setting was not the cause. After the user switched the mouse off and on, the receiver reported at 1000 Hz again: 15,000 reports in 15 s with 1 ms gaps when connected directly, and 13,946 reports in 15 s through the HID Remapper board, 99% of them 1 ms apart. The mouse had evidently stopped applying its stored rate until it was restarted. Raw captures were deleted.

Also on 2026-12-16 the user chose the HID Remapper board over this adapter and the adapter was removed with its own uninstaller: both launchd jobs, the binary and the receipt are gone. The same day the official Karabiner driver package was removed with its own uninstall scripts (extension deactivation completes at the next restart), and the patched Mac Mouse Fix was replaced by the official notarized 2.2.6, the latest free release, with its configuration preserved; the board reports a USB mouse, which the official matching accepts.

## Receiver interruption and reacquisition in 0.2.10

A later 0.2.9 failure on 2026-10-23 affected basic buttons as well as gestures.
The receiver logged `kIOReturnNotResponding` and stopped. On the next device
arrival it observed all three native HID bindings before acquiring any interface;
the replacement process then waited for a fresh insertion. Accessibility and the
saved policy remained valid. The user subsequently confirmed unplugging a dock,
receiver or connection cable before the failure, consistent with the recorded USB
interruption; the exact connector was not identified. The observed recovery defect
is losing acquisition to native HID on reconnection. No sleep/wake transition was
found in the relevant power log.

0.2.10 / build 12 uses `kIOFirstPublishNotification` instead of first-match. The
SDK defines first-match as occurring after driver probing/start, which was too
late in this incident. Publication notification is earlier; it is not a guarantee
that user-space acquisition always wins. All existing identity, descriptor,
configuration and three-interface ownership checks remain required. Late takeover,
automatic reset and firmware changes remain outside this fix.

A failed read now stops the run loop and lets the owner close the backend after
the completion returns. It no longer synchronously waits for backend IPC inside
the USB completion. Owner cleanup still performs best-effort release and draining.
The maintained fake-pipe regression failed against the old callback and passed
after this change; it also checks cancellation without rearming. It exercises
production completion handling with inert USB/backend boundaries, not real USB
reconnection or main-queue scheduling. Independent review found no functional
blocker; two comments were narrowed to match those boundaries.

The final `make -j4 check` passed, including maintained tests, static analysis,
packaging and signing fixtures; the optional native Keychain smoke was skipped.
0.2.10 was installed from verified temporary staging, and installed artifact bytes
matched the tested candidate. The existing signing identity, Accessibility grant
and configuration were preserved. The deferred fresh-insertion check subsequently
failed before interface acquisition with `receiver-not-unique-or-notification-failed`.
0.2.10 therefore did not pass physical reconnection acceptance; see the correction
below.

## Publication-phase discovery in 0.2.11

0.2.10 changed arrival notifications to first-publication but kept
`IOServiceGetMatchingServices` for uniqueness. Apple XNU's `IOService.cpp`
implements that query with `kIOServiceMatchedState`, after driver probing/start;
first-publication can already have delivered the candidate. The old check could
therefore reject a real candidate as zero devices. The recorded hardware failure
combines several conditions and does not identify which one fired; the missing
scalar diagnostics are now recorded at acquisition.

0.2.11 / build 13 counts the initial snapshot of an unscheduled first-publication
notifier, including during ownership checks. It requires the selected object to
be present in that same snapshot. Every object, iterator and temporary port is
released; no extra callback is scheduled. Missing candidates, multiple devices,
invalid/missing iterators and query failures still prevent forwarding. All USB
ownership/descriptor checks and the no-late-takeover boundary remain in force.

The new production-helper regression failed against the old query and passes
with publication discovery. Fake IOKit cases cover early and completed matching,
a second receiver in either phase, equivalent object handles, absent candidate,
empty snapshots, allocation/query/iterator errors and teardown. Independent review
found the API-specific null-iterator distinction; it was fixed before the final
`make -j4 check`, which passed. The optional native Keychain smoke remains skipped.

A one-time native read-only sample of 100 calls per method on this Mac measured
old/new query means of 15.567/17.316 microseconds and maxima of 37.750/40.334
microseconds. This measures registry enumeration only, on a stable connected
device, not hotplug timing or input latency. Discovery runs in ownership polling,
not once per USB input report. The installed 0.2.11 artifact matched the tested
candidate, retained the signing identity, Accessibility grant and saved policy,
and its temporary installer copy was removed. One fresh 2.4 GHz insertion then
reported one valid published candidate, all three interfaces acquired, no native
HID binding and forwarding without error. Button, movement and wheel observations
were present. The user then confirmed basic input, rear-side Mission Control click
and continuous dragging all worked. Final status remained forwarding with active
enhancements, unchanged configuration and no error. This validates one real
reconnection and the resulting application behavior; repeated hotplug and
sleep/wake reliability remain unverified.

## Persistent receiver and automatic recovery in 0.2.13

On 2026-10-26, 0.2.12 received a real reconnection but observed native HID on
all three interfaces before its own opens. The explicit HID-bound rejection
exited, and the replacement process ignored the already-connected device. Earlier
that day, sleep and daemon disconnections also ended otherwise idle receivers.
These are confirmed application exit paths, not evidence of a permission fault.

The revised runtime keeps notification ownership alive across unplug, sleep and
output failures. It attempts existing receivers, removes global receiver-count,
revision/descriptor-snapshot and recurring registry ownership gates, and waits
for interface availability without the former 100 ms deadline. It tries actual
interface ownership; on failure it uses a parent DeviceCapture and configuration
1 without native interface matching. This standard USB operation changes volatile
configuration only; no firmware or saved button mapping is written. Its success
does not prove recovery of already-suppressed primary-button reports.

A lost backend is recreated independently while valid USB handles stay open.
Output reset releases/cancels old state and never replays disconnected input.
Malformed reports are skipped; USB timeout, halted pipe and invalid handles are
retried, cleared or reopened as appropriate. There is no process exit for these
conditions, logging failure, or loss of enhancement readiness. Necessary API
success and report-decode boundaries remain; output queues remain bounded.
Session errors cancel the current interval and retry readiness on normal polls.
Pending handshakes discard obsolete acknowledgments and resume through the
existing idle/commit exchange. Dynamic capability failures are rechecked at the
existing half-second interval. The separately excluded anonymous-marker source
logic is unchanged.

Automated tests exercise production Capture/Reader/notification/run-loop logic
with inert USB, registry, power, backend and helper objects: existing/native-bound
receivers, delayed resources, bad frames, enqueue/read failures, endpoint clear,
backend replacement without USB destruction, sleep/wake and old/new receiver
replacement with later button delivery. Session regressions cover automatic
recovery from action/tap/identity errors and failed pending updates. A recovery
assertion failed against the old session latch. Backend tests cover unsuccessful
initial pointing creation followed by a later successful initialization. These
checks do not replace hardware recovery validation.

The final `make -j4 check` passed on 2026-10-26, including production owner-loop
fixtures, session/backend suites, static analysis and packaging/signing checks;
the optional native Keychain smoke remains skipped. Installed 0.2.13 / build 15
matched the tested artifacts and preserved the existing signing identity, TCC
grant and YAML. Without user reinsertion, runtime captured the already-bound
receiver (`priorHidMask=7`), configured value 1 without interface matching,
acquired all interfaces and entered forwarding. The user clarified that buttons
only recovered after a physical reinsertion. Logs confirm the same process then
handled removal, waiting and early acquisition (`lateCapture=0`) and returned to
forwarding without exiting. Basic buttons, wheel and rear-side click/drag were
accepted after that reinsertion. Thus the persistent process passes this one
reconnection, but late Capture/configuration alone failed to restore button use.
Installer staging was removed.

## Acquisition after repeated sleep in 0.2.14

On 2026-10-27 the user reported unplug, sleep, use, sleep and reinsert, after which
even movement failed. The existing 0.2.13 process had received wake and arrival,
captured the parent and selected configuration 1, but remained in acquiring.
The live registry showed our client owning interface 0 and a kernel
`IOUSBHostHIDDevice` owning interface 1. A kernel log explicitly rejected opening
interface 1 because that driver already had exclusive access. Parent capture
and a successful configure call did not suffice in this occurrence.

A one-shot separate-process interface-1 DeviceSeize probe was rejected. Since
another process held parent capture, this does not establish how a seize request
from the owning process would behave. No input was read or posted by that probe.
A proposed stale-interface explanation was not established by this incident.

The fix explicitly unconfigures (value 0) before selecting configuration 1 with
native interface matching disabled. If the second step fails, retry only value 1;
once successful, ordinary polls never repeat either step. An interface-open
failure now logs its number and error code on change. The fixture models an
owner remaining on a same-value configuration call, which made the old code fail
and the fix pass; it is not proof of the private framework's exact internal cause.
The final `make -j4 check` passed, including the production owner-loop fixtures,
static analysis and packaging/signing tests. The optional native Keychain smoke
was skipped by the normal gate. Independent code review found no blocking issue.

Installed bytes matched the tested 0.2.14 candidate and retained signing identity,
Accessibility and active YAML. Live configuration 0→1 succeeded, all three
interfaces opened and movement recovered without reinsertion. The user confirmed
main buttons still failed. Following one physical reinsertion, the same process
reacquired via the early path and the user confirmed movement and left click.
Final status was forwarding/active with no error and no pending configuration.
No physical reproduction of the entire multi-sleep sequence was requested. The
seize probe and installation staging were removed. A process sampling attempt
was denied for insufficient root privileges and provided no diagnostic evidence.

## Work before release

1. **Forwarding-only build:** accept clicks, hold/drag, wheel and the Mac Mouse Fix gestures, watch for a gesture that falls back to a plain button 4/5 click, and compare `maxEnqueueUs` and `pendingHighWater` under load with the records above.
2. **Stability and lifecycle:** observe extended use, sleep/wake and login with an already-connected receiver. Check basic input, recovery/replug needs and stuck buttons. One same-process physical reconnection passed. Late Capture/configuration alone did not restore buttons; recovery without physical reinsertion remains unresolved.
3. **Release gate:** run remote CI and check the macOS/hardware targets proposed for release. Local checks do not certify remote CI, notarization or untested targets.

DPI-key remapping, wired adaptation and firmware repair are optional research, not current release requirements. The supported profile is 2.4 GHz; Bluetooth is outside it. See [device profile](device-profile.md) for the limits of the protocol and DPI evidence.

# Validation and remaining acceptance

The project is unreleased. The latest installed version is **0.2.21 / build 23** on macOS 27.2.1. On 2026-12-02 the user confirmed that the rear-side drag switches Spaces again with the macOS 27 Dock gesture format (0.2.17 moved the pointer but not the desktop). It requires only interface 0 when native HID has taken the others and wakes on interface publication. 0.2.16 stalled for 10 s on a macOS 27.2.1 hot-plug where native HID held interface 1 while the receiver held interface 0; a second insertion lost all interfaces and needed a replug. On 2026-12-02 one hot-plug under 0.2.17 acquired all three interfaces early (`nativeKept=0`) and the user confirmed movement and both main buttons. The interface-0-only path, sleep and boot insertion on macOS 27 remain unaccepted.

The shipped [default policy](../config/default.yaml) uses receiver motion, rear-side Back and front-side Forward. The user's tested active policy is separate: `system_pointer`, `pointer_scale: 0.95`, rear-side click Mission Control, rear-side drag Mission Control/Spaces, middle native passthrough and front-side Forward. Do not describe that active policy as the shipped default.

## Repeatable evidence

`make -j4 check` builds with warnings as errors and runs the maintained C++/Objective-C++ and Python suites, Clang analysis, shell syntax and plist checks. It does not open the receiver, install services, request permission or post input. The gate covered report splitting and transport bounds; configuration combinations and balanced native mappings; source attribution, raw/CG ordering and pending-edge cleanup; authenticated IPC, prepare/commit and recovery; MMF-derived scroll/effect output; and inert installer/signature rollback fixtures. The regressions for CG-first native history and installation publication failed before their respective fixes. The default gate skips the optional native Keychain signing smoke described in [development](development.md).

Physical acceptance on this MC203SE in 2.4 GHz mode covers ordinary five-button input, hold/drag, double-click, wheel, one native front/middle swap, representative enhanced scrolling and modifier behavior, representative desktop/navigation/media actions, and system-pointer continuous gestures in both axes. Rear-side gesture and click acceptance was repeated on 0.2.13 after physical reinsertion. Earlier action observations are reused where their implementation has not changed; they do not mean every trigger/action pair was physically tested. Event dispatch alone is not application behavior.

Responsiveness checks covered removal of synchronous tap-state polling from the input thread; a later read-only sample did not show that stack, and a short physical check felt normal. The source-attribution regression reproduces the former native CG-first/HID-late cache failure with 40 inert clicks and passes after the fix. Neither an inert regression nor the sample measures USB-to-application latency or proves every intermittent stall is gone. Extended use remains unverified.

On 2026-12-03 a 7.6 h forwarding interval under 0.2.19 (3.66 million reports) logged `maxEnqueueUs=36574` and `pendingHighWater=35` while every input-path thread of the receiver and session ran at priority 31. A second interval on 2026-12-04 (8.8 h, 2.63 million reports) logged `maxEnqueueUs=61661` and `pendingHighWater=26`. 0.2.20, installed 2026-12-04, raised only the two main threads to 37 (`ps -M`); the transport's library threads stayed at 31. A throwaway `Interactive` launchd job had appeared to show inheritance, but only because the creating thread was joining the new one; the same kind of job confirmed that a precedence of +6 moves an unjoined `std::thread` from 31 to 37, leaves dispatch worker threads unchanged, and that `Nice -10` changes nothing. When idle under 0.2.20, each of the two processes polled at 120 Hz (about 1% of a core and 680 context switches per second each, sampled 2026-12-04). 0.2.21, installed 2026-12-04, raises the library threads and slows both idle loops: `ps -M` showed the receiver's main thread, both transport threads and the session's main thread at 37, and the quietest 2 s window had 78 (receiver) and 63 (session) context switches per second at 0.0% CPU. Dispatch worker threads that hand USB completions and socket events to the main queue still alternate between 31 and 37. Status reported `forwarding` with active enhancements after reinsertion; gestures under 0.2.21 and its effect on stalls under load are not yet accepted.

`make benchmark` covers production service, local IPC and native report splitting into a fake sink. It excludes USB, the official daemon, CG processing and application delivery. Read-only probes in `tools/` can inspect bounded virtual-HID/button and gesture evidence; `live-action-probe` is opt-in and posts real output. Keep personal captures and raw input logs private. Diagnostic results should name the build, command, mode, input source and observable boundary.

## Virtual-device recovery in 0.2.9

On 2026-10-23, the 0.2.8 session remained running with Accessibility granted and
receiver forwarding, but reported `Virtual pointing button device was removed`.
A backend restart had recreated the virtual mouse; the session retained a
permanent action-failure latch while reproposing its saved configuration.
Restarting only the user helper restored active enhancements with the same
configuration and permission, without reinserting the receiver.

The 0.2.9 / build 11 fix treats selected-device/service loss as a lifecycle
boundary, cancels before withdrawing readiness, and reselects through the same
uniqueness checks. Foreign removal no longer discards in-flight target evidence.
Three regressions failed before their fixes: the session stayed unready after
replacement, foreign unplug lost an exact marker identity, and a successful
null iterator was passed to iterator APIs. Final `make -j4 check` passed on
2026-10-23, including pointer/session regressions, all maintained suites, static
analysis, packaging and signing fixtures. The optional native Keychain smoke
remains skipped by the default gate. Candidate signing identity continuity with
the installed app was separately verified.

The pointer tests use real recognition with inert registry/HID/CG boundaries;
the session tests use real polling/IPC and fake OS output. They cover receiver
reconnection, immediate replacement, cancellation, eight registry-result cases,
foreign input and stale evidence. They do not establish real USB-to-application
latency or exhaustive physical sleep/wake recovery.

The tested 0.2.9 artifact was installed on 2026-10-23 and its installed code
hash and certificate-pinned identity matched the candidate. The existing
Accessibility grant and active configuration were retained. After one receiver
reinsertion, status reported forwarding, active enhancements and no error; the
user confirmed basic input, rear-side Mission Control click and continuous
gestures in both axes with stop/hold behavior. Live device-removal fault injection
was not performed; automatic recovery is verified at the inert test boundary.
The temporary installer copy was removed after verification.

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

## Explicit retry after a failed configuration update

The whole-repository review of `573f836` reproduced an input/action failure while
a new configuration was pending: failure withdrew readiness, but apply rejected
every replacement before clearing that failure. The fix allows explicit retry
only for a failed update (or the already-supported initial configuration wait).
It validates first and reuses control-channel disconnect/reconnect to discard the
receiver's obsolete handshake. It does not restart USB capture or automatically
resume effects; normal release/idle and commit gates remain required.

The new Session/IPC regression failed on the previous implementation. It covers
input failure before prepare and action failure while awaiting effect idle, retry
of the same proposal or the old policy, rejection of a healthy concurrent update,
invalid retry preserving the failed proposal, and saving only after activation.
Session and receiver-service tests pass with inert OS output. The final full
`make -j4 check` passed on 2026-10-23, including static analysis and installation/
signing fixtures; the optional native Keychain smoke was skipped. The expected
failing regression's private fixture was removed. The separate anonymous-marker
release review finding is excluded by the user's explicit
decision and is unchanged.

The fix from `5a223ef` was packaged and installed as **0.2.12 / build 14** on
2026-10-23. Only version metadata changed after the full gate; packaging rebuilt,
plist validation and certificate continuity checks passed. Installed bytes matched
the candidate, and the saved policy and Accessibility grant were preserved. After
one fresh insertion, runtime showed all three interfaces held, no native HID
binding, forwarding, active enhancements and no error. Button, movement, drag
and wheel observations were present. The private installer staging and publication
backups were removed. No live action failure was injected; P2 recovery remains
verified by the automated Session/IPC regression. The prior 0.2.11 physical action
acceptance is reused for unchanged input/effect behavior.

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

## Documentation review

On 2026-10-23, separate new, empty-context agents reviewed the complete user and
developer reading paths. The user review covered both READMEs, all `docs/`
guides, every shipped YAML example and shared entrypoints/notices. The developer
review covered CONTRIBUTING, all `.agents/` documents, legal/provenance notices
and the reusable review skill, with implementation spot checks. Its signing
wording finding was corrected: identity continuity and publication hash checks
are different checks. The integrated review status was then updated here.

Documentation-only verification checked 116 local links/fragments, validated
14 complete YAML examples through the existing offline CLI, and syntax-checked
27 shell snippets without executing them. The shared `audience-doc-review` skill
passed structural validation and an isolated end-to-end trial with two fresh
reviewers. Documentation delivery is complete; the trial and these checks do
not replace runtime acceptance. That documentation-only update did not rerun
the full build gate or modify the installed services, permissions or active configuration.

## Work before release

1. **Stability and lifecycle:** observe extended use, sleep/wake, login with an already-connected receiver and display changes. Check basic input, effects, recovery/replug needs, stuck buttons and permission continuity. One same-process physical reconnection passed. Late Capture/configuration alone did not restore buttons; recovery without physical reinsertion remains unresolved.
2. **Orthogonal input acceptance:** on a selected button, check click multiplicity, hold/drag, one keyboard modifier, an ordered mouse chord, independently configured directions and cancellation. Verify intended output and absence of duplicate action, then restore the active policy. Check button and wheel isolation with another pointing device; held-interval global movement is the documented `system_pointer` exception.
3. **Release gate:** run remote CI and check the macOS/hardware targets proposed for release. Local checks do not certify remote CI, notarization or untested targets.

DPI-key remapping, wired adaptation and firmware repair are optional research, not current release requirements. The supported profile is 2.4 GHz; Bluetooth is outside it. See [device profile](device-profile.md) for the limits of the protocol and DPI evidence.

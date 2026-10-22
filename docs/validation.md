# Validation

The project is unreleased. Automated checks, API availability, USB completion
and daemon enqueue acknowledgement do not prove that an application received
usable mouse input. This record separates those boundaries.

## Current automated checks

On Apple silicon, macOS 26.6.2, `make -j4 check` passed on 2026-10-22:

- 43,261,083 report assertions and 562 backend assertions, including signed
  16-bit motion, signed 8-bit wheel/pan, exact physical button validation,
  internal source markers, balanced splitting and preserved displacement.
- Receiver topology/endpoint state, bounded queues, transport failures,
  all-or-nothing frame submission and cleanup.
- Strict current YAML, direct integer `pixels_per_step` values 20–80 (default
  40), repository examples, all 25 native button mappings and shared holds.
- A later focused run covered 387 supported button/trigger/action combinations,
  nine drag cancellations and 207 invalid combinations. The shipped gesture
  example emits exactly one `middle_click` on short release. These are automated
  recognition/configuration checks, not 387 desktop or hardware tests.
- Ordered receiver-frame recognition with real CG events, inert taps/devices
  and intercepted posting: exact source matching, marker ownership,
  native/fallback collisions, drag types and release. Anonymous CG routing
  covers foreign/synthetic input, conflicts, exact timestamps, aliases,
  consumed records and lifecycle cleanup. Actual session IPC checks enforce
  the UID-authenticated input boundary separately from the recognizer fixture.
- MMF 2.2.5 source-reference scroll traces at 60/120 Hz: integer buffer,
  acceleration, 90 ms linear phase, Euler friction, Command/Shift transitions,
  cancellation and application settings. Values between the upstream slider
  positions are also accepted; invalid arithmetic fails explicitly.
- Actual local IPC and session poll/configuration logic with fake output,
  permission and time; idle prepare/commit, disconnect and console-user changes.
- Intercepted macOS event construction: pixel fields written after line fields,
  zero wheel phases, balanced pinch, raw-count Dock gestures and symbolic
  hotkey restoration. Display callbacks are stubbed; session polls do not advance
  animation, and two display callbacks produce two frames without a main-loop
  wakeup. Tests never post desktop input or alter real hotkeys.
- 10 CLI and 23 packaging tests, warnings-as-errors builds, Clang analysis,
  shell syntax and plist validation. Packaging uses fake service commands.

The directional-action extension passed a new integrated `make -j4 check` on
2026-10-21. Focused cases cover all four directions, threshold/tie decisions,
one action on release, group-level modifier overrides, missing directions and
cancellation. Regressions first reproduced pending actions leaking after
another action consumed their button (immediate click, delayed release and
timer-fired hold); the fixes cancel once without a later action/end. CG/HID
fixtures verify unrelated input cannot select or release a direction. CLI and
real local IPC tests reject conflicting configurations while retaining native
input. These changes are built but not installed; directional physical
acceptance remains pending, and the installed hashes below are unchanged.

Checked directional build SHA-256 (strict app signature verification passed):

```text
receiver  7c35aa41a32dda8e209d57a9bf9d7c00d9cc030b1802bc573bcf05f184c7047d
session   93bfcc63055d539ccd8b483e67020a5a0625962e47d17c019c1eeebb674a2730
```

Selected arithmetic and macOS-event suites additionally passed
UndefinedBehaviorSanitizer and float-cast-overflow checks. Ordered modifier
regressions reject early global keyboard-state changes. Display add/remove and
observer/recreation failures use stubs; a bounded real-thread test verifies
callback shutdown without holding the scroll lock. Source-reference checks establish the implemented
arithmetic, not identical pointer acceleration or feel on real hardware. GitHub
CI is configured; no remote run has been accepted yet.

The final ordered-modifier/display lifecycle changes passed their optimized
event/preflight tests, Clang analysis and strict app signature verification after
the integrated gate. Both executables declare macOS 13.0 as the minimum; this is
build metadata, not runtime acceptance on that system. Current physical results
are recorded below; earlier-build results do not establish current acceptance.

## Receiver-owned gesture input (2026-10-22)

The 0.2.1 physical trial reacted but stalled and moved too slowly. Production
status reported `Target motion has no attributed system event; gesture cancelled`.
The timestamp ledger required one exact CG event per target motion observation;
that is not a guaranteed macOS delivery/coalescing contract. Increasing its
capacity would not establish the missing contract.

With user approval, gesture recognition now receives the receiver's mapped,
pre-split eight-byte frames over its existing authenticated connection. Ordinary
pointer/wheel output is unchanged. The obsolete continuity ledger and its
special cancellation API were removed. No direct complete-HID-report observer
prototype is retained or used as evidence; its probe lacked a valid movement
positive control. Raw-count activation defaults to 50, and full-swipe distance
to 1200; these are configurable project starting points, not measured MMF parity.

Current automated checks additionally establish:

- Exact signed-16 X/Y decoding, all byte-0 button combinations, and rejection
  of malformed frames without partially changing decoded state.
- Raw recognition does not need CG motion. A 1,000-report gesture survives
  absent, coalesced and foreign CG movement; only its ordered target release
  ends it. Direction selection, modifiers and hold arbitration remain separate.
- Both receiver/CG button callback orders, balanced native fallback, aliases,
  target/foreign axis bursts, both pending-marker queue limits and orderly
  cancellation. Foreign/synthetic movement cannot consume target identity.
- Real local IPC refuses raw input from the CLI, a wrong peer UID, or before
  activation. Prepare barriers pause raw output. EPIPE/queue exhaustion removes
  new private markers while preserving native holds and suppressing consumed
  physical sources until release.
- Strict YAML ranges and the 49/50/51 activation boundary; intercepted Dock
  output confirms that halving `full_swipe_counts` doubles the applied gain.
- ASan/UBSan passes for the receiver input service and pointer callback/queue
  suites; Clang analysis and the complete project gate passed. Native certificate
  signing smoke is not part of the default gate and remains the separately
  recorded signing check below.

Checked 0.2.2 build SHA-256; strict app signature verification passed with the
same certificate-pinned designated requirement as the installed 0.2.1:

```text
receiver  daa95bb9fb93727a006ac4a98f97fe278963e12da0ee9a2d8967b91314ac088d
session   efb87c210f80984578e687f8e6cbeccd9347b9e77498b3ffb15056dc8007731b
```

These exact artifacts were installed through the existing administrative
session. The new helper retained Accessibility permission without any user
toggle or TCC reset. After one requested reinsert in confirmed 2.4 GHz mode,
the receiver reached `forwarding`, with active enhancements and no runtime
error. This accepts the upgrade/startup boundary.

With temporary middle click/continuous-drag configuration
`f01dae172d7319de3f7d7fa46fb3a02917e9f66aef652f893a04a836a54e4bda`,
the user confirmed that the 0.2.2 gesture completed but was much too slow.
Status retained active input with no error or cancellation diagnostic. This
establishes a working receiver-driven gesture, not acceptable sensitivity.
A one-variable calibration reduced `full_swipe_counts` from 1200 to 300.
The user found the distance acceptable but the animation still did not follow
the hand: it continued on its own, horizontal transitions were too fast and
vertical transitions took about two seconds. This rejects that calibration as
a fix. Default native middle behavior was restored at revision
`9a7c37fca29a3a141dc7062b3ec8edc9a7587bcf63f1e41160450af6e0a2efa3`.
Read-only review of the complete implementation/test diff found no actionable
code defects. The architecture diagram was corrected to show the receiver
socket branch; real input delivery, drag feel and long-running behavior remain
separate acceptance boundaries.

## Permission-query bottleneck correction (0.2.3)

The old effects path called `CGPreflightPostEventAccess()` before every gesture
update, active tick and scrolling display callback. A separate native read-only
probe on this Mac measured a warmed median of 7.88 ms for the combined
Accessibility/posting check (256 calls; p95 9.56 ms). This probe is outside the
installed helper and is not an end-to-end measurement. The checked-in probe
repeated the result with a 9.44 ms median (p95 14.06 ms). It identifies a blocking
API in the production per-input call path: an 8 ms check alone cannot sustain
a 1 kHz input stream. The earlier process benchmark excluded effects, and the
event tests replaced the permission APIs, so neither detected the native cost.

The correction keeps system permission checks with the session's existing
half-second poll and supplies its atomic result to effects. High-rate updates,
display callbacks, cancellation and completion read that result; the OS still
enforces event-posting permission. Atomic state outlives the effects callbacks.
Native button forwarding, gesture phases/scaling and source isolation are unchanged.

Regressions exercise 1,000 continuous updates without system permission queries,
the scrolling display callback, cancellation after permission loss, and real
session polling/permission withdrawal. One intercepted-output sample constructed
the 1,000 Dock update pairs in 0.573 ms; this excludes real posting and desktop
animation and is not a latency claim. The read-only native API probe is repeatable:

```sh
make build/permission-cost-probe
./build/permission-cost-probe
```

`make -j4 check build/permission-cost-probe` passed, including Clang analysis,
the new permission-source regressions and all CLI/packaging/signing checks.
Read-only review found no additional actionable defects. Strict signature
verification passed; the checked 0.2.3 binaries have SHA-256:

```text
receiver  daa95bb9fb93727a006ac4a98f97fe278963e12da0ee9a2d8967b91314ac088d
session   b07078f3fe1f9a0acc8e5e6fe64cfad5dbdea9b87ec57a993bcbebc396048e35
```

The 0.2.3 candidate was superseded before deployment by the cleanup below.
The failed 0.2.2 result is not treated as fixed merely because the bottleneck
was removed.

## Whole-program cleanup (0.2.4)

The complete review found two functional defects and three redundant paths.
The effects permission callback/snapshot was also removed entirely: macOS
enforces output permission; updates, display frames and cancellation attempt
output without a permission precheck. Session readiness retains its existing
half-second check to stop consuming input when enhancements are unavailable.

- Reconnect and explicit reapply invalidate capability results, so the same
  YAML can recover when its printable shortcut becomes available in another
  keyboard layout. The new real-Session/local-IPC regression failed before the
  cache fix and passed after it; keyboard layout and output are stubbed.
- Installation stages app and receiver before committing a fresh receipt.
  Fake-OS tests run the actual installer and inject app-copy, receiver-copy and
  publication failures. They reproduce the old defects, then establish cleanup,
  previous-app preservation and successful retry without changing signing pins.
  Recovery covers ordinary failures, not power loss or SIGKILL.
- The recognizer returns only effects; unused pointer synthesis was deleted.
  Native mappings and shared target holds remain receiver-owned and tested.
- Only the receiver waits for initial physical button release. The backend
  converts held frames immediately, and its close owns the final zero report
  followed by termination. Existing physical startup-gating tests remain.

`make -j4 check build/input-path-benchmark && ./build/input-path-benchmark`
passed for the final source, including Clang analysis, 23 packaging tests,
9 signing-policy cases (the opt-in native Keychain case was skipped), and all
CLI, callback, recognizer and session checks. Read-only review of the complete
diff found no actionable defects. The intercepted effects test constructed
1,000 Dock update pairs in 0.422 ms with zero permission queries. The process
benchmark also passed report, displacement and ordered raw-byte checks; neither
measurement includes real application delivery or desktop animation.

Checked 0.2.4 build 6 SHA-256:

```text
receiver  2940a4db23fd6b349ff13797e2ee0ad3f8d84ec4a0ae48c3fd81d4a319c27634
session   686dc9120ca43a56b5bce54ff4bb875a5c7db4e0d0137903b90da5eea2dc62a6
```

These exact artifacts were installed through the existing administrative
session. Installed hashes and version matched; staged/previous app and receiver
temporary files were absent after success. The restarted helper reported
`accessibility: true` without a prompt, toggle or TCC reset. Default configuration
remained active; receiver status was `needs-replug`. Physical gesture acceptance
was subsequently attempted in confirmed 2.4 GHz mode. The first insertion
acquired all three interfaces and passed descriptor checks, then failed the
immediate `configurationOne` ownership check. The old diagnostic does not
distinguish an absent property from zero. A second insertion reached forwarding,
and the user confirmed ordinary clicks worked again.

At the unchanged temporary distance of 300 raw counts, the user reported that
vertical response improved but remained substantially worse than MMF, with
horizontal response too fast. This rejects 0.2.4 as acceptable hand-following.
The normal-middle configuration was restored after the trial.

A subsequent 120-second observer run saw target XY callbacks but no target
marker edges or either PID-filtered Dock event stream. The user's comparison
reply arrived after that run ended and native middle was restored: TAIDU had
no gesture response while the other MMF mouse worked normally. The TAIDU result
cannot be attributed to the active gesture implementation, and the empty Dock
streams cannot locate the remaining delay. That attempt is not acceptance or
latency evidence.

A subsequent bounded field-41 trial did receive target marker edges and all
637 primary/637 companion Dock events. It changed only the helper's source-PID
field to MMF's constant. The user reported no material vertical improvement.
Temporary interception was stopped and normal-middle configuration restored.
The callback trace showed final Changed arrivals roughly 724–738/564–577 ms
after the two vertical releases, and 291–301/204–219 ms after the horizontal
releases. Shift was absent throughout. Completion pairs were sometimes delivered
much closer together than their production spacing, so these are delivery or
observer gaps, not direct measurements of helper execution or Dock rendering.
The active temporary interceptor may also contribute; the exact queue is unknown.

## Startup timing and MMF edge alignment (0.2.5 candidate)

Initial configuration publication may now settle from absent/zero to one while
all three interfaces are held, within the original 100 ms acquisition budget.
Unsupported values are rejected, and strict ownership checks still run before
forwarding and during operation. The native run-loop regression first failed
under immediate-check behavior, then passed publication, remaining-budget,
timeout, unsupported value, signal, removal, invalidation and sleep cases.
This addresses the observed startup call path; physical timing remains unverified.

Pinned MMF 2.2.5 protocol facts also exposed three edge mismatches, now covered
with intercepted output: ignore perpendicular-only Changed updates, cancel an
Ended request when origin/last-delta signs differ including zero, and clear exit
velocity after cancellation before its duplicate. Explicit cancellation remains
stronger than upstream. A new regression failed before repair; all cases pass.
These fixes do not establish the cause of the user's remaining vertical delay.

The candidate also combines raw Dock movement per existing session tick rather
than posting an event pair for each raw report. All raw recognition is retained;
total displacement and last-raw-delta exit velocity are preserved. End flushes
pending movement before completion; cancel/new Begin discard stale movement;
unrelated actions retain output order. The new intercepted-output regression
failed before this change, then passed 1000-report batches, 125-poll replay,
zero-sum movement, release-within-batch, multiple gestures and cancellation.
This bounds output amplification without adding a timer or animation tail.
It remains a latency candidate requiring physical acceptance.

`make -j4 check build/gesture-trace` passed for this candidate. The optional
`gesture-trace` tool observes the unique virtual pointing device and one chosen
producer PID without input injection or permission prompts. It reports 10 ms
callback-arrival bins, phase counts and event fields; this is not USB-to-display
latency. Private capture logs and MMF preferences are not repository artifacts.
The unsuccessful source-PID override is not part of production source.

Read-only review caught an unmatched Cancel when a direct caller replaces an
unflushed gesture. Its regression failed before the published-Begin guard, then
passed. After that guard, the affected event/read-only tests, effect analyzer
and signed app build passed again; unchanged checks retain the full-gate result.

The 0.2.5 candidate at `cbf1f40` was installed through the reused administrative
session. Installed version and both hashes match below; the helper reported
`accessibility: true` with the unchanged certificate requirement, without a
permission prompt, toggle or TCC reset. The unchanged 300-count trial configuration
was used for the physical trial. A single replug acquired all three interfaces:
the configuration property was initially absent, then read back as one before
forwarding. The user reported that both vertical and horizontal gestures now
felt too fast, noticeably exceeding pointer movement, and requested about 95%
of pointer speed. This is not acceptance of MMF-like tracking. The callback
trace is incomplete: interrupting its `tee` pipeline stopped the log sink before
the deferred summary was written. It cannot establish measured latency or
event-count improvement. Both capture processes ended; normal-middle
configuration was restored and forwarding/permission verified. No source-PID
override was active in this trial.

Checked candidate SHA-256:

```text
receiver  cd477e18cefdd255d572920b24927413b3ce54db78bfd7d68b6d173db6c97426
session   875c6b4b38ed7d3957a0a63216844426fd852362e469953ebc9b15b5714bb3ad
```

Read-only review of the complete candidate diff found no actionable defects.

## System pointer input (0.2.6)

The user accepted global CG movement during a TAIDU gesture-button hold and
requested 0.95 of MMF's pointer-relative input. The new explicit
`gestures.motion_source: system_pointer` uses CG deltas, strict >7-pixel
activation, and Spaces / (main-screen width +63) normalization with one
`pointer_scale` multiplier. Receiver mode remains the default; native middle,
native pointer forwarding and source-isolated wheel transformation are unchanged.

Intercepted effect tests replace the process-local main-screen query with a
2000-point fixture. Both axes and gains0.5/0.95/1 produce the independently
expected offsets and completion velocities; raw full-swipe distance does not
change system-mode output. Callback tests exercise target marker buttons,
global held-interval movement, foreign-event preservation, raw-motion exclusion,
both release orders and fallback cancellation. Actual local IPC/fake sink tests
show1000 held system-mode motion frames still forwarded completely without1000
unneeded raw-motion messages. Baseline and button edges still reach the helper.

Review identified pending-CG configuration, forced-release and native/fallback
ordering boundaries. The Session readiness and native ordering regressions
failed before their fixes, then passed. New callback cases cover both edge
orders, queued native releases, overflow and raw-first identity conflicts.
Session cancels before Context0; cleanup preserves native output without
completing pending remap actions. Final read-only review found no further
actionable defects.

The final integrated `make -j4 check build/gesture-trace` passed on 2026-10-22.
The native-Keychain smoke test is skipped by that gate; separate strict app
signature/policy checks confirm the same certificate-pinned requirement as
the installed version. Checked 0.2.6 build8 SHA-256:

```text
receiver  db88e49474458312045c94b01ee6a8c096a305fedd45c6cc711eeb224cc9f9df
session   63260dfa87d7d327dd9d98ac830d25c97fbbe8613c412539a17c53ff586a28e7
```

These exact artifacts were installed from commit `f0d058b` through the existing
administrative session. Installed hashes and the certificate-pinned requirement
match the candidate. Accessibility remained granted without a toggle or reset.
The system-pointer example is active at revision
`bd296fd55946303a8ee50950db223632a0dd63e67f96ce751aa5c1e69e1b7b27`;
the previous checked0.2.5 artifacts and normal-middle configuration are preserved
for rollback.

After the requested reinsert in confirmed2.4GHz mode, the receiver acquired all
three interfaces (`heldMask=7`, `hidMask=0`) without USB control writes. It then
reached `forwarding`; the helper reported the same active revision, retained
permission and no error/diagnostic. No second reinsert was needed.

With this exact build/configuration, the user accepted both vertical and
horizontal middle-button dragging as following the hand, with suitable speed.
The requested trial included a one-second pause and reversal. The system-pointer
configuration remains active for normal use.

The nonexclusive virtual-HID / helper-PID-filtered CG observer was READY before
the request. It ended cleanly on SIGINT after130.494seconds (the expected
`interrupted` summary, exit0), without an observer fault. It captured304 primary
and304 companion events:15 Begin,259 Changed and30 End primary phases, including
the deliberate repeated End. Both axes were present; no Cancel phase appeared.
The trace SHA-256 is
`bc16152bbbfac22dedd044380630aa8edeb07ccb4bd926e56f02295109c68efe`.
Raw logs remain private. Observer arrival times do not measure USB-to-display
latency, and this physical acceptance does not prove an exact5% visual ratio,
sleep/resume behavior or long-running reliability.

## Process-cost benchmark

The revised benchmark passed on 2026-10-22 with `clang++ -std=c++23 -O2`.
Each case uses 32,768 reports, one warmup and the median of three rounds. The
production input service sends into a common decoder/splitting counting sink;
real test-local sockets carry control and selected raw frames. Checks validate
every raw frame's bytes/order/count plus native/marker fragment checksums and
all motion/wheel/pan totals. The same rear-held input compares these paths:

| Mapping | Ordinary movement, ns/report | Signed 16-bit extremes, ns/report | Raw frames/round |
| --- | ---: | ---: | ---: |
| Native identity | 75.91 | 1,331.71 | 1 |
| Default rear-side remap marker | 445.91 | 1,673.08 | 32,768 |

Unchanged native-left-held movement under the default configuration measured
73.78 ns/report and sent one baseline frame, confirming that ordinary movement
does not continuously send input IPC. Each raw payload is eight bytes, excluding
the local-channel header. All three workloads (mixed button edges, native-held
motion and rear-held motion) passed under the five mapping modes.

These are noisy wall-time process samples, not end-to-end latency. Small ordering
differences do not show that a longer path is faster. The extreme case emits
259 fragments per report. The synthetic 125 Hz control pump is included; setup,
real console/clock queries, USB, Karabiner, gesture recognition/effects, the CG
tap, display callbacks and application delivery are excluded. The timed helper
drains and validates raw bytes; it is not the full production session.

## Earlier deployment (2026-10-21)

The paired build was installed on 2026-10-21 through the existing administrative
session after the old user helper and receiver stopped cleanly. Installed hashes
matched the checked artifacts, with root ownership and no group/world writes:

```text
receiver  5195a68a66871a3ac67ca2730284735ede3b1e00ac0148087bfabb999d8c15ce
session   8a1db309dc7d493dd683c1403c0cfab2e6599814d6bd52170033b9c78a91c5cd
```

The annotated current default YAML is saved with mode 0600. After receiver
reinsert, the receiver reports `forwarding` and `replug_required: false`; the user
reported no obvious problems. Accessibility initially remained unavailable despite
the enabled System Settings switch. Targeted TCC logs confirmed that the saved
code requirement matched the older ad-hoc binary, not the installed binary.
After resetting only this app's Accessibility authorization, restarting the user
helper and renewing permission, the helper reported `accessibility: true` and TCC
accepted its current code requirement. The receiver remained in forwarding state.
After the user moved the TAIDU in 2.4 GHz mode, source/tap readiness became true,
the default revision became active with no pending revision, and the error cleared.
The saved default keeps middle native, so continuous middle drag must be enabled
explicitly for its focused test.

With this exact build and default configuration (`pixels_per_step: 40`), the user
confirmed ordinary wheel input works in both directions, feels smooth and slows
to a stop after release. Service status remained active without an error. The
fixture had no wheel counters for that first check, so this is user-observed
application behavior, not a recorded browser-event trace.

The user then confirmed Shift wheel scrolls horizontally and returns to vertical
after release. The fixture received 182 wheel events; its net deltas returned to
zero, so direction/order are established by the user's observation. Command wheel
did not zoom this fixture, but the user confirmed it works on another webpage.
Command zoom is accepted for that observed page, not for every site; further
fixture investigation was stopped at the user's request.

With the focused middle gesture configuration active, the user reported that a
short middle press did not open a link. This is a failed acceptance result; the
passing recognition and event-construction checks do not override it. The default
configuration was restored afterwards. A subsequent read-only TCC check found
Accessibility explicitly denied for the current, matching helper signature.
That explains the current unavailable enhancements, but does not establish the
cause of the earlier failure while permission was available.

The opt-in `make build/live-action-probe` target executes production `MacEffects`
without the physical input path. `--check` reports permission and pointer context;
each action requires the expected foreground application's bundle ID and refuses a mismatch.
An accepted dispatch is not an application pass: observe the actual result in the
target application. An initial middle-click attempt without a verified target
was discarded. A later local browser check observed a trusted middle down/up/click
triplet, Back and Forward changing the fixture's history, and Command-A selecting
the fixture's text. These four results exercise production action output, not
the installed helper's physical-button input path. No other desktop/media action
was dispatched in that run, and the probe exited with cleanup complete.

At the user's request, remaining acceptance is manual, one action at a time on
the middle button. Click-only `middle_click`, without hold or drag bindings,
also failed to open a link. The helper reported Accessibility available, active
enhancements, no pending configuration and no error both before and after this
test. Its active YAML revision was
`ed2796d91329fd59f70c27dade98c7eb1cb4d5e4b14f5a0b644f63271047567f`.
This failure is not explained by the earlier permission denial. Configuration
readiness must be confirmed before requesting each physical test.

The opt-in `make build/pointer-probe` observer reads the existing virtual device's
eight HID button usages and listens at HID-head/session-tail CG taps for button
numbers 2–7. It prints button numbers, source IDs and process IDs only, never
injects or suppresses input, and exits after ten minutes or interruption. CG
records can include another mouse; HID-device matching and source/process IDs
must distinguish them before drawing a conclusion.

The next confirmed TAIDU middle press produced HID usage 6 down/up on the exact
virtual device. Both CG taps received button number 5 down/up with sender ID 0
and process ID 0; no generated center click appeared. The installed helper stayed
active without an error. Its sender gate silently passes these anonymous marker
events, explaining the failed mapping. Source attribution must be repaired
without accepting anonymous events from unrelated mice. Readiness based on a
previous movement event does not establish button-event attribution.

A follow-up read-only trace of two confirmed middle presses matched all four
HID timestamps to the CG HID-head timestamps in raw Mach ticks. The HID payload
was absent from those CG button events; session-tail timestamps had changed.
The fix therefore correlates only exact button observations at HID head and
keeps other-device, ambiguous, unmatched and process-generated events unchanged.
An actual multi-device observer also confirmed that multiple IOHID object
references can share one registry ID; selection and correlation deduplicate that
identity rather than counting object references as distinct devices.

The integrated `make -j4 check` passed again after this repair. Only the session
app was then updated, retaining the running receiver and avoiding a USB replug:

```text
receiver  5195a68a66871a3ac67ca2730284735ede3b1e00ac0148087bfabb999d8c15ce
session   20e2e1707cd351a8a1f9911d33a8e373e49b87b3e734d8d358e9ce996567571d
```

The ad-hoc signature changed. Toggling the existing Accessibility entry retained
the earlier code requirement, so only this app's authorization was reset and
requested again; the resulting permission matched the newly installed binary.
Future development updates should check that requirement before asking for
authorization, and batch binary changes before physical acceptance. YAML-only
acceptance does not change the signature.

After confirmed TAIDU movement, the click-only revision above became active with
no pending revision or error. The user then confirmed that middle click worked.
The simultaneous read-only trace saw virtual HID usage 6 down/up and anonymous
CG button 5 at HID head; session tail received a balanced button 2 down/up pair
from the installed helper, with no marker passed through. This establishes the
repaired physical-middle-to-application path for this build. Other-device
isolation remains covered by callback tests, not a separate physical acceptance.

With the same installed binary, the click-only middle binding was changed to
`mission_control`. Revision
`3e5ed772b810c27c8d22269145c3799d97b47ad6fc65e0411e1db6df8241edd0`
was active without pending changes or errors. The user confirmed that it opened
Mission Control. This accepts the discrete action, not continuous drag tracking.

The next click-only `application_windows` revision
`e45296cca63d6517ea01228ed7ed5f05a589ffa42dd11f9903b6876868148109`
was active with permission and no runtime error, but the user reported no visible
effect. Symbolic ID 33 matches the pinned MMF constants and the local live CGS
binding (Control–Down, keycode 125). ID 34 is the slow Mission Control variant,
so changing the ID is not justified. Without a binary or configuration change,
the user then confirmed that both keyboard Control–Down and TAIDU middle click
worked in the same application. The read-only trace recorded two virtual HID
middle marker pairs and two balanced helper-generated keycode 433 pairs at the
session tap. This accepts the observed retest; the initial no-effect report
remains unexplained and is not represented as a code fix.

The click-only `show_desktop` revision
`1d0663ba7288d83720d895fb9996a0fa49defd57b29c17b5afa92a813450e608`
was active without runtime errors. The user confirmed the first middle click
showed the desktop and the second restored the original windows.

The click-only `look_up` revision
`fc5de1ac862b8d3799ac8c0ecfeeea9854e682689541df3e01471a0c64d32ba6`
was active without runtime errors. The user confirmed that middle click opened
the system lookup window for the word under the pointer.

The click-only `smart_zoom` revision
`7ccccc61fa0f29dd1ae5299ea3af1cb356bed0ab4f6a004aed9730ebc2fd27ed`
was active without runtime errors. In Safari, the user confirmed that the first
middle click zoomed into the text and the second restored the original zoom.

The click-only `launchpad` revision
`d58201c02485875115d776a3318733abf3d75c995d2a30f242edd11de851dff4`
was active without runtime errors. The user confirmed that middle click opened
the application launcher and Escape returned to the previous interface.

With that same active revision, the user confirmed that the physical rear side
button navigated back and the front side button navigated forward within one
browser tab. These accept both navigation actions from actual TAIDU input.

With revision
`11990f973095c29649ff6e79e05ac0f121c8b3c9edfcb172dec51492250707ab`
active without runtime errors, the user confirmed that the physical front side
button switched to the right-hand desktop and the rear side button returned to
the left-hand desktop. Both discrete Space actions are accepted.

The click-only `original_click` revision
`c57871a448025ccac7b49ab0003437cde3c36eac32a32b56d204e233d58cffb5`
was active without runtime errors. The user confirmed middle click opened one
background browser tab. This repeated the already accepted visible middle-click
behavior unnecessarily. Automated event-construction tests already verify that
`original_click` selects each triggering button and that its middle output
matches `middle_click`; do not request another physical test for that equivalence.

With revision
`b32d1fb95c1ca2ae968a6969104396058b600e705ddb5533132ce15a0a573eb4`
active without runtime errors, the user confirmed that the physical rear side
button lowered the MacBook built-in display brightness and the front side button
raised it. Both brightness actions are accepted; external-display brightness
control was not tested.

With revision
`79d18b5dbabd63a86a80310ae35911fba7de8483fc28407dfbc36791ca699686`
active without runtime errors, the user confirmed previous track from the rear
side button, play/pause from middle and next track from the front side button
all worked in a YouTube playlist. This accepts the three media actions in that
application context, not every player's media-key support.

With revision
`0ca84604c9ff73b201517a7c335a62f82c2ea1b5a65c2adb85ed4ed26652e7ef`
active without runtime errors, the user confirmed volume down from the rear
side button, volume up from the front side button and mute/unmute from middle
all worked. All eight function-key output actions now have observed acceptance.

Continuous drag failed physical acceptance with revision
`6c44c82b577c9d58ad8da870b37c48725acdab44a5c0b3f177be6397429e76e9`:
the user observed no expected effect for either upward Mission Control dragging
or horizontal Space dragging. This configuration has no hold action, isolating
continuous motion from hold-trigger arbitration. The installed session hash was
still `20e2e1707cd351a8a1f9911d33a8e373e49b87b3e734d8d358e9ce996567571d`;
status remained active with Accessibility granted and no reported error.

A subsequent read-only trace observed six target HID middle holds. Across their
held intervals, all 2,495 observed CG dragged events had sender/process IDs zero
and no embedded HID event; 1,278 had nonzero system deltas. Target HID axis input
was also present. These interval counts do not prove the source of each anonymous
CG event. They establish that the installed sender gate could not admit those
events, while each recognized release produced a synthesized middle click. The
recognizer therefore treated an incomplete input stream as a stationary click.

The [input provenance and cancellation change](design.md#input-provenance-and-interaction-cancellation)
replaces the separate source matcher with one exact-key matcher and removes the
public pretrusted-sender processing entry. Readiness now means permission, a live
tap and one selected virtual service; it does not wait for manual movement or
certify every event family. Status separately reports five family observations
and a diagnostic. Actual session IPC tests verify that active configuration can
coexist with unobserved movement/wheel or a dragged-input fault.

Callback regressions cover anonymous motion, authoritative direct identity,
wheel isolation from X/Y evidence, and a bounded ledger of already-observed
target movement. An unconfirmed target movement cancels pending click/hold,
delayed multi-click and directional release actions; a started continuous output
receives one cancellation instead of an end. Target-involved button conflicts
cancel recognition even between clicks, while unknown/foreign-only events do
not. A new callback test first reproduced the released-but-pending multi-click
leak before its fix. Ambiguous owned releases fail enhancements and orderly
shutdown balances only the helper's fallback holds. Other callback tests confirm
that cancellation preserves delivered native/fallback holds and their releases.

Review found two ordering/capacity defects, both reproduced by new production
callback regressions against `334c36f`: an axis burst evicted a pending button up
and stranded a rewritten middle hold; ending one CG press erased already-buffered
motion for the next press and emitted a false click. The fixes isolate button
capacity, fail explicitly on loss of pending target button evidence, and retire
continuity evidence only through the actual release timestamp. Regressions cover
target and foreign axis bursts, owned-output cleanup on button overflow, future
motion/confirmation and overflow across press boundaries. A CG-before-HID control
also reproduced and prevented false overflow errors from late aliases. These
checks use production callbacks with inert devices/taps and intercepted posting.

The provenance changes are now installed for physical acceptance in the
certificate-signed 0.2.1 build below. Their required OS timestamp/order/coalescing
assumptions remain unverified: tests establish behavior for supplied evidence,
not complete real-world delivery. Coalescing can cause conservative cancellation;
late evidence cannot undo an action already sent. A shadow-probe window without
movement is not acceptance evidence. The separate bounded, read-only
`hid-stream-probe` observed service callbacks but no target relative movement
positive control; a device-scoped accelerated stream is still unqualified.
Both diagnostic tools compile; neither is installed or running. Passing inert
gesture tests does not override the failed application result.

After the ordering/capacity and signing corrections, `make -j4 check` passed, including callback
and real session IPC regressions, all packaging/CLI tests and Clang analysis.
The shared pointer probe also rebuilt, and strict app signature verification
passed. Read-only re-review of these corrections and the affected recognition
and cleanup paths found no additional actionable defects.
Checked provenance build SHA-256:

```text
receiver  7c35aa41a32dda8e209d57a9bf9d7c00d9cc030b1802bc573bcf05f184c7047d
session   c219f085d8ee853d26ea67922be5b789db028192d507bfd75cd4547a734b8486
```

The known default configuration was restored and confirmed active at revision
`6de582b3652368ab2e3868c542c19c1d231078bac3b4ab3d73046190bb21269a`,
with no pending revision or service error. The mouse was subsequently removed;
it became available again for the 2026-10-22 acceptance attempt. The signed
artifacts above are installed and match the checked build hashes. Physical
gesture acceptance remains pending.

## Signing identity and upgrade acceptance

The 2026-10-22 upgrade reproduced enabled-but-unavailable Accessibility access.
A read-only inspection restricted to this app found that its enabled grant still
required an older ad-hoc CDHash. The installed program had a different CDHash;
TCC's own log explicitly reported failure to match the stored requirement.
Toggling the old entry and restarting did not repair that mismatch.

The fix uses a persistent local certificate and certificate-pinned requirement.
Native tests signed two different inert executables with that certificate: their
code hashes differed, their requirements matched, and normal upgrade validation
passed. A real certificate-signed package with an identifier-only requirement
was rejected even with the migration flag. This native test is repeatable with
`MC203SE_SIGNING_SMOKE=1 python3 -B tests/signing_policy_tests.py NativeCertificate`;
offline policy/setup cases use stubs, plus real ad-hoc rejection and real csreq
parsing. The full offline gate passed; the explicit native signing run passed
all nine signing-policy cases. Four setup cases passed separately, including
rejection of Make/shell metacharacters before further Keychain operations.

With the user's approval, a dedicated user-Keychain identity and code-signing-only
trust were created. The old app's Accessibility entry was reset once through the
supported system tool, then manually enabled. The resulting grant pins the
certificate instead of a CDHash. A real normal upgrade from signed 0.2.0 to 0.2.1
changed the app CDHash and passed without the migration flag. The enabled grant,
compiled requirement and authorization modification time were unchanged; the
restarted helper still reported `accessibility: true`. No second permission
action was used. This accepts permission continuity for that tested identity;
receiver recovery and gesture behavior require their separate physical checks.

## Earlier installed-build acceptance

The earlier checked artifacts installed on 2026-10-21 had SHA-256:

```text
receiver  b65f578aa337b350d40a035b42abc6fc40cfcbfac51aa06dc2917c44885883b7
session   5cb22a2e46616f904099c629777190860866de86fe7f073f16083b6f8185b5ad
```

The installed hashes matched the checked builds. Executables, app and service
files were root-owned and not group/world writable; the accepted configuration
was user-owned with mode 0600. The official signed Karabiner extension remained
approved. The logged-in helper had Accessibility permission.

After reinsert in confirmed **2.4 GHz mode**, all three receiver interfaces were
acquired without Apple HID binding or USB control writes. The service reported
`forwarding`, active enhancements, no pending revision and no error. A local
browser fixture counted trusted events, with the following user confirmation:

- Default primary buttons, double-click, left drag, rear-side Back, front-side
  Forward, wheel and Shift horizontal scrolling worked. The fixture saw balanced
  primary-button pairs, double-click, history changes and both scroll axes.
- Front-side/middle interchange applied without USB reacquisition. Each physical
  button produced one down/up pair for its target, sustained holds and movement
  while held. This tested native hold forwarding rather than generated clicks.
- The gesture example's middle short-click and long-hold Mission Control worked,
  but continuous dragging was much slower than MMF and enhanced scrolling failed.
  The original default configuration was restored after that failure.

The current changes address the failed paths: drag recognition now reads system
pointer deltas in order, and smooth animation advances on display frames. The
older session poll could tick with a timestamp captured before handling a newer
scroll input, cancelling animation as backwards time; that regression was
reproduced before replacing the raw-scroll IPC path. Pure tests cannot establish
that the resulting gestures now feel correct.

## Service and hardware evidence

Prior installed-service checks, performed with the receiver absent, confirmed
clean update shutdown, uninstall/reinstall ordering, owned-daemon recovery and
launchd operation independent of the temporary administrator shell. Uninstall
preserved the official signed driver. These are deployment observations for the
then-installed build, not a substitute for current packaging checks.

Earlier nonexclusive HID observation confirmed balanced press/release pairs for
all five buttons through the virtual mouse. A later observer window containing
zero events was inconclusive and is not used as evidence. The brief claim that
2.4 GHz had recovered natively was withdrawn after the mouse was found in
Bluetooth mode; Bluetooth success is not evidence for receiver recovery.

The virtual device has no `Transport` property. MMF 2.2.5 requires USB, Bluetooth
or Bluetooth Low Energy transport when matching devices, which explains why
its normal device matching excludes this virtual mouse. The project implements
its own input transformations; it does not claim native MMF device integration.

## Remaining acceptance

| Area | Current boundary |
| --- | --- |
| Exact virtual sender and CG tap | Installed helper reached active after real TAIDU input; other-device isolation is offline-tested |
| Remapped short middle click | Both middle_click and original_click on middle accepted; their equivalent output and all original-button selections are automated-tested; no further duplicate physical click test |
| Continuous middle drag | 0.2.4 improved but failed MMF parity: vertical remains slow, horizontal too fast at 300 raw counts. Default middle restored after the rejected trial; targeted protocol testing continues |
| Custom directional actions | Four directions, release/cancel and conflicting configuration are automated-tested; 0.2.2 source is installed but not physically accepted |
| Smooth wheel, Shift wheel, Command pinch | User accepted all three; Command zoom confirmed on another webpage after fixture failure |
| Desktop/navigation outputs | Mission Control, Application Windows, Show Desktop, Look Up, Smart Zoom and Launchpad accepted from physical middle input; Back, Forward and both Space directions accepted from side buttons; Application Windows had an unexplained initial no-effect result |
| Keyboard shortcut output | Command-A selected real browser text through the production output probe; reuse this output evidence while unchanged, keeping trigger recognition a separate check |
| Function-key outputs | All eight accepted: built-in display brightness down/up, YouTube playlist previous/play-pause/next, and system mute/volume down/up |
| Display add/remove, sleep/wake, long sessions | Not established by physical acceptance |
| Performance | Process-cost benchmark only; no end-to-end latency measurement |

Live acceptance separates three dimensions instead of testing their Cartesian
product:

- Action output: track all 22 action types, but manually test distinct observable
  effects rather than configuration names. Reuse verified production output
  while its implementation is unchanged; mere successful dispatch is not a pass.
  Equivalent middle-click outputs use automated target-selection coverage, and
  Command-A already has observed browser evidence. Continuous dragging is the
  only remaining distinct output effect requiring physical acceptance.
  Opposite directions or paired actions may share one round.
- Trigger recognition: keep one middle-button configuration with distinct,
  already accepted actions bound concurrently to single/double/triple click,
  hold and drag. Verify that each gesture selects only its intended action;
  release or cancellation must not add a click. Add one keyboard-modifier case
  and one ordered held-button chord, checking release restores ordinary input.
  Automated tests cover timing boundaries and arbitration; do not repeat every
  trigger with every output action manually.
  For the directional extension, test four directions once and one cancellation
  using already accepted outputs, without repeating every action in each direction.
- Button identity and forwarding: use one representative native button swap to
  check down/up, sustained hold and drag, plus an unrelated-mouse isolation
  check. Do not repeat all output actions on every physical button.

The action count does not include these trigger/identity checks or lifecycle
acceptance. Each failure must be recorded against the exact installed build and
active YAML; previous successful checks need not be repeated unless affected by
a change.

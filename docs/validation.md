# Validation and remaining work

This project is unreleased. Offline assertions, service readiness and observed
OS events are separate evidence from usable application behavior. Historical
experiments remain in Git; this page records the current state.

## Installed and checked state

The installed runtime is **0.2.8 / build 10**, from implementation commit
`4b0def7`, with installer fix `3b7d672`, on Apple silicon / macOS 26.6.2.
Installed artifacts match the
checked, certificate-signed build:

```text
receiver  db88e49474458312045c94b01ee6a8c096a305fedd45c6cc711eeb224cc9f9df
session   33d67cc3018e98061e08b839199920cdbe3088ccd719209155b9d73955074907
```

After the 0.2.7 upgrade, one fresh insertion in confirmed 2.4 GHz mode acquired
all three receiver interfaces (`heldMask=7`, `hidMask=0`) without USB control
writes. The receiver reached `forwarding`, with Accessibility retained, no
pending revision and no runtime error. Repeated certificate-signed upgrades
retained permission without a TCC reset or another user grant.

The active [system-pointer configuration](../config/examples/system-pointer.yaml)
uses `pointer_scale: 0.95` and activation strictly above 7 system-pointer units.
At the user's request it now assigns:

- Rear-side click: Mission Control.
- Rear-side drag: continuous Mission Control / Spaces.
- Middle: native passthrough; front-side click: Forward.

The active YAML revision is
`42597f36e8fa822c9c813b60e720a6a0a6a74ef7b4ce2c878f8a669132abebfc`.
The rear-side assignment passed configuration/recognition checks and physical
checks in 0.2.7 and 0.2.8: basic input, rear-side click and continuous gestures
were normal. The user felt no stutter during the short 0.2.7 check. The earlier 0.2.6 trace below
covered the same gesture output path on middle before the reassignment.

The installed 0.2.8 retains the 0.2.7 startup, configuration recovery, installer
rollback and tap-state RPC fixes. Its new native callback fix is described below.
The upgrade retained Accessibility and the active YAML, with matching installed
hashes and no runtime error. One fresh receiver insertion restored forwarding;
the user then confirmed normal basic input and rear-side gestures. The checked
0.2.7 rollback, candidate staging and reused temporary administrator session
were removed after this check. Installed services and the active YAML remain.

## Automated checks

The existing offline gate is:

```sh
make -j4 check
```

It compiles with warnings as errors, runs the maintained C++/Objective-C++ and
Python suites, Clang analysis, shell syntax and plist checks. It does not install
software, capture USB, request permission or post desktop input.

After `make clean`, the consolidated gate and all retained diagnostic tool builds
passed on 2026-10-22. Clang analyzer reports had no diagnostics; tool help and
invalid-argument checks passed without capture or injection. The 10 CLI, 23
packaging, 9 signing-policy (one optional native smoke skipped) and 4 signing-setup
tests passed. Separate signature-policy comparison confirmed that the candidate
still satisfies the installed certificate-pinned requirement. The 0.2.8 callback
fix then passed the same complete gate and rebuilt the affected pointer probe.
Checked 0.2.8 build 10 artifacts, matching the installation:

```text
receiver  db88e49474458312045c94b01ee6a8c096a305fedd45c6cc711eeb224cc9f9df
session   33d67cc3018e98061e08b839199920cdbe3088ccd719209155b9d73955074907
```

Coverage includes:

- 43,261,083 report assertions and 562 backend assertions: signed 16-bit motion,
  signed 8-bit wheel/pan, all-or-nothing splitting, preserved displacement,
  bounded queues and transport failures.
- 387 supported trigger/action combinations, 207 invalid combinations, all 25
  native mappings, shared holds, passthrough, swaps, directional conflicts and
  cancellation. These are automated cases, not hundreds of hardware tests.
- Production callback logic with inert taps/HID and intercepted posting:
  source isolation, raw/CG callback orders, authorization credits, native/fallback
  collisions, pending configuration barriers and release/cancellation cleanup.
  System mode accepts global movement only during a verified TAIDU marker hold;
  foreign buttons and wheel remain untouched. Readiness checks retain initial
  tap-enable validation and both disabled notifications, without repeating the
  remote state query; 1,000 readiness calls are covered by regression.
- Actual local IPC and session polling with fake OS boundaries: UID checks,
  prepare/commit, disconnect, console-user changes, invalid/unreadable saved
  configuration, readiness withdrawal and renewed preparation. New regressions
  reproduced both startup/recovery defects before their fixes.
- MMF 2.2.5 reference scroll arithmetic, display-frame advancement, modifier
  changes and shutdown; intercepted action/gesture construction, balanced
  releases and hotkey restoration. System-pointer scale is applied once, using
  the expected screen/Spaces normalization on both axes.
- Inert installer fixtures: ownership/signature checks, service-stop barriers,
  fresh and update failures publishing either app or receiver, previous-app
  restoration and retry. Receiver-publication regressions failed before the fix.

The default gate skips the opt-in native Keychain signing smoke. It can be run
with the existing identity, without installation or trust/TCC changes:

```sh
MC203SE_SIGNING_SMOKE=1 python3 -B tests/signing_policy_tests.py NativeCertificate
```

Earlier native checks signed different executable contents with the same
certificate and verified the complete pinned requirement. Actual upgrades also
retained the grant. Neither establishes a publicly notarized release.

## Physical acceptance

Checks used this MC203SE in 2.4 GHz mode. Earlier accepted action output is reused
where that implementation remains unchanged; it is not a claim that every
button/trigger/action combination was physically tested.

| Area | Observed result | Boundary |
| --- | --- | --- |
| Native input | Left/right/middle, double-click, drag, wheel and balanced five-button HID transitions worked | Default receiver profile only |
| Native button interchange | Front-side/middle swap preserved down/up, hold and drag | One representative physical swap; all mappings offline-tested |
| Continuous gestures | System-pointer mode at 0.95 followed the hand in both axes, with suitable speed; trials included a pause and reversal | Accepted on middle in 0.2.6 and on rear-side in 0.2.7/0.2.8; rear-side click also opened Mission Control |
| Smooth/modified scrolling | Bidirectional smoothing/deceleration, Shift horizontal scroll and Command pinch worked | Pinch accepted on another webpage after the original fixture failed |
| Desktop actions | Mission Control, Application Windows, Show Desktop, Launchpad, Look Up and Smart Zoom worked | Application Windows initially showed no effect, then worked without a code change |
| Navigation and Spaces | Back/Forward and left/right desktop switching worked | Observed application context |
| Generated clicks/shortcut | Middle Click and original middle click worked; Command-A selected browser text via production output | Shortcut output verified separately from physical trigger |
| Media/system keys | Brightness down/up, previous/play-pause/next, mute and volume down/up worked | Built-in display; media checked in a YouTube playlist |
| Signing and services | Same-identity upgrades retained permission; prior stop/uninstall/reinstall checks preserved the shared official driver | Current rollback failures are tested with inert fixtures |

The 0.2.6 trial's nonexclusive virtual-HID / helper-PID-filtered CG observer was
READY before the request and exited cleanly after 130.494 seconds. It observed
both axes, 304 primary and 304 companion events, including 15 Begin, 259 Changed
and 30 End phases (the deliberate repeated End), without Cancel or an observer
fault. Raw logs stay in the private evidence directory outside Git. Observer
arrival times do not measure USB-to-display latency or an exact 5% visual ratio.

The earlier claim of native 2.4 GHz recovery was withdrawn after discovering the
mouse was in Bluetooth mode. It is not used as receiver evidence. The controlled
`SET_PROTOCOL(1)` experiment and its limits are in [design](design.md#observed-trigger).

## Remaining work

Priority order, updated 2026-10-23. The 0.2.8 offline gate, basic-input and
rear-side gesture acceptance, and temporary-file/administrator-session cleanup
are complete. Short acceptance does not establish long-session stability.

1. **Stability and lifecycle recovery.** Cover normal extended use, sleep/wake,
   login with an already-connected receiver and display changes. Check button
   and wheel isolation while another pointing device is used; global movement
   during a held TAIDU gesture remains the documented system-pointer exception.
   Record tested durations, whether basic input and gestures remain available,
   whether a replug is required, and any stalls, stuck buttons or permission
   loss. Automatic late recovery is not implemented. Before closing this item, resolve observed
   recovery failures or document the remaining replug requirement explicitly.
2. **Orthogonal interaction acceptance.** On one selected button, distinguish
   single/multiple clicks, hold and drag. Sample one keyboard modifier and one
   ordered mouse chord; check four independently configured directional actions
   and cancellation once. Verify the intended action and the absence of an extra
   click/action, then restore the active YAML. Reuse accepted output actions;
   do not test the Cartesian product of every button, trigger and action.
3. **Release validation.** Run remote CI before release. Verify the macOS/hardware
   targets intended for release and record the environments and results.
   Local checks do not establish remote CI or untested target support.
4. **Documentation review — before release only.** Keep this deferred until
   release is requested. Separate user documentation into `docs/` and developer
   documentation into `.agents/`. Use two new, empty-context subagents: one reviews
   the complete user set as a user; the other reviews the complete developer set
   as a developer. User material should explain setup, configuration, use and
   troubleshooting; developer material should explain design rationale,
   conventions and development/testing workflows. Include implementation details
   in user material only when they explain a concrete experience benefit, with
   that benefit emphasized. Review usefulness, meaningful omissions, unnecessary
   prose and duplication; revise the documents, then create a documentation skill
   encoding this workflow.

The verified adapter profile remains 2.4 GHz. DPI-switch remapping, wired USB
adaptation and firmware repair are optional extensions, not current release
requirements. Bluetooth is outside the adapter profile; five-button acceptance
does not establish support for these extensions.

## Repeatable diagnostics

| Build target | Purpose |
| --- | --- |
| `build/button-probe` | Bounded, nonexclusive virtual-HID button observation |
| `build/pointer-probe` | Bounded HID/CG source correlation; CG rows can include other mice |
| `build/gesture-trace` | Read-only virtual motion and helper gesture output; its held-marker counts cover middle only |
| `build/permission-cost-probe` | Read-only permission-query cost, without a prompt or input |
| `build/live-action-probe` | Explicit opt-in action output; foreground application must match each request |

These tools are not installed. The live-action tool posts real input only when
explicitly run for that purpose; `--help` describes its protocol. Never treat a
successful dispatch as observed application behavior. Keep capture output
private; no diagnostic file belongs in a public issue without review.

## Occasional-stall review

A three-second sample of the installed 0.2.6 helper found 111 of 2,400 main-thread
samples inside the synchronous `CGEventTapIsEnabled` SkyLight RPC; 2,252 samples
were normal runloop wait. Session readiness called that RPC about 120 times per
second. The source fix removes the repeated query, keeping initial verification,
disabled callbacks and cleanup. This is evidence of unnecessary work on the
event thread, not proof of the cause or duration of any individual user stall.

A matching three-second read-only sample of the installed 0.2.7 helper observed
2,609 main-thread samples, including Session polling and no tap-state RPC stack.
At that point the helper had active configuration and permission, while the
receiver still awaited insertion. This checks removal of the readiness hot poll,
not active-input latency or disappearance of intermittent stalls.

After insertion, the user accepted basic input and rear-side gestures and felt
no stutter during the short 0.2.7 trial. This does not establish long-session
behavior or prove that the removed RPC caused every earlier stall.

No receiver/backend input failure appeared in the inspected 35-minute runtime
log. Backend report submission does not wait for acknowledgements; IPC is
nonblocking and receive work is bounded. The receiver's synchronous console-user
query and shared read-completion queue remain an unmeasured boundary. There is
no evidence yet to justify a new queue/cache architecture. If stalls persist
after upgrading, capture a short stack sample during an occurrence before making
further changes. No real input content was collected; the temporary samples were
removed after review.

`make benchmark` measures the production input service, local IPC and a fake
counting/splitting sink. It checks bytes/order/totals but excludes USB, Karabiner,
CG processing and application delivery. It is not an end-to-end latency test.

## Native callback history failure

After the 0.2.7 acceptance check, gestures stopped during normal use. Status
still reported Accessibility granted, the same active revision and receiver
forwarding, but button observation had faulted with
`Pending target button identity evidence was evicted`. A graceful helper restart
restored active enhancements without a replug, permission change or YAML change.

The exact live callback sequence was not captured. An inert regression reproduced
the same failure with 40 ordinary left clicks whose anonymous CG edges arrived
before their HID callbacks. The old matcher retained those late identities as
unconsumed transitions and stopped enhancements when the 64-entry cache expired.

The 0.2.8 fix retains exact CG-first native keys as consumed history and reconciles
late target identity in CG delivery order. Tests cover both edge callback orders,
late aliases, source conflicts, consumed foreign replay, observer removal,
same-button queue ordering and balancing after genuine pending-evidence loss.
The regression failed before the fix; both focused suites and `make -j4 check`
passed afterward. No desktop input was injected by these tests. The same-identity
0.2.8 candidate is now installed and hash-verified with Accessibility retained.
After one fresh insertion, the user confirmed normal basic input and rear-side
gestures, with no runtime error or changed configuration. The administrator
session, rollback and installation scratch were cleaned up. This short acceptance
does not establish long-session reliability or exclude other input failure modes.

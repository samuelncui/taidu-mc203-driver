# Validation

The project is unreleased. Automated checks, API availability, USB completion
and daemon enqueue acknowledgement do not prove that an application received
usable mouse input. This record separates those boundaries.

## Current automated checks

On Apple silicon, macOS 26.6.2, `make -j4 check` passed on 2026-10-21:

- 43,259,767 report assertions and 562 backend assertions, including signed
  16-bit motion, signed 8-bit wheel/pan, exact physical button validation,
  internal source markers, balanced splitting and preserved displacement.
- Receiver topology/endpoint state, bounded queues, transport failures,
  all-or-nothing frame submission and cleanup.
- Strict current YAML, direct integer `pixels_per_step` values 20–80 (default
  40), repository examples, all 25 native button mappings and shared holds.
- Ordered pointer recognition using actual CG event construction with inert
  tap/registry substitutes: exact sender matching, readiness after observed
  input, marker ownership, native/fallback collisions, drag types and release.
- MMF 2.2.5 source-reference scroll traces at 60/120 Hz: integer buffer,
  acceleration, 90 ms linear phase, Euler friction, Command/Shift transitions,
  cancellation and application settings. Values between the upstream slider
  positions are also accepted; invalid arithmetic fails explicitly.
- Actual local IPC and session poll/configuration logic with fake output,
  permission and time; idle prepare/commit, disconnect and console-user changes.
- Intercepted macOS event construction: pixel fields written after line fields,
  zero wheel phases, balanced pinch, pointer-space Dock gestures and symbolic
  hotkey restoration. Display callbacks are stubbed; session polls do not advance
  animation, and two display callbacks produce two frames without a main-loop
  wakeup. Tests never post desktop input or alter real hotkeys.
- 8 CLI and 21 packaging tests, warnings-as-errors builds, Clang analysis,
  shell syntax and plist validation. Packaging uses fake service commands.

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
build metadata, not runtime acceptance on that system. Physical acceptance of
this revision remains pending; earlier results below do not establish it.

## Process-cost benchmark

`make benchmark` passed on 2026-10-21 with `clang++ -std=c++23 -O2`.
Each case uses 32,768 reports, one warmup and the median of three rounds. The
production input service sends into a common decoder/splitting counting sink;
real local sockets carry configuration, readiness and status only. Checksums
verify native/marker buttons and all motion/wheel/pan totals.

| Path | Ordinary movement, ns/report | Signed 16-bit extremes, ns/report |
| --- | ---: | ---: |
| Direct decoder/split | 8.93 | 1,258.60 |
| Service without helper | 15.94 | 1,281.29 |
| Native identity | 73.86 | 1,332.15 |
| Native button swap | 74.48 | 1,332.39 |
| Default remap-source markers | 73.70 | 1,340.01 |

These are noisy wall-time process samples, not end-to-end latency. Small ordering
differences do not show that a longer path is faster. The extreme case emits
259 fragments per report. The synthetic 125 Hz control pump is included; setup,
real console/clock queries, USB, Karabiner, the CG tap, display callbacks and
application delivery are excluded.

## Current deployment

The paired build was installed on 2026-10-21 through the existing administrative
session after the old user helper and receiver stopped cleanly. Installed hashes
matched the checked artifacts, with root ownership and no group/world writes:

```text
receiver  5195a68a66871a3ac67ca2730284735ede3b1e00ac0148087bfabb999d8c15ce
session   8a1db309dc7d493dd683c1403c0cfab2e6599814d6bd52170033b9c78a91c5cd
```

The annotated current default YAML is saved with mode 0600. After receiver
reinsert, the receiver reports `forwarding` and `replug_required: false`; the user
reported no obvious problems. The helper still reports Accessibility unavailable,
no active configuration revision, and the default revision pending. This is
limited evidence for basic forwarding, not acceptance of enhanced scrolling or
gestures. The permission prompt has been requested; source/tap readiness and
transformed-input acceptance remain pending. The saved default keeps middle
native, so continuous middle drag must be enabled explicitly for its focused test.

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
| Exact virtual sender and CG tap | Stub-tested; verify the new installed helper reaches active after real input |
| Continuous middle drag | New pointer-space path needs user confirmation of tracking/feel |
| Smooth wheel, Shift wheel, Command pinch | New display path needs application acceptance |
| Other desktop/shortcut/media actions | Encoding/preflight tested; untested actions remain unaccepted |
| Display add/remove, sleep/wake, long sessions | Not established by physical acceptance |
| Performance | Process-cost benchmark only; no end-to-end latency measurement |

The focused next check is to enable the installed helper's Accessibility access,
verify its active revision, then test smooth/modified wheel and explicitly apply
the middle gesture example. The completed receiver reinsert need not repeat. A
failure must be recorded against the exact installed build and active YAML;
previous successful basic-button tests need not be repeated in full.

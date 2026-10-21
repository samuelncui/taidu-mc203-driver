# Validation

This file distinguishes offline checks from physical acceptance. A successful
USB or daemon API call is not counted as a working mouse.

## Offline checks

`make check` covers:

- Signed 16-bit movement and signed 8-bit scrolling boundaries, five-button
  state, minimum balanced fragments, preserved sums, and initial release gate.
- Production backend session logic with a fake transport: handshake, bounded
  queue, whole-frame rejection, cleanup capacity, timeout/error responses and
  concurrent close.
- Receiver state transitions and cached endpoint validation, including both
  IN and OUT descriptors.
- Installer ownership and service configuration contracts.
- Compilation with warnings as errors, Clang static analysis, shell syntax and
  plist validation.

The complete `make check` passed on Apple silicon, macOS 26.6.2, on
2026-10-20: 43,255,284 report assertions, 558 backend assertions, receiver state
and descriptor checks, and 15 packaging tests. The packaging tests run the
actual stop helper against fake launchd/process commands, including delayed
exit, missing PIDs, timeouts, and adapter-before-daemon shutdown.

These checks do not construct USB clients, inject input or modify services.
Selected backend and receiver tests also passed AddressSanitizer and
UndefinedBehaviorSanitizer. GitHub CI is configured but has not run remotely.

On 2026-10-21, `make check` passed again after adding `button-probe`, including
its warnings-as-errors build and Clang analysis. The test counts were unchanged.
The subsequent feature-parity implementation has its own checks below; none of
those checks retroactively establish physical acceptance of its new features.

## v0.2 input implementation

The first complete `make check` for the YAML/session implementation passed on
2026-10-21. In addition to the existing receiver/backend checks, it exercised:

- Strict YAML parsing, bounds, invalid combinations and repository examples.
- All 25 native source/target pairs, swaps and shared target holds; click/hold/
  drag recognition, ordered modifiers, cancellation and idle configuration.
- Pure scroll math, seven speeds, axis/reverse/zoom/application settings and
  balanced smooth/momentum phases, including cancellation before output starts.
- Real local socket framing/authentication/queue bounds with fake input sinks;
  configuration prepare/commit, disconnect and permission fallback.
- Actual session poll/IPC logic with fake effects and time: permission loss and
  regrant, persistent action failures, agent-side permission queries, idle-only
  activation, saving after commit, rejected updates and reconnect recovery.
- macOS event construction and serialization with intercepted posting: native
  clicks, navigation, keyboard/media events, pinch, continuous Dock gestures and
  two-axis scrolling. The seven symbolic actions use an in-memory hotkey API:
  original enabled/disabled bindings, repeated actions, read/write/enable errors,
  restoration retries, permission loss and destruction are covered. These tests
  never post to the desktop or change real hotkey settings.
- CLI file validation and failure handling, including FIFOs and symlinks.
- Installer/update/uninstall ownership checks, signed bundle packaging and
  shutdown ordering. These tests substitute service commands; they do not install.

The configuration, button, scroll, local-channel, receiver-input service,
session-runtime and macOS event-construction tests also passed
AddressSanitizer/UndefinedBehaviorSanitizer checks. Clang
analysis found no diagnostics. These results do not test desktop event delivery,
TCC approval or real launchd deployment of the new helper.

The final integrated check also passed after the independent review fixes:
cross-console policy isolation, actor-side TCC queries, permission regrant,
shortcut preflight and signing-failure retry. It includes 21 packaging tests,
8 CLI tests and the read-only action-preflight test. All maintained executables
report minimum macOS 13.0, matching the app metadata; this verifies the build
target, not runtime acceptance on macOS 13. Strict app signature verification
and the real installer `--check` passed without changing installed services.
The ordinary-user preflight does not check the root-only daemon socket;
installation must still verify its readiness.

| Feature family | Offline coverage | Real macOS/application acceptance |
| --- | --- | --- |
| Existing USB/native forwarding | Decoder, backend, capture state | Earlier installed service: primary clicks and all five HID buttons observed |
| YAML/configuration changes | Parser, CLI, real local IPC with fake sink | New helper deployment pending |
| Native passthrough/interchange | Full five-button target matrix and lifecycle | New build pending |
| Click/hold/drag/modifiers | Recognition and arbitration | New build pending |
| Desktop/navigation/shortcut/media actions | API preflight, intercepted events and fake hotkey restoration | Pending; API availability is insufficient |
| Smooth/reverse/modified/app-specific scrolling | Pure math, phases and intercepted wheel/pinch encoding | Pending |

The encoding tests exposed a macOS behavior that a pure math test cannot catch:
setting a scroll event's integer line delta also resets its pixel delta. The
encoder now writes the intended pixel deltas last, preserving small smooth-scroll
frames on both axes. A captured regression case failed before this fix and passed
afterward. Event construction is still not evidence that an application accepts it.

The engine-only benchmark processes ordinary/native-mapped reports in roughly
25–27 ns/report and the tested mixed-drag stream in roughly 48 ns/report on the
development Mac (600,000 reports per case). This excludes IPC, scheduling,
Karabiner, display and application processing; it is not mouse latency.

The broader `make benchmark` check passed on the same Mac on 2026-10-21,
using `clang++ -std=c++23 -O2`, 32,768 reports per case, one warmup and the median
of three measured rounds. It exercises the production input service and real
local socket framing with a common decoder/splitting sink. It verifies report
counts, button/displacement checksums and expected helper messages.

| Path | Ordinary movement, ns/report | Signed 16-bit extremes, ns/report |
| --- | ---: | ---: |
| Direct decoder/split | 28.98 | 1,192.06 |
| Service without helper | 15.96 | 1,198.63 |
| Native identity mapping | 168.09 | 1,307.02 |
| Native button swap | 137.90 | 1,266.60 |
| Default click/scroll actions | 364.05 | 1,519.49 |

These are noisy process wall-time samples; small ordering differences are not
evidence that a longer path is faster. The extreme case produces 259 fragments
per report. Context refreshes and a synthetic 125 Hz service/helper pump are
included; setup, real clock/console queries, USB, Karabiner and desktop/application
delivery are excluded. The measurements do not establish end-to-end latency.

The checked, undeployed artifacts after the event-encoding fixes have SHA-256:

```text
receiver  b65f578aa337b350d40a035b42abc6fc40cfcbfac51aa06dc2917c44885883b7
session   5cb22a2e46616f904099c629777190860866de86fe7f073f16083b6f8185b5ad
```

## Installed service checks

With the receiver absent, the following were checked on the same Mac:

- Update stopped the old adapter before replacing its executable.
- Uninstall released and terminated the virtual mouse before stopping the
  owned daemon, then removed the adapter's files and launchd jobs. The official
  signed driver remained installed and enabled.
- Reinstall started the official daemon and adapter. The backend became ready
  and the adapter entered `STATE waiting-for-receiver`.
- Stopping the owned daemon caused launchd to restart it; the adapter exited
  its failed session and restarted with a ready backend. In one run, an early
  reconnect failed while the daemon was starting; the next launchd retry became
  ready about 11 seconds after the interruption.
- The executable, receipt and service plists had root ownership and no
  group/world write permission. Both services were children of launchd,
  independent of the temporary administrative shell.

The installed executable matched the checked build:

```text
SHA-256 3af2b50f8305015c00f4d3e289aba85af28c7d005f0a23d1d52165b0358fbdf6
```

## Physical acceptance

The earlier bounded prototype demonstrated working left/right clicks and
scrolling. Middle and side button press/release events were observed through the
virtual mouse at the macOS HID layer. This does not establish acceptance of the
new installed service.

On 2026-10-21, the installed service acquired all three receiver interfaces and
entered forwarding. The user confirmed working left/right clicks. A nonexclusive
observer of the existing virtual mouse received balanced press/release pairs for
all five buttons: usage 1: 14, usage 2: 2, usage 3: 6, usage 4: 5, usage 5: 7.
The observer then exited normally without stopping the adapter. This confirms
the side buttons reach macOS HID; it does not establish application-specific
navigation or gesture handling.

The virtual device's `Transport` property was absent. Mac Mouse Fix 2.2.5's
device manager requires USB, Bluetooth or Bluetooth Low Energy transport, so its
matching rules omit this device. Its gesture integration remains unresolved;
successful HID forwarding alone does not establish Mac Mouse Fix compatibility.

Pending for the current implementation:

- Application behavior for middle/side buttons, double-click and drag,
  including left-button use after both side buttons.
- Fast movement without a service exit, truncation or unacceptable feel.
- Capture after installed startup and a deliberate unplug/replug.
- Sleep/wake recovery, including the documented possible need to replug.
- Long-session resource use. End-to-end latency has not been measured.

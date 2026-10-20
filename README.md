# MC203SE on macOS

Research and compatibility tooling for the TAIDU MC203SE USB receiver (`A8A5:2255`).
**This repository does not yet contain an installable fix.** It is not affiliated
with TAIDU or Karabiner.

The receiver can produce correct default mouse-button reports on macOS when its
three USB interfaces are acquired before the system HID driver initializes them.
In one controlled session, sending `SET_PROTOCOL(1)` to interface 0 was followed
by missing primary-button bits while movement and scrolling continued. The
firmware implementation and complete native startup traffic have not been
observed; this result identifies a trigger, not the faulty firmware instruction.

The intended compatibility path keeps native HID event processing. Reusing the
official signed Karabiner VirtualHIDDevice and its signed daemon requires no new
driver-signing identity, but its current pointer report has 8-bit axes. The
receiver has 16-bit axes. Splitting reports preserves counts, not necessarily
timing or pointer acceleration; it is not yet an accepted implementation.
A custom DriverKit or CoreHID path needs the appropriate Apple authorization.

## Current tool

`tools/capture_reset_probe.mm` evaluates whether a documented legacy USB reset
can recover an already-initialized receiver while capture remains held. See the
[experiment card](docs/capture-reset-experiment.md) before running it.

```sh
make check
build/capture-reset-probe --inspect
```

`make check` compiles and performs Clang static analysis. It does not access USB,
post input, install anything, or establish hardware correctness. The active probe
requires explicit invocation, root, and a supervised physical input sequence.
Neither inspection nor active mode has been run for this implementation.

## Development boundaries

- Match the receiver explicitly; Bluetooth, wired mode, and other devices are
  outside this probe's scope.
- No firmware flashing, persistent key remapping, or changes to system security.
- Do not treat a successful API call as evidence that buttons work.
- No raw captures, device serials, personal paths, vendor packages, signing
  credentials, or generated binaries belong in Git.
- Temporary driver dependencies and diagnostic artifacts must be inventoried and
  removed when no longer needed. Do not uninstall a shared component without
  checking its other users.

This repository has no installation service, scheduled task, or GitHub remote.
Hardware acceptance, performance measurements, lifecycle recovery, and packaging
remain work to be completed before a release.

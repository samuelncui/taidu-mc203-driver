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

These checks do not construct USB clients, inject input or modify services.
Selected backend tests have also passed AddressSanitizer and UndefinedBehaviorSanitizer.
GitHub CI is configured but has not been run remotely.

The installed executable's SHA-256 was compared with the local build; they
matched. The executable, receipt and service plists were checked for root
ownership and non-writable group/world permissions.

## Physical acceptance

The earlier bounded prototype demonstrated working left/right clicks and
scrolling. Middle and side button press/release events were observed through the
virtual mouse at the macOS HID layer. This does not establish acceptance of the
new installed service.

Pending for the current implementation:

- Fresh receiver capture and actual movement, all five buttons, double-click
  and drag, including left-button use after both side buttons.
- Fast movement without a service exit, truncation or unacceptable feel.
- Installed startup and a deliberate unplug/replug.
- Sleep/wake recovery, including the documented possible need to replug.
- Long-session resource use. End-to-end latency has not been measured.

## Optional reset experiment

A late-capture probe received movement but no wheel or button transitions before
the read ended. Its reset gate rejected the phase, so no reset was issued.
Native HID bindings were observed after release. This is inconclusive about
reset-based recovery and is not used by the installed adapter.

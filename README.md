# MC203SE on macOS

A macOS compatibility adapter for the TAIDU MC203SE 2.4 GHz USB receiver
(`A8A5:2255`). It forwards the receiver's default mouse reports through the
official signed Karabiner VirtualHIDDevice driver and daemon.

This is an experimental local implementation, not a published release. It is
independent of TAIDU and Karabiner. See [validation](docs/validation.md) for what
has actually been checked.

## Behavior

- Five mouse buttons, relative movement, vertical and horizontal scrolling.
- Default button mappings; no firmware or persistent device configuration writes.
- Only one matching 2.4 GHz receiver. Bluetooth, wired USB, and other mice are
  outside the capture path.
- Root-owned launchd service, automatic startup, bounded forwarding queue, and
  best-effort button release on unplug, sleep, stop, or a transport fault.
- No raw input capture or network telemetry. Diagnostics contain lifecycle
  status and aggregate counters in macOS unified logging.

**Reinsert the receiver after the service is ready.** The adapter must acquire
all three USB interfaces before macOS initializes them. An already-connected
receiver is left alone. Restarting the service, waking the Mac, or losing the
capture can require another replug. This version does not promise automatic
recovery of an already-initialized receiver.

## Why this is needed

The receiver can produce correct default button reports when its three USB
interfaces are acquired early. In a controlled capture, issuing
`SET_PROTOCOL(1)` to interface 0 was followed by missing primary-button bits,
while motion and scrolling continued. This adapter keeps that initialization
path from running and forwards the healthy reports into macOS HID.

This identifies a specific observed trigger; the firmware's internal error has not
been inspected. See [evidence and limits](docs/design.md).

## Requirements

- macOS with the IOUSBHost user-space API and Xcode Command Line Tools.
- The known receiver descriptor layout: device revision `0100`, configuration
  length 105, three interfaces and the expected six interrupt endpoints.
  Other firmware layouts fail closed.
- Official [Karabiner VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice)
  **package 8.6.0 / driver 1.8.0**, installed and approved in System Settings.
  The installer verifies its Apple signing identity and exact version.

Local development and acceptance target Apple silicon on macOS 26.6.2.
Other hardware and macOS versions have not yet been validated.

The application code builds locally without a paid signing identity. The
official signed daemon is required to access the official driver. This project
does not change SIP or require reduced system security.

## Build and install

From this repository:

```sh
git submodule update --init --recursive
make check
sh scripts/install.sh --check
sudo sh scripts/install.sh --install
```

`make check` builds the adapter and diagnostic probe, runs offline tests and
Clang static analysis, and validates the packaging. It does not open USB or
inject mouse input. Run tests as an ordinary user, not through `sudo`.

Check startup:

```sh
sh scripts/status.sh
```

Once the service reports `STATE needs-replug` or `STATE waiting-for-receiver`,
keep the mouse in **2.4 GHz mode** and reinsert its receiver. `STATE acquired`
means USB capture succeeded. Move the mouse with all buttons released to open
the forwarding gate; `STATE forwarding` means forwarding has started.

Verify actual clicks, dragging, double-clicking, scrolling and both side buttons.
The service being loaded does not itself prove that input works. If capture
fails, inspect the status before retrying.

To distinguish missing button reports from an application's response, run the
bounded, nonexclusive observer while the adapter is forwarding:

```sh
make build/button-probe
build/button-probe --seconds 120
```

Wait for `READY`, then press and release both side buttons and the left button
as a control. HID usages 4 and 5 are the side buttons; usage 1 is the left
button. This observes only button transitions from the existing Karabiner
pointing device, without opening the receiver or injecting input. A reported
press/release proves arrival at the HID layer, not that an application acted
on it. If the left-button control produces no events, the check is inconclusive.

For a bounded foreground session instead of installation:

```sh
sudo build/mc203se-receiver --run --run-for 600
```

The official daemon must already be running, and the installed adapter must be
stopped first. Do not run two adapters simultaneously. The duration includes
time spent waiting for insertion. `build/mc203se-receiver --check` only reads the
USB registry and requires no root.

## Movement and performance

The receiver reports 16-bit X/Y displacement; Karabiner's pointing report has
8-bit axes. Values within ±127 pass through as one report. Larger displacements
are split into the smallest number of balanced reports, preserving displacement
totals and button state. Nothing is clamped or silently discarded.

Splitting can change pointer acceleration and event timing. It is not a claim
of identical feel or zero latency. There is no intentional batching delay.
The adapter stops when its outstanding daemon requests exceed the limit or
time out. A daemon response confirms enqueueing, not delivery to an application;
this budget does not bound buffers inside Karabiner or macOS.

## Remove

```sh
sudo sh scripts/uninstall.sh
```

Reinsert the receiver to restore native USB bindings. Its original button fault
may return. Uninstall removes this adapter's files and owned jobs; the official
Karabiner driver and shared data remain installed because other software may
use them. Their removal is a separate operation.

## Development

The client dependency is pinned as a Git submodule. Keep personal captures,
registry dumps, device serials, vendor installers, signing credentials and build
outputs out of Git. The historical reset probe is opt-in and is never used by
the installed service; see its [experiment card](docs/capture-reset-experiment.md).

Project code is MIT licensed. Dependencies retain their own
[licenses](THIRD_PARTY.md).

The proposed YAML configuration, physical button names, DPI investigation and
full Mac Mouse Fix 2.2.5 feature-parity criteria plus explicit native button
passthrough are recorded in
[input configuration](docs/input-configuration.md). These enhancements are not
part of the installed adapter yet.

# Validation and limitations

## Automated checks

`make -j4 check` on macOS builds with warnings as errors and runs the C++/Objective-C++ and Python suites, Clang analysis, shell syntax and plist checks. It does not open the receiver, install services or post input.

It covers report splitting and transport bounds, the production receiver owner loop with inert USB, registry, power and output, the backend session with an in-memory sender, and installer and uninstaller behavior against fake system commands. It says nothing about real USB acquisition, firmware behavior, delivery to applications, notarization or untested macOS versions.

## Hardware checks

Use an installed build and record its source revision. `sh scripts/status.sh` shows the service state; `STATE acquired lateCapture=0 nativeKept=…` in the log marks early acquisition. `build/button-probe` observes button transitions on the virtual mouse.

- **Input:** all five buttons, movement, wheel, hold/drag and double-click. A `forwarding` state alone is not evidence that buttons work.
- **Connection:** insert the receiver with the service running, and start the service with the receiver already connected.
- **Lifecycle:** repeated unplug and reinsert, sleep/wake, insertion during sleep, a boot with the receiver connected, and unplug with a button held. Watch for stuck buttons and for a need to replug.
- **Extended use:** long sessions, including under CPU load. Compare `maxEnqueueUs` and `pendingHighWater` in the backend's session summary between builds.
- **Mouse utility:** its gestures and remapping through the virtual mouse, including a gesture falling back to a plain button 4/5 click.

## Supported and verified scope

Only the `A8A5:2255` receiver in 2.4 GHz mode is supported; wired USB and Bluetooth are outside the scope. Builds target macOS 13+. Hardware checks cover Apple silicon on macOS 26 and 27: five-button input, hold/drag, double-click, wheel and hot-plug with early acquisition.

Unverified: forwarding with interface 0 only, insertion during sleep or boot on macOS 27, repeated hot-plug and sleep/wake cycles, extended use and long-term gesture use.

## Known limitations

| Limitation | Cause |
| --- | --- |
| Buttons stay dead after macOS has initialized the receiver, although movement may work | The firmware stops reporting buttons after `SET_PROTOCOL(1)`. Late capture, reconfiguration and a USB reset do not clear it; reinsert the receiver |
| A receiver connected through a FileVault boot needs one reinsertion after login | The login window's native HID initializes it before the receiver service can start |
| Acquisition can lose the race with native HID | Publication notification is early but does not guarantee that user-space opens come first |
| Gestures need other software, and Mac Mouse Fix 2.2.6 and 3.1.0 ignore the virtual mouse | It has no `Transport` property; see [design](design.md#gestures-and-scrolling) |
| The DPI switch cannot be remapped | No verified press/release reports; see [device profile](device-profile.md#dpi-investigation-boundary) |
| Pointer rate can drop to about 125 Hz although 1000 Hz is stored | The mouse stops applying its stored rate until it is switched off and on |

See the [device profile](device-profile.md) for the protocol evidence.

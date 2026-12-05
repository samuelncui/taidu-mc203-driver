# TAIDU MC203SE macOS driver

[简体中文](README.zh-CN.md)

Use the **MC203SE 2.4 GHz USB receiver** on macOS. This independent,
experimental project reads the receiver itself and forwards movement, the wheel
and the five buttons through the official signed Karabiner VirtualHIDDevice
driver. It does not flash firmware or change the mouse's saved button settings.

- [Install and start](docs/getting-started.md)
- [Troubleshoot](docs/troubleshooting.md)

Only the `A8A5:2255` receiver is supported. Wired USB and Bluetooth are outside
this adapter's scope; the DPI switch keeps its hardware behavior. Gestures,
button remapping and smooth scrolling are left to a separate mouse utility.
There is no settings GUI or released binary installer yet: installation is from
source. The service automatically attempts recovery after startup, wake and
reconnection. Recovery of a receiver already initialized by macOS and
extended-use reliability are still being validated.

For development, see [contributing](CONTRIBUTING.md). Project code is
[MIT licensed](LICENSE), with [third-party notices](THIRD_PARTY.md).
This project is unaffiliated with TAIDU, Karabiner or Mac Mouse Fix.

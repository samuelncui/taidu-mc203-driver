# Getting started

[简体中文](getting-started.zh-CN.md) · [All user guides](README.md)

## Requirements and limits

- MC203SE in **2.4 GHz mode**, with its `A8A5:2255` USB receiver. A working
  Bluetooth connection does not confirm receiver input. Wired USB is unsupported.
- macOS and Xcode Command Line Tools (`xcode-select --install` if missing).
  Full Xcode and a paid Apple Developer account are unnecessary for a local build.
  Builds target macOS 13+; hardware verification covers Apple silicon on
  macOS 26 and 27, and other combinations are unverified.
- Administrator access for installation and approval for the driver.

There is no settings GUI or released binary installer. Keep the source checkout
for updates and removal. No firmware or saved mouse settings are changed.

## Install the driver

Download the official **8.6.0** package from the
[Karabiner VirtualHIDDevice release](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice/releases/tag/v8.6.0)
and install it. This project requires package **8.6.0 / driver 1.8.0**; other
versions fail the installation check. The full Karabiner-Elements application is
not required.

Activate the installed driver as described by its
[installation instructions](../deps/karabiner/README.md#usage):

```sh
/Applications/.Karabiner-VirtualHIDDevice-Manager.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager activate
```

Approve it when macOS asks. On recent macOS versions, the control is under
**System Settings → General → Login Items & Extensions → Driver Extensions**;
otherwise follow the system prompt. The developer is Fumihiko Takayama / org.pqrs.
No SIP or reduced-security change is required.

## Build and install MC203SE

Run these commands in Terminal as your ordinary logged-in user. Only the
installation command uses `sudo`:

```sh
git clone --recurse-submodules https://github.com/samuelncui/taidu-mc203-driver.git
cd taidu-mc203-driver
make check
sh scripts/install.sh --check
sudo sh scripts/install.sh --install
```

The receiver service runs for the whole machine; it needs no per-user setup and
no Accessibility permission.

If Karabiner-Elements or other software already runs the shared Karabiner
daemon, MC203SE uses it and does not start its own. If you later remove that
software, rerun the [update](#update) steps so MC203SE starts the daemon itself.

## Connect and confirm

Keep the mouse in 2.4 GHz mode. Check readiness from the source checkout:

```sh
sh scripts/status.sh
```

Insert the receiver if it is not already connected. Release every mouse button
and move slightly. The service also attempts to acquire an already-connected
receiver and recover after wake or an output interruption. `STATE forwarding`
means input forwarding has started; verify a real click and scroll as well.
If macOS already initialized the receiver, automatic acquisition may restore
movement while buttons still fail. Save the status, then reinsert the receiver
once and verify a real click. If it still fails, report the result rather than
repeating the same procedure. See [troubleshooting](troubleshooting.md) if these
checks fail.

## Buttons, gestures and scrolling

The adapter forwards movement, the wheel and the five buttons unchanged: left,
right, wheel press, and the two side buttons as mouse buttons 4 and 5. The DPI
switch keeps its hardware behavior. Whether a side button navigates Back or
Forward is up to each app.

macOS sees this input as the Karabiner virtual mouse (vendor ID `0x16C0`,
product ID `0x27DA`), not as the TAIDU receiver. For gestures, button remapping
or smooth scrolling, use a mouse utility that accepts that virtual mouse.
Mac Mouse Fix 2.2.6 and 3.1.0 attach only to USB and Bluetooth mice and ignore
it; the [design notes](../.agents/design.md#gestures-and-scrolling) describe the
one-line change a locally built Mac Mouse Fix 2 helper needs.

## Update

Obtain the desired source revision in the same checkout and run:

```sh
git submodule update --init --recursive
make check
sh scripts/install.sh --check
sudo sh scripts/install.sh --install
```

If a preflight fails, fix the reported cause before installing. A failed
installation restores the previous receiver and restarts it. If
`scripts/status.sh` still shows `org.mc203se.adapter: not loaded` afterward,
start it with
`sudo launchctl bootstrap system /Library/LaunchDaemons/org.mc203se.adapter.plist`.
An installation interrupted by power loss is completed by running the install
command again. After a successful install, check
[connect and confirm](#connect-and-confirm); acquisition of an already-connected
receiver is attempted automatically.

## Remove

From the source checkout, run:

```sh
sudo sh scripts/uninstall.sh
```

Reinsert the receiver to restore native USB handling; the original button fault
may return. Removal preserves the shared official Karabiner driver. If other
software uses that driver, leave it installed.

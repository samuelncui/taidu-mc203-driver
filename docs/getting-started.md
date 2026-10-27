# Getting started

[简体中文](getting-started.zh-CN.md) · [All user guides](README.md)

## Requirements and limits

- MC203SE in **2.4 GHz mode**, with its `A8A5:2255` USB receiver. A working
  Bluetooth connection does not confirm receiver input. Wired USB is unsupported.
- macOS and Xcode Command Line Tools (`xcode-select --install` if missing).
  Full Xcode and a paid Apple Developer account are unnecessary for a local build.
  Builds target macOS 13+, but physical checks so far used Apple silicon on
  macOS 26.6.2; other combinations are unverified.
- Administrator access for installation, a logged-in user session, and approval
  for the driver and MC203SE Accessibility access.

There is no settings GUI or released binary installer. Keep the source checkout
for updates and removal. No firmware or saved mouse settings are changed.
Avoid configuring another mouse utility to transform MC203SE's virtual output
at the same time.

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
python3 scripts/setup-signing.py
make check
sh scripts/install.sh --check
sudo sh scripts/install.sh --install
sh scripts/session.sh enable
'/Library/Application Support/MC203SE/MC203SE.app/Contents/MacOS/mc203se' permissions
```

Signing setup creates or reuses **MC203SE Local Development** in your login
Keychain. macOS may ask you to approve code-signing trust and private-key access.
Keep this identity across updates so Accessibility permission can persist; do not
create a new certificate for each build. The private key stays in Keychain.
This local identity is separate from the official driver's signature.

Enable **MC203SE** in **System Settings → Privacy & Security → Accessibility**.
If absent, click **+** and add
`/Library/Application Support/MC203SE/MC203SE.app`.
Grant access to MC203SE itself, not just Terminal.

The receiver service is shared, but the session helper is per user. Each macOS
user who wants enhancements runs `sh scripts/session.sh enable` and grants
Accessibility in their own login session.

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
repeating the same procedure.

For configuration and enhancement status:

```sh
mc203se='/Library/Application Support/MC203SE/MC203SE.app/Contents/MacOS/mc203se'
"$mc203se" status --json
```

Check `receiver.receiver: "forwarding"`, `accessibility: true`,
`receiver.enhancements: "active"` and an empty `error`. `ok: true` alone only means
the status request succeeded. Test a left click and scroll before changing a
profile. See [troubleshooting](troubleshooting.md) if these checks fail.

## Choose a profile

On a fresh installation, the [default profile](../config/default.yaml) keeps
left, right and middle native, maps rear side to Back and front side to Forward,
and enables smooth scrolling. The rear side is nearer your palm; the front side
is nearer the wheel.

Create a working file from that profile:

```sh
cp config/default.yaml "$HOME/mc203se.yaml"
```

**For rear-side desktop gestures instead**, use this alternative:

```sh
cp config/examples/system-pointer.yaml "$HOME/mc203se.yaml"
```

That profile keeps middle native, uses a rear-side click for Mission Control,
a rear-side hold-and-move for Mission Control / Spaces, and front side for Forward.
It follows system pointer movement at gain `0.95`. While the TAIDU gesture button
is held, another mouse or trackpad can also move the gesture; button mappings and
scrolling remain specific to TAIDU.

Validate and apply your chosen working file, then wait for no pending revision:

```sh
"$mc203se" config validate "$HOME/mc203se.yaml" --json
"$mc203se" config apply "$HOME/mc203se.yaml" --json
"$mc203se" status --json
```

Changes activate when buttons, gestures and scrolling are idle. Invalid changes
leave the active configuration intact. The accepted configuration is saved in
`~/Library/Application Support/MC203SE/config.yaml` for the next login.

For future edits, copy that saved configuration to your working file first.
Edit the working copy, validate, then apply. Editing a file alone does not reload
it. Do not edit the saved startup copy directly: an invalid draft there could
prevent configuration from loading next time.

See the [configuration reference](input-configuration.md) for button swaps,
click/hold/directional bindings, scrolling speed and application exceptions.

## Update

Obtain the desired source revision in the same checkout and keep the same signing
identity. From that checkout, run:

```sh
git submodule update --init --recursive
make check
sh scripts/session.sh disable
sh scripts/install.sh --check
sudo sh scripts/install.sh --install
sh scripts/session.sh enable
```

Always disable the session, install, then enable it again: `disable` removes the
user's session job, so only `enable` restores it. Other users who are logged in
with the session enabled must also disable it before the update and enable it
afterward in their own login sessions.

The session must be stopped even for the install check. If a preflight fails,
fix the reported cause before installing; `sh scripts/session.sh enable` restarts
the existing session while you investigate. A failed installation restores the
previous app and receiver and restarts the receiver. If `scripts/status.sh` still
shows `org.mc203se.adapter: not loaded` afterward, start it with
`sudo launchctl bootstrap system /Library/LaunchDaemons/org.mc203se.adapter.plist`.
An installation interrupted by power loss is completed by running the install
command again. After a successful install, check
[connect and confirm](#connect-and-confirm); acquisition of an already-connected
receiver is attempted automatically. Normal updates do not require
resetting Accessibility. A lost or deliberately changed signing identity needs
a [separate migration](troubleshooting.md#signing-or-upgrade-errors).

## Remove

From the source checkout, run:

```sh
sh scripts/session.sh disable
sudo sh scripts/uninstall.sh
```

Other logged-in users must disable their sessions first; session jobs of users
who are not logged in are removed by the uninstaller.
Reinsert the receiver to restore native USB handling; the original button fault
may return. Removal preserves your saved YAML and the shared official Karabiner
driver. If other software uses that driver, leave it installed.

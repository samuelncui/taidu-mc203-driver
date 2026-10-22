# TAIDU MC203SE macOS driver

[简体中文](README.zh-CN.md)

A macOS driver adapter for the TAIDU MC203SE **2.4 GHz USB receiver
(`A8A5:2255`)**, with YAML button mappings, desktop actions and scrolling controls.
It forwards mouse input through the official signed Karabiner VirtualHIDDevice
driver. This is an independent, experimental project, unaffiliated with TAIDU,
Karabiner or Mac Mouse Fix.

This unreleased implementation targets the input features of **Mac Mouse Fix
2.2.5**, plus explicit native passthrough and native button interchange. The existing USB
capture/forwarding core, native button interchange, desktop/media actions and
enhanced scrolling have physical acceptance. Continuous gestures were accepted
with system-pointer input at gain 0.95. Automated tests cover configuration,
recognition and failure paths; interaction combinations and long-running/device
lifecycle behavior still need physical checks. See
[validation](docs/validation.md) and the [input feature reference](docs/input-configuration.md).

## Supported input

Only the matching receiver in 2.4 GHz mode is supported. Wired USB, Bluetooth,
other receiver layouts and other mice are outside this adapter's capture path.
DPI stays under hardware control; remapping the DPI switch is unverified and is
rejected by configuration validation. No firmware or persistent mouse settings
are written.

| Physical name | Control | Default behavior |
| --- | --- | --- |
| `left`, `right` | Main buttons | Native down/up and dragging |
| `middle` | Wheel press | Native down/up and dragging |
| `rear_side` | Side button nearer the palm | Back action |
| `front_side` | Side button nearer the wheel | Forward action |
| `dpi` | DPI switch | Existing hardware behavior |

Configuration supports single/double/triple clicks, holds after each click level,
keyboard modifiers and ordered held-button modifiers; Mission Control,
Application Windows, Show Desktop, Launchpad, Look Up, navigation, zoom, Space
switching, generated mouse clicks, keyboard shortcuts and eight Apple media/system
keys; continuous Mission Control & Spaces drag; smooth/reversed scrolling,
a direct `pixels_per_step` setting (20–80), Shift horizontal scrolling, Command
pinch zoom, and per-application scroll overrides selected under the pointer. These are the
implemented families with the validation boundaries described above; 3.x-only features
are outside the target.

## Requirements

- Xcode **Command Line Tools**; the full Xcode application and a paid developer
  identity are not required for a local build.
- Official [Karabiner VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice)
  **package 8.6.0 / driver 1.8.0**, installed and approved in System Settings.
  Installation checks the official signing identity and exact versions.
- Administrator access to install the receiver service; a logged-in user session
  and manually granted Accessibility permission for desktop actions and enhanced
  scrolling.

Development and prior physical checks used Apple silicon on macOS 26.6.2. Other
macOS versions/hardware are not physically validated. Installable local builds use
a persistent certificate in the user's Keychain; the separately installed
Karabiner DriverKit extension and daemon carry their official signature. This project does not require changing
SIP or reducing system security. There is no settings GUI.

## Build and install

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

`make check` builds `build/mc203se`, `build/MC203SE.app`, the root receiver and
button observer; runs offline tests and static analysis; and checks packaging.
Run it as an ordinary user. It does not capture USB or inject input. The installer places
the root receiver and session app in `/Library/Application Support/MC203SE`.
`session.sh enable` runs as your logged-in user and enables the session helper at
login. Follow the permissions prompt and enable **MC203SE** in **System Settings
→ Privacy & Security → Accessibility**.

Run signing setup once, without sudo. It creates or reuses **MC203SE Local
Development** in the login Keychain, trusts that certificate for code signing
only, and saves its public fingerprint in the ignored `.local-signing.mk`.
macOS may ask you to approve certificate trust and allow `codesign` to use the
private key. Keep this identity across rebuilds; setup refuses to silently replace
a missing saved identity. No private key or exported identity belongs in Git.
The self-signed identity is for local source builds, not public distribution.
Offline CI can omit setup and build ad-hoc, but the installer rejects ad-hoc apps.

Normal updates must satisfy the installed app's complete certificate-pinned
identity. Signing failures never fall back to ad-hoc. An intentional identity
migration, including the first upgrade from an older ad-hoc install, requires
`--allow-signing-change` after `--check` and `--install`. After that migration,
remove the old MC203SE entry from Accessibility, add
`/Library/Application Support/MC203SE/MC203SE.app`, and enable it once. Verify
`accessibility: true` in `status --json`. Routine updates using the same certificate
retain the same identity; toggling the old entry does not repair a signature
mismatch. The installer never resets or edits TCC permissions automatically.

For an upgrade, run `sh scripts/session.sh disable` as the logged-in user before
rerunning the installer, then enable the session again afterward.

Check both services:

```sh
sh scripts/status.sh
sh scripts/session.sh status
'/Library/Application Support/MC203SE/MC203SE.app/Contents/MacOS/mc203se' status --json
```

**Reinsert the receiver after the root service is ready.** Wait for
`STATE needs-replug` or `STATE waiting-for-receiver`, then reinsert it with the
mouse in 2.4 GHz mode. `STATE acquired` confirms capture; move with every button
released to open the forwarding gate. `STATE forwarding` confirms forwarding has
started. Service startup, wake or capture loss can require another replug; an
already-initialized receiver is not automatically recovered. See
[the USB design and evidence](docs/design.md).

## Configure

The [default configuration](config/default.yaml) keeps middle native, maps the
front side button to Forward and rear side button to Back. MMF 2.2.5 defaults
enable smooth scrolling, reverse the macOS wheel direction, and use
`pixels_per_step: 40`; Shift horizontal scrolling and Command zoom are enabled.
Adobe Photoshop/Photoshop Elements/Reader disable all three scroll features;
Preview disables smoothing only. A supplied `applications` list replaces these
defaults; `applications: []` removes them.
The CLI validates and applies a file without restarting USB acquisition:

```sh
mc203se='/Library/Application Support/MC203SE/MC203SE.app/Contents/MacOS/mc203se'
"$mc203se" config validate config/default.yaml --json
"$mc203se" capabilities --json
"$mc203se" config apply config/default.yaml --json
"$mc203se" status --json
```

`validate` checks the schema, not live permissions or application behavior.
`capabilities` and `permissions` query the running session helper, so permission
results refer to the process that actually produces actions.
`apply` checks runtime requirements; changes wait until buttons, gestures and
scrolling are idle. Check the active/pending revision in `status`. Invalid updates
leave the active configuration intact. The session saves accepted configuration
in `~/Library/Application Support/MC203SE/config.yaml`.

For a native front-side/middle swap, use
[the complete example](config/examples/native-button-swap.yaml):

```yaml
version: 1
buttons:
  front_side: {mode: button, target: middle}
  middle: {mode: button, target: front_side}
```

`mode: button` forwards the physical down/up to the named native mouse button,
including holds and dragging, with no intentional recognition wait. Targets are
resolved once, so swaps work; two sources targeting one button keep it held until
both release. `mode: passthrough` forwards the source's own native button. A native
side-button output is button 4/5; its application behavior may differ from the
Back/Forward actions. Native modes cannot also have consuming bindings or serve
as held-button modifiers.

`mode: remap` recognizes actions from the ordered input stream selected by
`gestures.motion_source`.
`middle_click` and `original_click` generate a click after recognition and do not
preserve a physical hold. A button used only as a mouse modifier has no standalone action unless one is explicitly mapped,
as in MMF 2.2.5. Supplying `bindings` replaces all built-in bindings; omitting it
retains defaults except where an explicit native mode removes them. Examples:
[native middle and app overrides](config/examples/native-middle.yaml),
[click/hold/drag and modifiers](config/examples/gestures.yaml), and
[all action families](config/examples/full-coverage.yaml).

[Directional gestures](config/examples/directional-gestures.yaml) can assign
different actions to up/down/left/right dragging. The selected action runs once
on release. Configuration validation rejects mixing these with continuous
dragging under the same trigger conditions, and rejects duplicate directions;
invalid updates keep the active configuration.

Some desktop actions use private macOS gesture/CGS APIs. Symbolic actions
**temporarily change a system hotkey binding**, restoring its prior value after
about 50 ms or on cancellation. Unavailable actions report an error instead of
substituting another function. OS-specific behavior still needs acceptance.
Avoid having another mouse utility transform the same virtual mouse output.

## Limits, diagnostics and removal

The receiver sends native mappings and private markers (HID buttons 6/7/8)
through virtual HID. It also forwards complete frames over the existing
authenticated socket for button/gesture recognition, before motion splitting.
In the default `receiver` mode, other mice and global CG movement never supply
gesture distance. `gestures.activation_counts` (default
50) and `gestures.full_swipe_counts` (default 1200) use raw counts and depend on
DPI; they do not claim MMF pointer-unit equivalence. Smaller values increase
sensitivity. Native pointer and scroll speed keep their existing paths.

The opt-in [system-pointer configuration](config/examples/system-pointer.yaml)
uses MMF's CG pointer-delta path and screen normalization. The example keeps
middle native and assigns rear-side click to Mission Control and rear-side drag
to continuous Mission Control / Spaces. `pointer_scale: 0.95`
reduces continuous-gesture input by 5%; `activation_pixels: 7` starts a drag only
after more than seven pixels. **While a TAIDU remapped button is held, another
mouse or trackpad can also move an eligible gesture.** Buttons and wheel remain
source-scoped. Each mode recognizes press, movement and release in its own
ordered stream; system mode does not add raw receiver movement a second time.

The source-scoped CGHID tap hides private markers, delivers unclaimed button
fallbacks and transforms wheel input. Anonymous buttons need an exact target
HID timestamp/button/transition match; anonymous fallback drag repair also needs
the noncoalesced flag. Other, ambiguous and unmatched events pass unchanged.
Wheel source is never inferred from X/Y. One-way, nonblocking input IPC carries
the initial baseline, button changes and receiver-mode motion with a remap button held;
unchanged ordinary movement/wheel adds no messages or acknowledgement wait.

`status --json` reports button/movement/drag observations from the selected input
stream and wheel observations from attributed system events. Observations do not prove
complete future delivery. Invalid reports, lifecycle faults and marker routing
overflow stop enhancements explicitly, balancing owned fallback output where
possible. See [validation](docs/validation.md) for completed checks and remaining
physical acceptance.

Signed 16-bit receiver motion is split into balanced signed 8-bit reports without
discarding displacement. Splitting can change acceleration and timing; there is
no claim of identical feel or zero latency. Queues and timeouts are bounded, but
daemon enqueue confirmation is not application delivery or an end-to-end latency
bound. Native mappings retain HID holds. Helper loss preserves their releases
and suppresses already-consumed sources until release; withheld clicks cannot
always be reconstructed. The tap needs Accessibility permission, one matching
virtual service and private source APIs. Tap/source failure stops new
enhancements; it cannot guarantee lossless recovery of a click already in flight.

This project has no released configuration or internal-protocol compatibility
contract. Rebuild and install the receiver and session app together.

Diagnostics use lifecycle status and aggregate counters in macOS unified logging.
There is no network telemetry or raw-key logging. Do not attach personal input
captures, device serials or private configuration to public issues. For bounded
HID button observation, see [validation](docs/validation.md).

```sh
sh scripts/session.sh disable
sudo sh scripts/uninstall.sh
```

Reinsert the receiver to restore native USB binding; the original button fault
may return. Uninstall keeps the shared official Karabiner package installed.

Project code is [MIT licensed](LICENSE). Dependencies and adapted source retain
[their notices](THIRD_PARTY.md); MMF 2.2.5 licensing does not cover later versions.
See [contributing](CONTRIBUTING.md) for checks and safe reproduction guidance.

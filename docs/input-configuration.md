# Input configuration

[Getting started](getting-started.md) · [Troubleshooting](troubleshooting.md)

Configure the mouse with YAML; no settings GUI is required. The feature baseline
is Mac Mouse Fix **2.2.5**, with native button swaps and directional actions added.
This is not a Mac Mouse Fix configuration file, and it does not provide every
feature from later MMF releases.

## Edit, validate and apply

Set the CLI path once in your Terminal session:

```sh
mc203se='/Library/Application Support/MC203SE/MC203SE.app/Contents/MacOS/mc203se'
```

Copy the saved configuration to a working file, edit that copy, then validate
and apply it. For a fresh profile, use one of the examples below instead.

```sh
cp "$HOME/Library/Application Support/MC203SE/config.yaml" "$HOME/mc203se.yaml"
"$mc203se" config validate "$HOME/mc203se.yaml" --json
"$mc203se" capabilities --json
"$mc203se" config apply "$HOME/mc203se.yaml" --json
"$mc203se" status --json
```

`validate` checks YAML and conflicting rules offline. `capabilities` checks what
the running session can provide; availability is not proof that a particular app
will respond. `apply` checks runtime requirements and waits for buttons,
gestures and scrolling to become idle. Wait until `pending_revision` is empty
and check `error`. Only an accepted, activated configuration is saved for the
next login. Invalid updates preserve the active configuration. Do not edit the
saved startup copy directly; saving a working file alone does not apply it.

Every file requires `version: 1`. Other root fields are optional:
`buttons`, `bindings`, `gestures`, `scroll`, `applications`.
Omitted settings use defaults, with two important replacement rules:

- Supplying `bindings` replaces the entire built-in Back/Forward binding list.
  `bindings: []` clears actions; it does not disable physical buttons.
- Supplying `applications` replaces all built-in application exceptions.
  `applications: []` removes them.

Unknown or duplicate fields, YAML anchors, aliases, tags and merge keys are
rejected. This unreleased schema does not accept older field aliases.

## Physical buttons and native mapping

| Name | Physical control | Default |
| --- | --- | --- |
| `left` | Left main button | Native |
| `right` | Right main button | Native |
| `middle` | Wheel press | Native |
| `rear_side` | Side button nearer your palm | Back action |
| `front_side` | Side button nearer the wheel | Forward action |
| `dpi` | Speed/DPI switch | Hardware DPI change |

| `buttons` mode | Behavior |
| --- | --- |
| `passthrough` | Preserve that button's native press, hold, drag and release |
| `button` with `target` | Send the same physical press/release as another native button |
| `remap` | Recognize actions from `bindings`; middle and side buttons only |
| `hardware` | DPI only; keeps the existing hardware behavior |

Native targets can be `left`, `right`, `middle`, `rear_side` or `front_side`.
Left/right sources support native modes only. DPI cannot be a target or an
action source; DPI remapping has not been established for this mouse.

For example, swap front side and middle while retaining holds and dragging:

```yaml
version: 1
buttons:
  front_side: {mode: button, target: middle}
  middle: {mode: button, target: front_side}
```

Targets are resolved once, so this is a swap rather than a mapping loop. Two
physical buttons targeting the same native button keep it down until both are
released. Explicit native modes cannot also have action bindings or act as
held-button modifiers. A native mode removes that button's built-in action
when `bindings` is omitted.

A native side-button output is mouse button 4/5. Whether it navigates is up to
the app. Use the `back` / `forward` actions for navigation. Likewise, use
`passthrough` for an ordinary middle hold; `middle_click` and `original_click`
generate clicks after recognition and do not preserve a physical hold.

## Click, hold and drag bindings

A binding's source is `middle`, `rear_side` or `front_side`. It implies `remap`
for that button unless an explicit native mode conflicts. Example: middle short
click plus hold and continuous desktop drag, with side navigation retained:

```yaml
version: 1
bindings:
  - {button: middle, trigger: click, action: middle_click}
  - {button: middle, trigger: hold, action: mission_control}
  - {button: middle, trigger: drag, action: mission_control_spaces}
  - {button: rear_side, trigger: click, action: back}
  - {button: front_side, trigger: click, action: forward}
```

| Field | Values and meaning |
| --- | --- |
| `button` | Physical source name, required |
| `trigger` | `click`, `hold` or `drag`, required |
| `clicks` | `1`–`3`, default `1`; for hold/drag, hold the last press of the sequence |
| `modifiers` | Keyboard conditions: `shift`, `control`, `option`, `command`, `fn` |
| `held` | Up to two other middle/side buttons, in press order, each with optional `clicks` |
| `action` | Action name or keyboard shortcut object, required |
| `direction` | `up`, `down`, `left`, `right`; discrete drag actions only |

Exact keyboard/held-button conditions take priority, with an unmodified rule as
fallback. For a double-click-and-hold, click once, then press again and keep it
down. The recognition interval is fixed at 0.25 seconds; it is not a YAML setting.
Higher click-count bindings can delay a lower-count click while the recognizer
waits. Native passthrough and native swaps have no intentional recognition wait.
A hold recognized before movement prevents that press becoming a drag.

`held` order matters. For example, this shortcut requires holding rear side
before clicking front side with Shift:

```yaml
version: 1
bindings:
  - button: front_side
    trigger: click
    modifiers: [shift]
    held: [{button: rear_side}]
    action: {type: keyboard_shortcut, key: a, modifiers: [command]}
```

The modifier button is consumed by the combination. A button used only as a
mouse modifier has no standalone action unless you also map one. The trigger
cannot appear in `held`, and held buttons must be distinct.

### Different actions by direction

For discrete directions, hold, move beyond the activation threshold, then
release to run one action. This complete example uses the default receiver
threshold of more than 50 raw movement counts:

```yaml
version: 1
bindings:
  - {button: middle, trigger: click, action: middle_click}
  - {button: middle, trigger: drag, direction: up, action: mission_control}
  - {button: middle, trigger: drag, direction: down, action: application_windows}
  - {button: middle, trigger: drag, direction: left, action: back}
  - {button: middle, trigger: drag, direction: right, action: forward}
  - {button: rear_side, trigger: click, action: back}
  - {button: front_side, trigger: click, action: forward}
```

The first qualifying direction locks; the larger axis wins, horizontal on a tie.
It does not change when you reverse direction. An unmapped direction produces
no action or fallback click. Releasing a required modifier or cancellation
abandons the pending directional action.

Continuous `mission_control_spaces` dragging has no `direction` and follows
movement before release. A configuration cannot combine it with discrete
directions under the same button, click count, keyboard modifiers and ordered
held-button conditions. Duplicate conditions/directions are also rejected, with
the conflicting rule identified. Different modifier conditions may use different
styles.

## Actions

| Action | Result |
| --- | --- |
| `mission_control` | Open Mission Control |
| `application_windows` | Show windows of the current application |
| `show_desktop` | Show Desktop |
| `launchpad` | Invoke Launchpad where available |
| `look_up` | Look up content under the pointer, if supported by the app |
| `smart_zoom` | Toggle app-supported smart zoom |
| `back`, `forward` | Navigate backward/forward in a supporting app |
| `space_left`, `space_right` | Switch one desktop left/right |
| `middle_click` | Generate a middle click |
| `original_click` | Generate a click of the binding's physical source button |
| `keyboard_shortcut` | Send the configured key and modifiers |
| `brightness_down`, `brightness_up` | Display brightness keys |
| `previous_track`, `play_pause`, `next_track` | Media keys |
| `mute`, `volume_down`, `volume_up` | Audio keys |
| `mission_control_spaces` | Continuous vertical Mission Control / horizontal desktop gesture; drag only |

Keyboard shortcuts use an object, for example
`{type: keyboard_shortcut, key: a, modifiers: [command, shift]}`.
`key` accepts one printable character available in the current keyboard layout,
`f1`–`f20`, or `return`, `tab`, `space`, `delete`, `escape`, `left`, `right`, `up`,
`down`, `home`, `end`, `page_up`, `page_down`, `forward_delete`.
Shortcut modifiers use the same five names as binding conditions. `key` and
shortcut `modifiers` are valid only for `keyboard_shortcut`.

Actions depend on macOS, the active app and sometimes hardware. An unavailable
action reports an error rather than substituting another. Check `capabilities`
and then try it in an appropriate app. Some desktop actions briefly reserve a
system shortcut and restore its previous setting; avoid pressing that same
shortcut simultaneously.

## Gesture sensitivity

These settings affect gesture recognition or continuous gesture travel, not
ordinary cursor or scroll speed. Choose one motion source:

| Setting | Default | Meaning |
| --- | --- | --- |
| `motion_source` | `receiver` | TAIDU-only raw movement, or opt-in `system_pointer` |
| `activation_counts` | `50` | Receiver mode: start after either axis exceeds this many counts; integer 1–10,000 |
| `full_swipe_counts` | `1200` | Receiver mode: horizontal full-swipe distance; integer 50–1,000,000, greater than `activation_counts` |
| `activation_pixels` | `7` | System-pointer mode: start after either axis exceeds this distance; integer 1–10,000 |
| `pointer_scale` | `0.95` | System-pointer continuous gesture gain; greater than 0 and at most 10 |

Receiver counts depend on mouse DPI. Smaller distances increase sensitivity;
receiver distances do not control system-pointer mode. Both activation
thresholds use strict **greater than**, not greater than or equal.

For movement close to MMF's pointer-based feel, use:

```yaml
version: 1
gestures:
  motion_source: system_pointer
  activation_pixels: 7
  pointer_scale: 0.95 # 1 is reference gain; 0.95 reduces gesture input by 5%.
bindings:
  - {button: rear_side, trigger: click, action: mission_control}
  - {button: rear_side, trigger: drag, action: mission_control_spaces}
  - {button: front_side, trigger: click, action: forward}
```

System-pointer mode follows macOS-processed movement. **While a TAIDU gesture
button is held, movement from another mouse or trackpad can also drive the
gesture.** Buttons and scrolling remain specific to TAIDU. The gain describes
input scaling, not a guaranteed on-screen animation-to-cursor speed ratio.

## Scrolling

```yaml
version: 1
scroll:
  smooth: true
  reverse: true
  pixels_per_step: 40 # Normal base value; lower is slower, higher is faster.
  horizontal_modifier: true # Shift + wheel scrolls horizontally.
  zoom_modifier: true # Command + wheel sends pinch zoom to supporting apps.
```

| Setting | Default | Meaning |
| --- | --- | --- |
| `smooth` | `true` | Smooth wheel movement with acceleration and deceleration |
| `reverse` | `true` | Invert the direction macOS supplies, including its Natural Scrolling setting |
| `pixels_per_step` | `40` | Base pixels per wheel step; integer 20–80, used only with `smooth: true` |
| `horizontal_modifier` | `true` | Shift temporarily changes vertical wheel movement to horizontal |
| `zoom_modifier` | `true` | Command temporarily changes wheel input to pinch zoom |

40 is the MMF 2.2.5 base value, not a 1–7 speed preset. For example, try 30 for
slower smooth scrolling or 50 for faster scrolling. Acceleration and inertia
change actual travel; each step does not always move exactly that many pixels.
With smoothing disabled, `pixels_per_step` does not rescale native wheel input.
Command zoom takes priority over Shift scrolling if both are held. Pinch zoom
is app-dependent; it is not the browser's Command-plus/minus keyboard shortcut.

## Application exceptions

Scroll exceptions select the application **under the pointer**, using its exact
bundle ID. As in MMF 2.2.5, the application is chosen when a scroll sequence
starts (a gap over 0.13 s) and kept for that sequence. They can override only `smooth`, `horizontal_modifier` and
`zoom_modifier`; scroll speed and reversal remain global. For example:

```yaml
version: 1
applications:
  - bundle_id: com.apple.Terminal
    smooth: false
    horizontal_modifier: false
    zoom_modifier: false
```

This list replaces all built-in exceptions. Omitted fields in an entry inherit
the global scroll settings. By default Photoshop, Photoshop Elements and Adobe
Reader disable smoothing, Shift scrolling and Command zoom; Preview disables
only smoothing. Use `applications: []` for the global settings in every app.

## Complete examples

- [Default profile](../config/default.yaml): native middle, side navigation, annotated scroll settings.
- [Rear-side system-pointer gestures](../config/examples/system-pointer.yaml): click Mission Control, drag Mission Control / Spaces.
- [Native button swap](../config/examples/native-button-swap.yaml): front side ↔ middle with real holds.
- [Click, hold, drag and modifiers](../config/examples/gestures.yaml).
- [Directional actions](../config/examples/directional-gestures.yaml).
- [Native middle and an app exception](../config/examples/native-middle.yaml).
- [Schema coverage](../config/examples/full-coverage.yaml): demonstrates action syntax, not a recommended everyday profile or a claim of full physical acceptance.

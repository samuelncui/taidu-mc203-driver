# Physical controls and configurable input

Status: unreleased source implementation with partial physical acceptance.
Prior installed-build checks cover YAML changes, default input and front-side/
middle interchange. The raw-report gesture and scroll paths still require
physical acceptance; see the [acceptance matrix](validation.md). The target is
Mac Mouse Fix **2.2.5** input features plus explicit native passthrough, button
interchange and directional actions. Configuration uses a file and CLI, with no settings UI.

The upstream reference is Mac Mouse Fix 2.2.5, build 7631, source
`c4340078240f19e3ad457de8289179c5a7c096ed`. The 3.1.0 differences below use
`603646cdb5200eb9d0db0afdb5967c7ec41c5de0`. They are reference material outside
the selected scope, not additional acceptance requirements or 2.x behavior.

## MC203SE physical names

The receiver profile owns physical-name-to-report translation. Users and agents
configure names, not USB bit numbers. This table describes the official default
mapping; a deliberately changed hardware mapping is not the same profile.

| Name | Physical control | Default hardware mapping | Evidence |
| --- | --- | --- | --- |
| `left` | Main left button | Button 1, mask `0x01` | Vendor profile; raw press/release observed |
| `right` | Main right button | Button 2, mask `0x02` | Vendor profile; raw press/release observed |
| `middle` | Press the wheel | Button 3, mask `0x04` | Vendor profile; raw press/release observed |
| `rear_side` | Side button nearer the palm | Button 4, mask `0x08` | Vendor profile and physical diagram |
| `front_side` | Side button nearer the mouse front/wheel | Button 5, mask `0x10` | Vendor profile and physical diagram |
| `dpi` | Speed/DPI switch | Sixth vendor action slot: `21 55 00 00` | Default action is DPI Loop +; remapping the physical key is unverified |

The two side usages have balanced real HID press/release observations. The
physical order from the vendor diagram was subsequently confirmed during v0.2
acceptance: rear-side Back and front-side Forward both worked in the browser.
The requested defaults are `front_side` → forward and `rear_side` → back.
Both reference MMF versions exclude the main left/right buttons from remapping;
preserving their ordinary behavior is consistent with parity.

The stored receiver report descriptor declares **16 button bits** followed by
signed 16-bit X/Y and signed 8-bit wheel/pan. This does not prove 16 physical
buttons exist. Current `ReceiverState` and `InputGate` accept only bits 0–4;
`receiver.mm` owns all three interfaces but reads only endpoint `0x81`.
Consequently the existing five-button observer cannot establish that the DPI
switch sends no input.

## DPI investigation and experiment gate

Static evidence from the user-supplied MC203SE 1.3.1 package:

- Product selection maps MC203SE to `mouse_info_m9`, webpack module 5222/chunk
  222. That profile has five `keysLayout` entries and five default key mappings.
  Side-button dots are `(72,119)` for forward and `(72,179)` for backward.
- `getMouseKeys` parses five slots; `setMouseKeys` replaces five slots. The full
  write template fixes bytes 28–31 to `21 55 00 00`. The shared action table
  labels this action DPI Loop +. The official UI therefore does not offer a
  remapping control for the physical DPI switch.
- The callback handles payload `data[0] == 0xfa` as a state notification:
  DPI index is `data[8] - 1`, report-rate index is `data[9] - 1`. The FF01/10
  collection has report ID `0xf0`. A raw `f0 fa ...` frame is inferred from
  that framing, not yet observed in a dedicated DPI-button capture. A changed
  DPI index is not a physical press/release and cannot implement hold or drag.
- The sixth-slot candidate `10 00 68 00` follows the vendor keyboard-action
  layout and its `KC_F13 = 0x68` constant. No direct F13 profile entry was found;
  this is a derived candidate, not proof that firmware applies it to this key.

Conclusion: **official UI support is absent; firmware remappability is unknown**.
There is a specific experiment worth preparing. Do not infer success from a
successful write or matching readback alone.

| Experiment field | Requirement |
| --- | --- |
| Prerequisites | Dedicated bounded diagnostic path owns the existing receiver safely, reads `0x81/0x82/0x83`, and distinguishes full raw reports from virtual output. It tolerates unassigned button bits in observation without forwarding them as arbitrary clicks or stopping the ordinary mouse path. Current production observer does not meet this gate. |
| Baseline | Read and save the **current** full mapping and DPI settings, validate response framing, and establish that normal control reports are received. Do not use the old backup as a substitute for a fresh read. Mark one physical DPI press/release, checking full button mask, auxiliary reports and state notifications. |
| Single changed variable | Only the sixth action slot, bytes 28–31 of the current 64-byte mapping write, changes from the observed original to candidate `10 00 68 00`. All other mapping/configuration bytes are preserved. No firmware write, protocol switch or reset. |
| Required observation | After readback, one physical DPI press produces keyboard report ID 1 with usage `0x68` in its key array; release produces a corresponding report without that usage. Check whether DPI still changes independently. The report is observed, not forwarded as a shortcut to applications. |
| Success | Repeated complete down/up cycles track this physical key; the other keys work; the default DPI action is displaced if that is the requested behavior. Only then may `dpi` be exposed as remappable. |
| Negative or inconclusive | Rejected write, readback mismatch, only a state notification, or an unresponsive control path are different outcomes. No event with a healthy control path only rejects this candidate under this state; it does not prove all firmware solutions impossible. |
| Restore/stop | Restore the freshly saved full mapping and any changed DPI selection; read back and verify. Stop on disconnect, descriptor change, failed control read or timeout. An interrupted restoration is explicitly unresolved and takes priority next time. |

Reading the auxiliary endpoints is a transport change and must be prepared and
reviewed before requesting another physical test. Do not repeatedly ask for
five-button tests that cannot see the sixth-slot outcome. A hardware-remap mode,
if verified, is an explicit installation/configuration transition; ordinary
YAML action edits should not rewrite device memory.

Package provenance (no installer, extracted code, device serials or personal
captures are included in this repository):

| Artifact | SHA-256 |
| --- | --- |
| MC203SE 1.3.1 installer | `27e04afe8b9e88fda4e5e7e7c70c82f11e90af5ca3d97b57e583de047ef084c0` |
| Embedded `MC203SE.exe` | `c0880d03d2893d6bfd666edce09e068694e1864f39cf5d28e2c800459b7daa97` |
| `222.d3915e61e8a4c719.js` (physical profile) | `bbc01a097367985a85d09a92065470df1edd4368251bc63031abb52df460cdfc` |
| `515-8a4605e1a14e9f06.js` (product/protocol/action tables) | `48cdaed7f8ba7d206b2851be12e8914b242a57c50a894532618063b764871a5b` |

The installer was extracted as data using 7-Zip. Tauri assets were decoded with
Brotli from the embedded executable. No vendor executable was run. Temporary
extracts and the downloaded extractor were deleted after inspection.

## 2.2.5 input feature target

Every row is required for the baseline. Concrete implementations and offline
tests exist; desktop/application behavior has not yet been accepted. Menus,
configuration and consumers were inspected together; commented-out entries are
not treated as features. The tests distinguish pure recognition/math, real local
control IPC and pointer-event fixtures, and actual operating-system behavior.

| Category | Required behavior | Acceptance detail |
| --- | --- | --- |
| Click triggers | Single, double and triple click | Resolve competing mappings using the actual click sequence; do not add the full multi-click wait when no higher-level mapping needs it. |
| Hold triggers | Press-and-hold after one, two or three clicks | Correct cancellation/release; upstream timers are fixed at 0.25 s rather than user-facing settings. |
| Keyboard preconditions | Modifier combinations | Match the normalized modifier set, filter Caps Lock as upstream does, and retain the no-modifier fallback. |
| Mouse preconditions | One or more held buttons, each with a click level | Preserve press order; a button consumed as a modifier must not additionally run its standalone click. |
| System/window actions | Mission Control, Application Windows, Show Desktop, Launchpad, Look Up | Actual system behavior on the target macOS; unavailable actions must report unavailable rather than silently substitute. |
| Navigation/zoom | Back, Forward, Smart Zoom, Move Left/Right a Space | Navigation swipe and touch zoom semantics are distinct from a fixed keyboard shortcut. |
| Mouse output | Middle Click; original triggering button click through the Option menu | Preserve complete output press/release. This is different from forwarding the original physical hold. |
| Keyboard output | Custom key plus modifiers | Respect keyboard layout and live modifier state; balanced release on completion/cancellation. |
| Apple function keys | Brightness down/up, previous track, play/pause, next track, mute, volume down/up | All eight actions, including the alternative menu choices. |
| Continuous drag | Mission Control & Spaces | Up/down control Mission Control/Application Windows; left/right control Spaces, with continuous begin/change/end/cancel semantics. |
| Global wheel | Smooth on/off, reverse direction, speed | Use direct `pixels_per_step` 20–80 (default 40), ordinary wheel behavior and display-frame smoothing. |
| Wheel modifiers | Shift → horizontal scroll; Command → pinch zoom | Work through both smooth and rough paths, including modifier changes and cancellation. |
| Application overrides | Per-bundle-ID smooth, horizontal-modifier and zoom-modifier enablement | Select the application under the pointer, not automatically the foreground app; exact match and default fallback. |
| Native paths | Unmapped buttons, main left/right, continuous scroll and unrelated senders | Avoid double scrolling/injection and preserve other mice and the trackpad. |

Source anchors at the fixed 2.2.5 revision:

- [Action and drag menus](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/App/RemapTable/RemapTableTranslator.m#L80), including the Option alternatives and eight function keys.
- [Button recognition](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Buttons/ButtonTriggerGenerator.m#L144) and [left/right input exclusions](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Buttons/ButtonInputReceiver.m#L25).
- [Modifier composition](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Modifiers/ModifierManager.m#L226) and [mapping fallback/override](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Utility/Utility_Transformation.m#L132).
- [Global scroll controls](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/App/AppDelegate.m#L322), [application override columns](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/App/Overrides/OverridePanel.m#L58) and [application-under-pointer selection](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/Config/ConfigFileInterface_Helper.m#L103).

Hidden but consumed smoothing/friction/acceleration parameters should remain
internal unless exposing one serves a real requirement. Dead settings and
placeholder effects must not become accepted YAML that does nothing. In 2.2.5,
arbitrary click-and-scroll bindings, Scroll & Navigate drag, fake middle drag,
arbitrary macros and keyboard-only drag are not public supported features.

## Scroll configuration and gesture units

```yaml
version: 1
scroll:
  smooth: true
  reverse: true # Invert the system wheel direction / 反转系统滚轮方向
  # Base pixels per detent; smaller is slower. Smooth mode only.
  # 每格基础像素；越小越慢，仅用于平滑滚动。
  pixels_per_step: 40
  horizontal_modifier: true # Shift → horizontal / 横向
  zoom_modifier: true # Command → pinch / 双指缩放
```

`pixels_per_step` accepts any integer from **20 to 80**, with **40** as the MMF
2.2.5 default. It is the base pixel buffer added per incoming wheel event in
smooth mode, using the event's direction rather than its accelerated magnitude.
Consecutive-event acceleration and the inertia tail add travel, so it is not a
fixed final pixel distance per physical detent. With `smooth: false` this setting
does not scale the wheel: the original system event retains its acceleration and
fractional deltas, with configured direction/axis changes. `reverse: true`
inverts the already system-processed wheel direction, including natural scrolling.

默认开启平滑、反向滚动、Shift 横向和 Command 缩放。`pixels_per_step` 为 20–80 的整数，
默认 40；它只控制平滑路径的每格基础像素，加速与惯性会增加实际距离，不是每格最终位移。
关闭平滑时保留系统加速与小数滚动量，此设置不缩放普通滚轮事件。

Default application overrides follow the effective MMF 2.2.5 defaults:
Photoshop (`com.adobe.Photoshop`), Photoshop Elements
(`com.adobe.PhotoshopElements`) and Reader (`com.adobe.Reader`) disable smoothing,
Shift horizontal and Command zoom; Preview (`com.apple.Preview`) disables only
smoothing. An omitted `applications` list retains them; a supplied list replaces
them and `applications: []` removes them. Overrides select the exact bundle ID
under the pointer; an unknown application uses global settings. They can override
only `smooth`, `horizontal_modifier` and `zoom_modifier`.

Smoothing advances once per measured display frame: a 90 ms integer-buffer
phase followed by Euler friction with coefficient 2.3 and depth 1. Ordinary
smooth wheel events have both scroll and momentum phase fields set to zero;
Command pinch has begin/change/end/cancel phases. Command takes precedence over
Shift; pressing it discards buffered scrolling, while releasing it ends pinch
and lets remaining animation scroll normally. Detailed arithmetic and source
anchors are in [effects provenance](../compat/mac-mouse-fix/effects-provenance.md).

Gesture distance has its own configuration, independent of scroll settings:

```yaml
gestures:
  motion_source: receiver
  activation_counts: 50
  full_swipe_counts: 1200
```

Both values use **TAIDU receiver raw X/Y counts**, before macOS pointer processing.
`activation_counts` accepts integers from **1 to 10000** and sets the accumulated
movement threshold for a continuous or directional drag. Activation requires
`max(abs(total_x), abs(total_y)) > activation_counts`; equality does not activate. Its default
**50** is a project choice. MMF 2.2.5's inactive raw-input branch also used 50;
this is not an equivalence to its active path's processed pointer units.
`full_swipe_counts` accepts integers from **50 to 1000000** and defaults to
**1200**, a starting raw distance for a full horizontal continuous swipe.
`activation_counts` must be less than `full_swipe_counts`. The section and each
field are optional; omitted fields keep these defaults. Unknown fields and
alternate names are rejected; the schema version remains 1.

Smaller activation values make a drag easier to start; smaller full-swipe values
make continuous horizontal swipes more sensitive. Both distances depend on
mouse DPI and should be tuned for the hardware setting. Ordinary cursor motion
and scrolling retain their own paths and speeds. The first movement crossing
the activation threshold selects the dominant axis (horizontal on a tie).

手势使用接收器原始计数，不是经过系统处理的指针单位。`activation_counts` 默认为 50，
范围 1–10000；`full_swipe_counts` 默认为 1200，范围 50–1000000，且前者必须小于后者。
50 是本项目的起点，不能据此声称与 MMF 的指针阈值等价；1200 是完整横向连续滑动的
初始距离。数值越小越灵敏，实际手感随鼠标 DPI 改变；普通光标和滚动速度不受影响。

For pointer-relative gestures, opt in with the
[system-pointer example](../config/examples/system-pointer.yaml):

```yaml
gestures:
  motion_source: system_pointer
  activation_pixels: 7
  pointer_scale: 0.95
```

This mode uses CG pointer deltas, the same input as MMF 2.2.5. Activation is
strictly greater than `activation_pixels` (integer 1–10000, default 7).
`pointer_scale` is a finite decimal greater than zero and at most 10; 1 is the
MMF gain and 0.95 reduces continuous-gesture input by 5%. Both axes use MMF's
unique-Spaces factor divided by main-screen width plus 63. Raw-count settings
do not scale this mode. Directional drags use the pixel activation threshold;
the scale applies only to continuous `mission_control_spaces` output.

**Motion is global while a source-verified TAIDU remapped button is held.**
Another mouse or trackpad can therefore move an eligible TAIDU gesture during
that interval. Foreign buttons and wheel events are not remapped. Press,
movement and release recognition share CG ordering; raw reports cannot add
distance or invent a system-mode transition. Raw edges authorize the matching
CG marker; queued CG inputs retain order/time until that edge arrives. Pending
transitions block configuration changes. Shutdown cancels pending releases.
Outside the held interval, global
movement does not enter recognition. Keep `motion_source: receiver` for strict
motion isolation. The default remains receiver mode with native middle.

系统模式按系统位移计算，`pointer_scale: 0.95` 表示把 MMF 的连续手势输入降低 5%。
按住 TAIDU 手势键时，其他鼠标或触控板的移动也可能推动该手势；其他设备的按键和
滚轮不参与映射。上下动画由 Dock 解释，输入比例不等于每帧画面位移的精确比例。

## Project extension: actions by drag direction

The [directional gesture example](../config/examples/directional-gestures.yaml)
binds four different actions to middle-button drags. Add `direction: up`, `down`,
`left` or `right` to a `trigger: drag` binding. These bindings accept discrete
actions, including a keyboard shortcut, but not `mission_control_spaces`.

The first movement crossing the selected source's activation threshold
raw-count threshold locks the dominant direction (horizontal on a tie).
The action runs once when the physical
button is released; later movement does not change the selected direction or
repeat the action. An unconfigured direction consumes the gesture without an
action or fallback click. Below the threshold, ordinary click/hold arbitration
still applies; an already recognized hold prevents a later drag. Pointer motion
continues normally. Switching to different binding conditions, releasing a
required modifier, consuming the button in another action, ownership handoff
or cancellation discards a pending directional action.

Without `direction`, `drag` retains continuous `mission_control_spaces` tracking.
For the same button, click level, keyboard modifiers and ordered held-button
conditions, configuration validation rejects:

- Continuous dragging combined with any directional binding.
- Two bindings for the same direction.

The error identifies both YAML binding paths and line numbers. `config apply`
rejects such updates before contacting the running service; receiver-side
validation also retains the active configuration. Different buttons, click
levels or modifier conditions can select different modes. An exact modifier
context selects its entire drag group; missing directions do not borrow a
binding from the unmodified fallback group. Click and hold bindings can coexist
with either drag mode because the recognizer arbitrates those triggers.

四方向自定义属于本项目扩展：识别方向后松开执行一次；原有连续拖动则实时控制系统动画。
同一按键、点击次数与修饰条件下，两种模式不能混用，同一方向也不能重复绑定。
配置冲突会报出两条规则的位置，并保留正在运行的配置。

## Project extension: explicit native passthrough

In addition to 2.2.5 parity, a supported physical button can explicitly retain
its ordinary behavior. In particular, `middle` can select a special action or
native passthrough:

```yaml
buttons:
  middle:
    mode: passthrough
```

Passthrough forwards the actual down and up through the existing virtual-HID
path, including a sustained press and movement while held. It adds no intentional
click/hold recognition delay, substitutes no action and generates no extra click.
It does not mean releasing the physical USB interface back to the macOS driver.
Whether middle-drag has an application effect remains up to the application.

This is distinct from the 2.2.5 **Middle Click** action, which generates a click
after a trigger is recognized. Explicit passthrough overrides a button's built-in
action default; unclaimed inputs can retain ordinary input through tap rewriting.
Reject configuration that claims the same input for both passthrough and a consuming click/hold/drag
rule: a later gesture cannot retract an already-delivered native button-down.
The policy also applies to `front_side` and `rear_side`; native side-button output
does not itself guarantee application Back/Forward behavior. Hardware DPI stays
unchanged and is not treated as a native mouse button without further evidence.

## Project extension: native button interchange

`mode: button` selects a native output while retaining physical down/up, hold
and drag. For example, swap front-side and middle without converting either
physical hold into a generated click:

```yaml
version: 1
buttons:
  front_side: {mode: button, target: middle}
  middle: {mode: button, target: front_side}
```

All five verified physical buttons can target any of the same five native
outputs, including main left/right. Targets resolve once, so a swap does not
recurse. When two physical buttons target one output, that output remains down
until both release. A native side output is HID button 4/5; it is distinct from
a Back/Forward gesture action. Explicit native modes remove the corresponding
default action and conflict with consuming bindings/held-button preconditions.
Neither `dpi` as a source nor as a target is accepted without hardware evidence.

Tests exercise all 25 source/target pairs, simultaneous swaps, shared targets,
press/release identity and fallback after helper loss. Configuration changes
wait for release; source identities, rather than mapped output bits, determine
which held inputs must stay suppressed during fallback.

## 3.1.0 differences (reference only, outside scope)

| Feature | Difference from 2.2.5 |
| --- | --- |
| Button plus scroll | Fully connected trigger, including multi-click and modifier preconditions. Actions: Desktop & Launchpad, Move Between Spaces, Zoom, Horizontal, Rotate, Swift and Precise scrolling. |
| Scroll & Navigate drag | Continuous two-finger style scrolling and application navigation. |
| Scroll options | Off/Regular/High smoothness; Trackpad Simulation; macOS/Low/Medium/High speed; precision option. Experimental Low smoothness is hidden in release builds. |
| Wheel modifier configuration | Editable modifier sets for horizontal, zoom, swift and precise; defaults Shift/Command/Control/Option. |
| Drag pointer lock | Exposed setting for locking the pointer during modified drag. |
| Mouse click output | Additional left/right output actions; left/right input remapping remains excluded. |
| Per-app profiles | 3.x does not expose the 2.x application override UI. Preserve the user's needed 2.x capability rather than describing it as a 3.x addition. |

Evidence: [3.1.0 menus](https://github.com/noah-nuebling/mac-mouse-fix/blob/603646cdb5200eb9d0db0afdb5967c7ec41c5de0/App/UI/Main/Tabs/ButtonTab/RemapTable/RemapTableTranslator.m#L74),
[scroll controls](https://github.com/noah-nuebling/mac-mouse-fix/blob/603646cdb5200eb9d0db0afdb5967c7ec41c5de0/App/UI/Main/Tabs/ScrollTabController.swift#L17),
[pointer lock](https://github.com/noah-nuebling/mac-mouse-fix/blob/603646cdb5200eb9d0db0afdb5967c7ec41c5de0/App/UI/Main/Tabs/ButtonTab/Options/ButtonOptionsViewController.swift#L19),
and [3.0 feature introduction](https://github.com/noah-nuebling/mac-mouse-fix/releases/tag/3.0.0).
The hidden Pointer tab and commented-out App Switcher action are not public
features. The 3.1.0 release repairs OS-specific three-finger gesture simulation;
behavior must be tested against the target macOS, not inferred from compilation.

## Configuration and execution contract

Use one versioned YAML file in the current user's application-support directory.
The device profile resolves `front_side`, `rear_side`, `middle` and `dpi`;
unsupported `dpi` remapping returns a capability error until the experiment
above establishes support. Preserving hardware DPI remains the default. The
project is unreleased and retains no old configuration or internal-protocol
compatibility path.

Represent bindings as fixed records of trigger, keyboard/ordered-button
preconditions and semantic action. A simple `button: action` dictionary alone
cannot express the required multi-click, hold and modifier behavior. Keep scroll
settings and per-application overrides as separate typed sections. Do not expose
raw USB commands, CGEvent field numbers or executable scripts in YAML.

`config validate FILE --json`, `config apply FILE --json`, `capabilities --json`
and `status --json` are implemented CLI interfaces. Validation rejects duplicate
and unknown fields, invalid trigger/action combinations and ambiguous rules;
apply also checks runtime prerequisites. Schema validity alone is not proof of
action availability or application behavior. YAML parsing
occurs on configuration load only. Parse and resolve into an immutable bounded
runtime structure; switch after current button/gesture/momentum activity ends.
Status identifies active and pending revisions, and an invalid update keeps the
active configuration unchanged. The receiver prepares a switch at idle, pauses
new transformations while the session drains its gesture/scroll state, and
commits only with buttons released. Ordinary native input continues during this
exchange. Applying a configuration does not restart USB acquisition.

The existing root capture path owns device validation and ordinary forwarding.
Receiver mode recognizes button and drag gestures from complete, ordered reports
from the TAIDU receiver. System-pointer mode instead recognizes source-verified
TAIDU marker transitions and held-interval global movement in one CG stream. The
continuous Dock output combines selected-axis movement once per session tick
(approximately 120 Hz), preserving total displacement and flushing before
release. It does not post two synthetic events for every raw USB movement report.
Cancellation discards unrendered motion; ordinary native HID movement is unchanged.
The session also owns desktop actions, modifiers, application selection and
Accessibility permission. System wheel input remains a separate exact-sender
path and cannot borrow gesture-motion evidence to establish its source.
`input_observations` records input separately from configuration activation;
see the transport and cancellation boundaries in
[design](design.md#input-provenance-and-interaction-cancellation).
No synchronous file access, YAML parse, application query or cross-process wait belongs in the USB callback. Continuous
gesture output may require asynchronous updates, but ordinary reports do not
require a round trip. Keep root's control channel limited to validated policy
and bounded messages from the authorized user session.

Enhancement failure should stop new transformations and retain ordinary input
where possible. A swallowed click cannot always be reconstructed, and a crash
of code sharing the USB process can still interrupt capture. Test these limits;
do not advertise unconditional lossless recovery. MMF must not also transform
the same output stream when built-in enhancements are enabled.

## Delivery and validation

Implementation can be incremental; completion requires every 2.2.5 parity row
and the native passthrough/interchange extensions, not merely schema acceptance. Maintain one
acceptance matrix with separate states for schema support, offline behavior,
real macOS output and user-visible application behavior. No-op implementations
must fail capability validation.

- Test unconfigured input equivalence, multi-click/hold/drag arbitration,
  ordered button modifiers, rule precedence and configuration changes during
  held input. Verify all generated button/key/gesture lifecycles are balanced.
- Test explicit middle passthrough with a click, sustained press and drag:
  original down/up order, no recognition wait, no duplicate click or special
  action, and balanced release. Test rejection of conflicting consuming rules
  and that a configuration change waits for the held button to release.
- Test native source/target swaps, two sources holding one target, and helper
  loss while mapped buttons remain held. The output must release only with its
  actual physical sources; never recurse through a target's own mapping.
- Test wheel direction, speed, momentum, axis conversion, pinch, modifier
  changes, pointer-targeted application overrides and other-device isolation.
- Test permission loss, action-module disconnect, queue exhaustion, unplug and
  sleep, distinguishing an enhancement failure from a USB failure.
- Benchmark the complete added path with representative report streams and
  large movement splitting. Backend enqueue time alone is not end-to-end latency.
- Verify the physical side names once, DPI capability separately, and each real
  action/scroll family in representative applications. Reuse successful evidence
  rather than repeating whole-device tests after every configuration edit.

2.2.5 is MIT licensed; any reused files require their notices. 3.1.0 uses a
[different license](https://github.com/noah-nuebling/mac-mouse-fix/blob/603646cdb5200eb9d0db0afdb5967c7ec41c5de0/License).
Choosing functional parity does not authorize relabeling copied 3.x code as MIT.
Gesture execution also uses nonpublic CGS/CGEvent details, so release-specific
compatibility is part of acceptance. The implementation follows MMF 2.2.5's
integer-buffer/display-frame arithmetic and zero-phase wheel output. Horizontal input, native button mappings and source
isolation are project integration choices; source alignment does not establish
identical physical feel or application behavior. Offline tests do not
alter mouse settings, install binaries or change running services. Real deployment
and physical acceptance are recorded separately in [validation](validation.md).

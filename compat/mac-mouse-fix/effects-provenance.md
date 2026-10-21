# User-session effects and wheel implementation

Reference: Mac Mouse Fix 2.2.5, source revision
`c4340078240f19e3ad457de8289179c5a7c096ed` (build 7631).

`src/mac_effects.mm` adapts the temporary symbolic-hotkey binding and balanced
Apple consumer-key strategy from Noah Nuebling's MIT `Actions.m`. Keyboard
layout lookup, typed integration, runtime symbol loading, error handling,
permission checks and serial-loop ownership are implemented here.
`src/scroll_engine.cpp` follows the integer buffer and display-frame arithmetic
from MIT `SmoothScroll.m`, `ScrollUtility.m`, `ScrollModifiers.m` and
`App/Config/default_config.plist`. The relevant upstream MIT notice is preserved
in `effects-MIT.txt`. The Spaces-count scaling and delayed Dock completion retry
follow MIT `ModifiedDrag.m` from the same revision.

## Scroll arithmetic

The MMF defaults are smooth on, direction −1 (`reverse: true` here), 40 base
pixels per event, Shift horizontal and Command magnification. Effective defaults
disable all three features for Photoshop/Photoshop Elements/Reader and smoothing
only for Preview. The project exposes `pixels_per_step` directly as an integer
20–80; it does not reproduce the upstream slider's seven positions. This setting
only seeds the smooth buffer; acceleration and inertia add distance.

For each axis, a smooth input event adds its sign times `pixels_per_step` to the
integer buffer `B`, ignoring the incoming line magnitude as upstream does. A
consecutive input (gap ≤130 ms) multiplies the whole buffer by `double(1.11f)`;
each assignment truncates toward zero. After a gap >130 ms and ≤350 ms, a previous
run of at least three ticks advances the swipe counter; otherwise it resets.
At swipe count `s ≥ 3`, multiply by `1.1 * pow(1.1, s - 3)`, truncating again.
Input resets the linear time remaining `R` to 90 ms. Direction reversal clears
buffer, velocity and acceleration history.

Each `CVDisplayLink` callback advances one measured display period `d` in
milliseconds (session polling does not advance animation):

- Linear: `q = round(B / R * d)`, then `B -= q`, `R -= d`. If `R == 0`
  before calculation, use `q = B`. If `R <= 0` or the buffer is empty, clear the
  remainder and seed momentum velocity `v = q / d`. The last linear frame uses
  the full display period, even when it exceeds the remaining time.
- Momentum: first emit `q = round(v * d)`, then apply Euler friction
  `v_next = v - v * (double(2.3f) / 100) * d` (friction depth 1). Clamp a sign
  crossing to zero. Stop after a zero output, zero velocity, or the third
  one-pixel momentum frame; emit that final frame before resetting animation.
  The one-pixel count accumulates over the animation rather than resetting on
  larger frames. For two axes the project uses the maximum absolute output.

Smooth pixel wheel events set scroll and momentum phases to **zero**, including
the friction tail. Integer line fields are `q / 8` (truncated toward zero), point
fields are `q`. Command magnification scales smooth output by `1/800` and rough
line input by `1/50`, with gesture phases. Pressing Command drops buffered motion;
releasing it closes pinch and allows the remaining animation to scroll. Rough
wheel output copies the original event, preserving line/fixed/point delta fields
and system acceleration while applying direction/Shift axis changes.

Sources at the fixed revision: [defaults](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/App/Config/default_config.plist#L315),
[buffer updates](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Scroll/SmoothScroll.m#L138),
[frame arithmetic and output](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Scroll/SmoothScroll.m#L244),
[counters](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Scroll/ScrollUtility.m#L202),
and [modifier transitions](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Scroll/ScrollModifiers.m#L43).
Horizontal input, source isolation and checked overflow failure are project
integration choices. Arithmetic alignment does not claim identical physical
trajectories or application interpretation.

## Pointer-space drag and event boundary

`ModifiedDrag.m` enables pointer movement input, reads CGEvent deltas and uses a
strict `max(abs(x), abs(y)) > 7` activation threshold. This project selects the
axis on that event, then begins Dock motion on the following nonzero move,
without replaying the threshold offset. Pointer movement remains available.
See [tap and threshold](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Drag/ModifiedDrag.m#L80)
and [activation](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Drag/ModifiedDrag.m#L180).

The receiver forwards native HID mappings and private remap-source markers
6/7/8 with motion and wheel. The session's exact-sender CGHID tap handles their
ordered system events; IPC carries control/status only. It requires a unique
matching virtual pointing service, observed input, Accessibility permission and
private sender APIs. Anonymous kernel buttons additionally require exact
timestamp/button/direction correlation with the selected virtual HID registry ID;
unmatched, ambiguous and other-device events pass unchanged. MMF 2.2.5 associates
button events with queued HID callbacks in
[ButtonInputReceiver.m](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Buttons/ButtonInputReceiver.m#L81).
This project's bounded exact-key matcher is independently implemented and does
not use that source's queue-order-only attribution. Continuous wheel events pass through.
Native mappings retain HID holds; unclaimed remap sources may need tap-rewritten
fallback events. A helper/tap failure cannot guarantee recovery of every
withheld click or rewritten application hold.

## Gesture API and licensing boundary

Gesture subtype/field IDs, swipe masks and Dock's encoded origin/axis data are
protocol facts investigated in the same revision. No `TouchSimulator.m` or
SensibleSideButtons source is copied into this implementation. In particular,
upstream `TouchSimulator.m` has both an MMF MIT header and a separate
SensibleSideButtons GPL-2.0-or-later notice (Alexei Baboulevitch, 2018); the MMF
repository-level MIT license must not be assumed to supersede that notice.

All generated gesture events use undocumented Apple event details, and CGS
symbolic hotkeys / Spaces enumeration are nonpublic APIs. Missing functions,
failed reads and missing Accessibility/event-posting permissions return explicit
capability/runtime errors. API availability does not establish correct Dock or
application interpretation on macOS 26.6.2. That requires opt-in runtime
acceptance for each action family. Compilation and pure tests never post events,
change hotkeys, request permissions, install software or alter the receiver.

Application overrides use Accessibility hit-testing at the pointer; failure
returns unknown and falls back to global defaults. The tap inspects pointer
events but transforms only its exact virtual sender; modifier changes update
session context. Other utilities sharing that same virtual service cannot be
distinguished as separate physical sources. The unreleased current source still
requires physical gesture/scroll acceptance; see [validation](../../docs/validation.md).

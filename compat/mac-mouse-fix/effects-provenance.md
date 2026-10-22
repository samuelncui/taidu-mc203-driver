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

## Gesture sources and event boundary

MMF 2.2.5's active `ModifiedDrag.m` path reads CG pointer deltas with a strict
`>7` threshold. Its inactive raw-input branch sets 50 but asserts on setup;
it is not a working upstream implementation to copy. See the fixed revision's
[tap and threshold](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Drag/ModifiedDrag.m#L80)
and [activation/scaling](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Drag/ModifiedDrag.m#L180).

This project's receiver-frame path is independently implemented. Raw
counts, configurable activation (default 50) and configurable full-swipe distance
(default 1200) intentionally replace processed pointer units. The default 1200
is a project starting point, not a measured MMF-equivalent value. DPI changes
its physical distance. The existing unique-Spaces factor, dominant-axis
selection, discarded activation packet, sign and Dock completion behavior remain.
Pointer movement continues through native HID. Scroll arithmetic above is unchanged.
Selected-axis zero changes are ignored without erasing exit velocity. Completion
compares signs including zero; a cancelled completion clears the velocity used
by its duplicate. Explicit cancellation remains cancellation, rather than being
reinterpreted as a successful end. These edge cases have intercepted-output tests.

Unlike MMF's delivered CG pointer events, raw receiver reports can arrive at
roughly 1 kHz. Recognition retains every report, but selected-axis Dock deltas
are summed until the existing session tick (approximately 120 Hz). Release
flushes motion before completion; cancellation discards unrendered motion.
Unrelated actions flush preceding Dock motion to preserve effect order. The
last raw selected delta still determines exit velocity, so aggregation does
not multiply completion sensitivity. This is a project output-rate adaptation,
not an upstream frame-rate algorithm. It adds no interpolation or movement tail.

The upstream vertical-scaling comment explicitly says that vertical Dock swipes
do not follow the pointer; that does not establish acceptable responsiveness on
the current macOS. A fixed raw-count distance also cannot promise upstream's
horizontal pointer tracking, which uses accelerated pointer deltas divided by
the main screen width plus 63. Neither a speed adjustment nor matching event
fields by itself establishes physical parity.

The optional `system_pointer` mode uses that upstream CG delta path, strict
pixel activation (default >7), and main-screen width + 63 normalization on both
axes. `pointer_scale` multiplies this normalization once; default 0.95 reduces
MMF's continuous-gesture input by 5%. Screen width and Spaces are sampled at
activation, not on every update. Dock's vertical animation is not a linear
pixel-for-pixel guarantee.

The system-mode recognizer receives only source-verified TAIDU marker button
transitions, then accepts global CG movement while those buttons are held. That
deliberately permits another mouse/trackpad to contribute to an eligible gesture.
It does not claim that global motion came from TAIDU. Foreign/unknown motion
events themselves stay unchanged; button and wheel transformation retain their
source gates. Press, motion and release share CG ordering. Raw reports authorize
physical marker transitions and track native idle state; raw X/Y never enters
this recognizer. If a CG marker arrives first, bounded CG input snapshots wait
for its physical edge while retaining callback order/time. Tick cannot advance
past blocked input. Outstanding edges prevent configuration switching. A forced
release without a physical edge stays pending and shutdown cancels recognition.
Target native buttons 2–4 also wait behind blocked input so fallback holds
cannot reorder their transitions. Cleanup drains native output before releasing
fallback holds, without completing pending remap actions. Left/right and foreign
buttons remain immediate.

In receiver mode, the receiver sends fixed remap markers 6/7/8 with signed 16-bit X/Y over the
existing UID-authenticated connection, before virtual-HID motion splitting.
That stream alone drives recognition. The CG tap only
handles source-verified marker delivery/fallback and wheel replacement. It never
uses global movement or a held interval to infer gesture input. Anonymous buttons
still need exact timestamp/button/direction evidence; this matcher is independent
of MMF's queue-order association in
[ButtonInputReceiver.m](https://github.com/noah-nuebling/mac-mouse-fix/blob/c4340078240f19e3ad457de8289179c5a7c096ed/Helper/InputTransformation/Buttons/ButtonInputReceiver.m#L81).
Bounded decisions/CG copies allow either button callback order. Unknown/foreign CG
input remains unchanged; wheel requires its own sender. Native modes retain HID
holds. Fallback through an unattributed system event and abrupt helper failure
cannot guarantee lossless application delivery.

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
returns unknown and falls back to global defaults. Button/wheel rewriting is
limited to the selected virtual sender; global gesture motion is the explicit
system-mode exception described above. Modifier changes update session context.
Other utilities sharing that same virtual service cannot be
distinguished as separate physical sources. Physical gesture/scroll acceptance
and remaining interaction/lifecycle checks are recorded in
[validation](../../docs/validation.md).

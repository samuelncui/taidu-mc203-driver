# User-session effects and wheel implementation

Reference: Mac Mouse Fix 2.2.5, source revision
`c4340078240f19e3ad457de8289179c5a7c096ed` (build 7631).

`src/mac_effects.mm` adapts the temporary symbolic-hotkey binding and balanced
Apple consumer-key strategy from Noah Nuebling's MIT `Actions.m`. Keyboard
layout lookup, typed integration, runtime symbol loading, error handling,
permission checks and serial-loop ownership are implemented here.
`src/scroll_engine.cpp` implements the linear 90ms phase, seven 20–80px speed
positions, 1.11 consecutive-detent acceleration and first-order friction from
MIT `SmoothScroll.m` / `App/Config/default_config.plist`. Friction uses its
continuous exponential form to avoid frame-rate-dependent instability; explicit
scroll/momentum phases, horizontal input and cancellation are project additions.
This is functional feature parity, not a claim of bit-identical trajectory.
The relevant upstream MIT notice is preserved in `effects-MIT.txt`.
The Spaces-count scaling and delayed Dock completion retry follow the MIT
`ModifiedDrag.m` strategy from the same revision.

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
returns unknown and falls back to global defaults. No event tap intercepts
other mice or trackpad input. The session caller supplies only this receiver's
detents and effects.

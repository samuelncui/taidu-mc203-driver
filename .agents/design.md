# Design and invariants

The adapter protects normal five-button receiver input while adding software mappings and Mac Mouse Fix 2.2.5-style effects. [Device evidence](device-profile.md) explains the early-ownership workaround and limits of late recovery; [MMF provenance](mmf-provenance.md) explains what was adapted and what differs. The user-facing [input guide](../docs/input-configuration.md) owns YAML and CLI instructions.

## Runtime owners

```text
MC203SE 2.4 GHz receiver
  → root receiver: all three USB interfaces; read endpoint 0x81
  → native mapping / private marker buttons 6–8
  → bounded report splitting → official Karabiner daemon + VirtualHIDDevice
  → selected virtual mouse → macOS
                         ↘ user-session HID observer + CGHID tap
root receiver → authenticated session socket → recognition + macOS effects
```

[Acquisition](../src/receiver.mm) registers a persistent first-publication listener for `A8A5:2255` before starting the output backend. It handles already-connected receivers and opens only the selected device's three interfaces. Other arrivals do not invalidate that selection. Interface publication and temporary open failures are retried without a fixed acquisition deadline or repeated topology/uniqueness stop checks. The early path sends no control writes. If interface acquisition fails, the late path uses parent `DeviceCapture` and configuration 1 with `matchInterfaces:NO` to acquire the interfaces without native driver matching. Closing that capture lets macOS reset and rematch the device. These ownership operations do not establish that an already-triggered firmware fault is repaired; the recorded 0.2.13 trial still needed physical reinsertion for buttons to recover.

Only interface 0 endpoint `0x81` is read. An eight-byte frame contains a 16-bit button mask, signed 16-bit X/Y and signed 8-bit wheel/pan. Invalid lengths or unsupported button bits discard that frame, not the service. A new output interval waits for physical button release. USB request failures are handled by the owner: retry a timeout, clear a halted pipe, or reacquire invalid interfaces while retaining parent capture when available. There are no firmware or saved-mapping writes.

[Input service](../src/input_service.mm) owns native button mappings and outputs private markers for remapped middle/rear/front sources. Native movement and wheel do not wait for the session. Before splitting a frame for virtual HID, it forwards selected complete frames over a bounded, nonblocking, UID-authenticated channel. The session accepts frames only from the root receiver, not its CLI socket. The receiver sends a baseline and button changes in both modes, and raw X/Y while a remap marker is held only in receiver mode. The root receiver accepts policy only from the current console user's session. Configuration is parsed before becoming pending; the receiver pauses new remaps at button idle, the session drains gestures/momentum, then both commit with buttons released. Only an activated configuration is saved by the session.

[Report conversion](../src/report.hpp) splits large signed movement into signed-byte fragments while preserving total displacement. [Backend](../src/virtual_mouse_backend.cpp) reserves room for a whole frame before sending any part, bounds unresolved daemon requests and reserves cleanup capacity. Its acknowledgments are transport responses, not proof of application delivery. The receiver remains running across unplug, sleep and backend loss. Backend recovery replaces output state without releasing valid USB handles; stale input is discarded and never replayed. Output teardown attempts a zero-button report and virtual-mouse termination, but failed transport or abrupt power loss cannot guarantee release.

## Recognition and source isolation

Each mode has one recognition ordering owner:

- **`receiver`** reads complete, ordered receiver frames. Their marker edges and raw signed-16-bit X/Y determine click/drag/gesture recognition. CG movement cannot add distance or infer missing receiver movement. Raw count thresholds depend on physical DPI. The session tap still handles source-verified private marker delivery/fallback and wheel replacement.
- **`system_pointer`** reads source-verified CG marker edges and global CG movement in the same callback stream. Movement contributes only while a TAIDU remapped marker is held; another mouse or trackpad can then contribute to that gesture by design. Raw frames authorize physical marker edges and track native idle state, but raw X/Y never enters this recognizer. A CG marker arriving before its raw edge waits in callback order; pending edges block a configuration switch. Forced releases do not complete an action on shutdown. Pixel activation is strict `>7` by default; continuous output uses the MMF Spaces factor divided by main-screen width + 63, multiplied once by `pointer_scale` (default 0.95), with dimensions sampled at activation.

The session selects one Karabiner VirtualHIDPointing 1.8.0 service by identity. [Source matching](../src/pointer_source.hpp) requires a direct sender or exact HID timestamp/button/direction evidence for anonymous button events. It keeps button and axis evidence separately, rejects aliases and does not infer ownership from a nearby time or held interval. A native CG edge can arrive before HID identity; its exact key is retained as consumed history so a late callback cannot look like a new pending button. This fixes the 0.2.7 gesture-cache failure in 0.2.8. Private markers require positive identity before consumption. Wheel replacement requires its own direct sender; button or X/Y evidence cannot authorize a wheel. Foreign and ambiguous events pass unchanged. The only deliberate cross-device input is held-interval global motion in `system_pointer` mode.

Receiver-mode fallback pairs physical remap decisions and positively attributed CG copies in either callback order, by button and direction; the bounded bridge does not guess a HID/CG timestamp relation. Native mappings retain real HID holds. On failure, enhancements cancel the current interval and retry readiness while native input continues where possible; a swallowed click or a rewritten fallback hold cannot always be reconstructed after an abrupt helper failure. Cancellation, release and native/fallback overlap must remain balanced in tests. Modifiers are bootstrapped once when the tap opens, then updated from delivered flags changes. Input and display callbacks do not resample global keyboard state.

## Session lifecycle and OS effects

[Session runtime](../src/session_main.mm) checks Accessibility and posting capability when enabling effects and in its half-second permission poll. The input, display and effect hot paths make no synchronous permission query. Initial tap enablement and disabled callbacks detect tap failure; readiness does not repeatedly call `CGEventTapIsEnabled`. Input/action errors cancel owned input, withdraw readiness for the whole failure poll and retry through the normal source/permission checks on subsequent polls. Errors do not permanently latch enhancements off. Permission must still be granted, and unreadable or ambiguous sources cannot authorize input; retries may resume when these conditions clear. Foreign device removal preserves in-flight target evidence.

Readiness loss also restarts any pending prepare/commit exchange. A valid explicit apply may replace an unavailable pending update by closing its old control connection; healthy pending updates still reject replacement, and invalid YAML preserves the existing proposal and saved configuration. Swallowed held buttons remain blocked until physical release before a new interval begins. [Effects](../src/mac_effects.mm) use private macOS gesture/Spaces details, so successful dispatch is not sufficient physical acceptance.

[Signing and install scripts](../scripts/install.sh) keep an app identity stable across normal updates so the user's Accessibility grant can persist. The local certificate's private key stays in the user's Keychain. The installer validates the pinned requirement before changing services, rechecks staged contents, and rolls back ordinary publication failures. It does not reset TCC. Service and permission recovery, long sessions and interaction combinations remain separately tracked in [validation](validation.md).

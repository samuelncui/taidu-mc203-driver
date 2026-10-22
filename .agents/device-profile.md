# MC203SE receiver evidence

This document records the hardware facts needed to maintain the 2.4 GHz receiver adapter. User-facing physical names and configuration belong in [input configuration](../docs/input-configuration.md). The implementation profile is a default-mapped MC203SE receiver (`A8A5:2255`, revision `0100`, configuration 1), not Bluetooth or wired adaptation.

## Controlled protocol trigger and its limits

In one continuous capture with all three interfaces acquired before native HID binding, 1,271 reports before a `SET_PROTOCOL(1)` request had working primary-button edges, movement and wheel. Among 977 reports afterward, movement and wheel continued but primary-button bits stayed zero. The sole explicit control write between those periods was a host-to-device HID class request to interface 0, setup packet `21 0B 01 00 00 00 00 00`.

The first post-request input arrived about 114 seconds later, and no equal-duration no-request control was run. Native macOS HID code includes this request; an available Windows **wired** initialization trace did not. This does not establish a complete passive macOS startup sequence, a Windows **receiver** comparison, or firmware causality. Eight-byte reports before the request do not by themselves prove the internal protocol state. Sending `SET_PROTOCOL(0)` after a separate native-bound failure did not restore buttons. The narrow engineering response is early ownership of all three interfaces and no adapter-issued control write. See [acquisition code](../src/receiver.mm) and [descriptor checks](../src/receiver_state.hpp).

## Report and physical controls

Endpoint `0x81` on interface 0 emits eight bytes: little-endian button mask at 0–1, signed 16-bit X at 2–3 and Y at 4–5, signed 8-bit vertical wheel at 6 and horizontal pan at 7. The descriptor advertises 16 button bits, but the supported physical profile has five verified buttons. The [input gate](../src/report.hpp) accepts only bits 0–4. The vendor default profile and physical checks identify bits `0x01` left, `0x02` right, `0x04` wheel press, `0x08` rear side (nearer palm) and `0x10` front side (nearer wheel). Both side buttons had balanced HID edges; rear Back and front Forward were confirmed in a browser. The shipped [default policy](../config/default.yaml) uses rear Back and front Forward; a user's active system-pointer configuration may differ.

The receiver owns all three interfaces but reads only mouse endpoint `0x81`. Descriptor validation is a compatibility guard for the known layout, not cryptographic device authentication or a fetched HID-descriptor hash. Initial held-button suppression and unsupported-bit failure are intentional boundaries; do not widen the accepted mask based only on the descriptor's 16-bit declaration.

## DPI investigation boundary

The inspected MC203SE 1.3.1 vendor profile exposes five configurable keys. Its mapping write template fixes the sixth action slot to `21 55 00 00` (DPI Loop +), and its UI has no DPI-key remapping control. A state notification reports a DPI index, not verified press/release edges. The vendor installer was extracted as data; no vendor executable was run, and no installer, serial or capture is included here.

DPI-key remapping is unverified. Endpoint `0x81` observations cannot rule out input on auxiliary endpoints. The current schema therefore keeps `dpi` as hardware-only and rejects a binding. Any new investigation needs a bounded auxiliary-report capture, fresh settings backup, verified press/release behavior and verified restoration. A successful write or matching readback alone is insufficient. Ordinary configuration must not rewrite mouse memory. Historical candidate experiments remain in Git history, outside the supported behavior.

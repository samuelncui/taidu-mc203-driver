# MC203SE receiver evidence

This document records the hardware facts needed to maintain the 2.4 GHz receiver adapter. The implementation profile is a default-mapped MC203SE receiver (`A8A5:2255`, revision `0100`, configuration 1), not Bluetooth or wired adaptation.

## Controlled protocol trigger and its limits

With all three interfaces acquired before native HID binding, reports carry working primary-button edges, movement and wheel. After a host-to-device HID class `SET_PROTOCOL(1)` request to interface 0 (setup packet `21 0B 01 00 00 00 00 00`), movement continues but primary-button bits stay zero. Native macOS HID code includes this request; a Windows **wired** initialization trace does not. This does not establish a complete passive macOS startup sequence, a Windows **receiver** comparison, or firmware causality, and eight-byte reports before the request do not by themselves prove the internal protocol state.

On a receiver that native HID has already initialized, neither `SET_PROTOCOL(0)` nor `SET_PROTOCOL(1)` to interface 0 restores the buttons: both are acknowledged, interface 0 keeps sending eight-byte reports with movement and zero button bytes, and button data does not move to interfaces 1 or 2. `GET_PROTOCOL` stalls on interfaces 0 and 2. The accepted workaround acquires the interfaces early without control writes; see [acquisition code](../src/receiver.mm).

A hardware host that enumerates the receiver without `SET_PROTOCOL` keeps all five buttons, movement and wheel working: a Waveshare RP2350-USB-A board running [HID Remapper](https://github.com/jfedor2/hid-remapper) (`CFG_TUH_HID_SET_PROTOCOL_ON_ENUM 0`) does so. It still sends `SET_IDLE` and reads the report descriptor, so `SET_IDLE` does not disable the buttons.

The receiver also attempts late acquisition using `DeviceCapture`, selecting configuration 0 then 1 with `matchInterfaces:NO`. The SDK documents driver termination and configuration/ownership behavior, not repair of this button fault. The transition can remove an interface-acquisition stall and restore movement, but buttons still need physical reinsertion. A USB reset without VBUS loss does not clear the fault either, and destroying a captured parent lets macOS reset and rematch it, so the receiver issues no reset. Do not treat successful capture, configuration or forwarding status as firmware-recovery evidence.

Capturing while native HID drivers are still matching or starting can panic the kernel (IOHIDFamily null dereference shortly after `IOUSBHostHIDDevice` starts), so late capture waits for a quiet registry. With FileVault, the login window's native HID initializes the receiver before the data volume, and so the receiver daemon, is available; a receiver connected through boot needs one physical reinsertion after login.

## Report and physical controls

Endpoint `0x81` on interface 0 emits eight bytes: little-endian button mask at 0–1, signed 16-bit X at 2–3 and Y at 4–5, signed 8-bit vertical wheel at 6 and horizontal pan at 7. The descriptor advertises 16 button bits, but the supported physical profile has five verified buttons. The [receiver](../src/receiver.mm) accepts only bits 0–4. The vendor default profile and physical checks identify bits `0x01` left, `0x02` right, `0x04` wheel press, `0x08` rear side (nearer palm) and `0x10` front side (nearer wheel). Both side buttons had balanced HID edges; in a browser the rear button goes Back and the front one Forward. The adapter forwards them unchanged as mouse buttons 4 and 5.

The receiver requires interface 0, opens the other two when native HID has not taken them, and reads only mouse endpoint `0x81`. Whether native HID's requests to interface 1 affect buttons is untested. On a macOS 27 hot-plug native HID can take interface 1 alone, and native matching stays busy while interface 0 is held, so acquisition must not wait for it. It waits for button release at a new output interval and discards malformed or unsupported-bit frames without ending the service. VID/PID matching is not cryptographic device authentication; the descriptor's 16-bit declaration alone does not justify assigning functions to additional physical bits.

The mouse normally reports at 1000 Hz (full-speed endpoint). It can fall back to about 125 Hz while the stored setting still reads 1000 Hz; switching the mouse off and on restores the rate.

## Host comparison: Windows does not trigger the fault

USBPcap traces of the **wired** mouse (`A8A4:2255`, product string `MC203SE`) show working buttons on Windows: eight-byte reports carry `0x01`, `0x02`, `0x04` and `0x08` in byte 0 as press/release pairs. The only HID class requests are `SET_IDLE` calls. Windows sends no `SET_PROTOCOL`, and the vendor channels (32-byte `0x0A`, 61-byte `0xAB`, 63-byte `0xF0`) carry no traffic. The receiver (`A8A5:2255`) has not been captured on Windows, so the receiver comparison is missing. Together with the trigger above, this places the fault in how the device's firmware handles `SET_PROTOCOL(1)` rather than in the cable or the buttons.

## Firmware platform and update paths

- VID `A8A4`/`A8A5` is a design-house ID, not a silicon vendor ID; Linux calls it `YJXCHIP`, and the same IDs cover several white-label brands. The likely MCU is a Frequen FR2012C (Cortex-M3, 256/512 KB on-die flash, SWD on PC6/PC7) with an Instant S203 sensor. This is inferred from public material and needs a board inspection to confirm.
- The vendor channel is the platform's configuration protocol: report `0xF0`, 63 bytes, frames starting `F0 CMD`, with commands to read the configuration area, write configuration and write macros. It addresses a fixed configuration region; it has no flash read command.
- The platform's web driver implements an HID OTA: report id 0 or 11, commands 1 = base address, 2 = firmware version, 3 = erase a 4 KB sector, 5 = write 54-byte chunks, then reboot. It is write-only. It is the only way to flash this device without SWD, and it needs an image for this exact model.
- No public MC203SE firmware image was found. The desktop client (1.3.1) is a Tauri configuration tool with no update path, and the platform's firmware directory cannot be listed anonymously.
- Consequence: reading this device's own flash needs the case opened and SWD. Whether the die has read protection, and whether SWD is exposed on pads, is unknown.

## Vendor channel on the wired device

The wired mouse (`A8A4:2255`) accepts writes on its `0x0A`, `0xAB` and `0xF0` vendor collections while macOS has it bound, but returns no input report. This holds for the platform's documented commands and the exact frames of the official web driver (`F0 03` version, `F0 30 A5 0B 2E 01 01 01` battery, `F0 0E A5 0B 2E 01 01 01` configuration, `F0 08 A5 0B 2C` key map), with either checksum form and either device code. Either this firmware does not answer the configuration protocol on the wired link, or macOS does not put the interrupt OUT reports on the wire. Writing interface 2's interrupt OUT pipe (`0x03`) directly after capturing the device returns `kIOReturnError`. The 63-byte channel addresses a 16-bit configuration window, so even a working channel would not expose code flash.

## Sibling image sample

One public firmware image from the same platform was analysed (`AJAZZ T520`, sensor P3395, image built 2025-08-30, labelled V2.2.5). The whole USB descriptor block is stored verbatim in flash at `0x2155f`: configuration, the three interfaces, the HID descriptors, the endpoints and the string descriptors (`YJX-CHIP`). Interface 0 reads `09 04 00 00 01 03 01 02 00`, so this newer platform build still declares a boot mouse. Images also carry model, sensor and web-driver strings, so an image from another model cannot be substituted. The image header and its checksum location are still unidentified.

## Candidate patch

Interface 0 declares a boot mouse (`09 04 00 00 02 03 01 02 00`, subclass 1, protocol 2), which is what makes macOS issue `SET_PROTOCOL(1)`. Changing subclass and protocol to `00 00` removes that declaration; whether macOS then stops sending the request is unverified. The alternative is to repair the firmware's `SET_PROTOCOL` handling. Both changes are small, but either needs readable flash first.

## DPI investigation boundary

The inspected MC203SE 1.3.1 vendor profile exposes five configurable keys. Its mapping write template fixes the sixth action slot to `21 55 00 00` (DPI Loop +), and its UI has no DPI-key remapping control. A state notification reports a DPI index, not verified press/release edges. The vendor installer was extracted as data; no vendor executable was run, and no installer, serial or capture is included here.

DPI-key remapping is unverified. Endpoint `0x81` observations cannot rule out input on auxiliary endpoints. The adapter therefore leaves the DPI switch to the hardware. Any new investigation needs a bounded auxiliary-report capture, fresh settings backup, verified press/release behavior and verified restoration. A successful write or matching readback alone is insufficient. The adapter must not rewrite mouse memory. Historical candidate experiments remain in Git history, outside the supported behavior.

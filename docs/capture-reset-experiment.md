# Captured legacy reset experiment

This standalone probe tests one unresolved acquisition path: capture an already enumerated receiver, then issue one legacy `IOUSBDeviceInterface650::ResetDevice` while retaining whole-device capture. It is an experiment, not a driver or a validated recovery feature. No device execution has been performed for this implementation.

The macOS SDK distinguishes the legacy reset, documented as not re-enumerating, from `IOUSBHostDevice::reset()`, which destroys the current device and child services. The current [libusb Darwin implementation](https://github.com/libusb/libusb/blob/master/libusb/os/darwin_usb.c) uses the legacy reset when already captured; its separate comments also warn about ineffective legacy resets on newer macOS. This is motivation for a bounded test, not proof that the receiver resets or its buttons recover. The probe is independently implemented from Apple SDK API declarations; it does not copy libusb code.

## Build and inspection

Build from the project directory with the installed Command Line Tools:

```sh
clang++ -std=c++17 -fobjc-arc -Wall -Wextra -Werror tools/capture_reset_probe.mm \
  -framework Foundation -framework IOKit -framework IOUSBHost \
  -o /private/tmp/mc203se-capture-reset-probe
```

`--inspect` is the default and needs no root. It performs registry reads only: receiver count, interface topology, HID binding mask, current configuration and a numeric parent registry ID. It does not create a USB client, fetch descriptors, open an interface, or send transfers. It never retrieves serial numbers or registry paths. A zero inspection exit code means the inspection completed, not that the mouse works.

The active entry point is `--capture-reset`. It requires root and a person supervising the input phases; do not run it as a startup service. Build success does not validate legacy API availability at runtime. If the legacy plug-in, interface version, capture, reset, or required interface open fails, the experiment stops without substituting another reset or protocol command.

## Exact actions

1. Require exactly one `A8A5:2255` receiver with cached `bcdDevice=0x0100`, configuration 1, interfaces 0–2 and all three native HID bindings. Retain its numeric registry identity. The wired `A8A4` device and Bluetooth are excluded.
2. Create the legacy USB device client and validate its cached configuration descriptor: one configuration, three HID interfaces with subclass 1 and protocols 2/0/1, alternate setting 0, and exactly two interrupt endpoints per interface. IF0 is OUT `0x01` / IN `0x81`, both packet size 8; IF1 is OUT `0x02` / IN `0x82` and IF2 is OUT `0x03` / IN `0x83`, all packet size 64; every interval is 1. These numeric endpoint metadata match the saved receiver configuration. Only IF0 IN is read; OUT endpoints are never opened or written. No report descriptor request is sent. The configuration bytes remain in memory only.
   The cached HID descriptors must declare report lengths 67/27/187 bytes. This limits acceptance to the observed configuration; it does not read or compare actual report-descriptor bytes and does not establish support for other firmware.
3. Call `USBDeviceReEnumerate(kUSBReEnumerateCaptureDeviceMask)` once, then open the captured device. Capture is itself an active operation and can change device/driver state; the first input phase therefore measures **after capture, before the explicit reset**. Capture success is not proof of a physical reset.
4. Require the same parent registry identity, unchanged cached configuration and no native HID bindings. Open all three interfaces and read IF0/`0x81` using a single asynchronous request at a time. The modern `IOUSBHostInterface` wrappers supply reads only; capture and the reset candidate both use legacy IOUSBLib.
5. At `READY phase=before`, move and scroll in actual 2.4 GHz mode, then test left/right/middle presses and releases. Type `reset` to proceed, or `stop` to end. The reset gate also requires observed movement or wheel input, all reported buttons released and a successfully drained read. A command does not establish that the person performed every requested input.
6. Abort/drain the read and destroy all three interface objects. The whole-device capture and legacy device open remain held. Call exactly one legacy `ResetDevice`. There are no borrowed pipes or interface objects across that call, and no recapture or configuration write if it changes device identity or configuration.
7. Require the same parent identity and byte-identical cached configuration, reopen all three interfaces, validate no native HID bindings and start a fresh reader. At `READY phase=after`, repeat the input sequence and type `done` or `stop`.
8. On ordinary exit, abort/drain, destroy interfaces, close the device and explicitly release capture once with `kUSBReEnumerateReleaseDeviceMask`. This documented release/rematching action is cleanup, separate from the experimental reset. Observe the registry for up to five seconds and report whether all three native HID bindings returned. Driver binding does not prove clicking recovered; if restoration is unconfirmed, the supervising operator must handle a physical replug.

Each input phase lasts at most 120 seconds. A 300-second process alarm also bounds a stuck API; cleanup has a separate 15-second alarm. If an alarm kills the process or it crashes, explicit release and restoration cannot be claimed. There is no retry loop, installation, background service, protocol switching, vendor mapping write, firmware write, or event injection.

## Interpretation and privacy

The probe prints aggregate report/movement/wheel counts and left/right/middle press/release edge counts. It never prints report bytes, movement coordinates, per-report timestamps, device strings, or registry paths, and writes no files. The first observed button state initializes edge tracking and is not counted as a press. Only complete subsequent edges count.

- Complete button cycles in `before` mean late capture alone made usable reports available; do not attribute that result to the later reset.
- Valid movement/wheel input with zero button cycles in `before`, followed by complete left/right/middle cycles in `after`, supports this captured reset candidate for this device and session. Confirm actual 2.4 GHz use and deliberate button operation separately.
- API success with zero button cycles is not recovery. A changed parent ID, changed cached configuration, HID reattachment, undrained I/O, missing movement/wheel input or failed reopen makes the comparison inconclusive.
- There is no output backend, so native clicks, dragging, games, hotplug reliability, startup and sleep/wake remain untested even after positive raw button cycles.
- Exit 0 means an orderly requested stop/completion and confirmed registry restoration. It does not label button recovery successful.

## Verification performed

The source builds cleanly with the command above under `-Wall -Wextra -Werror`. The first compile identified an Objective-C ivar-shadow warning, which was corrected. The executable, inspection mode and active mode have not been run. Runtime legacy API support, actual USB behavior, cleanup and the experiment's result remain unverified.

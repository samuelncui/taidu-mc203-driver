# Troubleshooting

[Getting started](getting-started.md)

First confirm the bottom switch is **2.4 GHz** and the receiver is inserted.
Bluetooth working does not prove the USB receiver is working. This adapter does
not handle wired mode or change firmware.

## Check status before changing anything

From the source checkout:

```sh
sh scripts/status.sh
```

The output is read-only: the launchd job state and the service's recent `STATE`
entries. The latest entry means:

| State | Meaning / next step |
| --- | --- |
| `waiting-for-receiver` | No receiver selected; insert it if disconnected |
| `acquiring` | Receiver is connected; the service is trying to acquire its interfaces |
| `waiting-for-backend` | USB input is acquired; the output service is reconnecting |
| `sleeping` | Output is paused for system sleep; a receiver plugged in or re-enumerated during sleep is still captured |
| `acquired` | Release every mouse button and move slightly |
| `forwarding` | Receiver input is being forwarded |

## Main buttons or all input fail

Release all buttons, move slightly and check status. The service remains running
across reconnection, sleep and output interruptions, and retries automatically.
When it finds a receiver already initialized by macOS, it waits until macOS has
finished starting its drivers (`USB_LATE_CAPTURE_WAIT` in the log) before taking it over.
If status says `forwarding` but buttons still fail, save the status, then reinsert
the receiver once and check a real click. This is expected after a restart with
FileVault: the login screen uses the receiver before the service can start, and
only reinsertion (not a software USB reset) clears that state. Plugging the
receiver in after login avoids it. Late acquisition of a receiver already
initialized by macOS did not restore buttons in the recorded trial; physical
reinsertion was still needed. If that does not help, report the status and what
happened before the failure instead of repeatedly unplugging.

If forwarding never starts, retain the service's reported reason rather than
repeatedly reinstalling. Check the official driver version and approval using
the [installation guide](getting-started.md#install-the-driver). Do not start a
second receiver service manually.

## A button has no visible effect

The adapter sends the two side buttons as mouse buttons 4 and 5 and the wheel
press as the middle button; each app decides what they do. Test the middle
button on an ordinary web link (a middle click on empty space may do nothing)
and the side buttons in a browser. The DPI switch is hardware-only.

## Gestures, remapping or smooth scrolling do not work

The adapter provides none of these. They come from a separately installed mouse
utility, which must accept the Karabiner virtual mouse; see
[buttons, gestures and scrolling](getting-started.md#buttons-gestures-and-scrolling).
The virtual mouse exists only while the receiver is connected and the Mac is
awake, so the utility has to reattach after sleep and after the receiver is
reinserted.

## Report a problem

Include macOS version and architecture, the source revision, confirmation of
2.4 GHz mode, the shortest steps and expected/actual behavior. The
`scripts/status.sh` output includes recent lifecycle diagnostics; inspect it
before sharing and remove usernames, personal paths or unrelated content.
Do not upload raw keyboard/mouse captures, device serials or vendor installers.
There is no network telemetry or raw-key log in the adapter.

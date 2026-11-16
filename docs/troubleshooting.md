# Troubleshooting

[Getting started](getting-started.md) · [Configuration reference](input-configuration.md)

First confirm the bottom switch is **2.4 GHz** and the receiver is inserted.
Bluetooth working does not prove the USB receiver is working. This adapter does
not handle wired mode or change firmware.

## Check status before changing anything

From the source checkout:

```sh
mc203se='/Library/Application Support/MC203SE/MC203SE.app/Contents/MacOS/mc203se'
sh scripts/status.sh
sh scripts/session.sh status
"$mc203se" status --json
```

`status --json` is read-only. `ok: true` means the request succeeded, not that
input is ready. Check these values together:

| Value | Meaning / next step |
| --- | --- |
| `receiver_connected: false` | The session cannot reach the receiver service; inspect `scripts/status.sh` output |
| `receiver.receiver: "waiting-for-receiver"` | No receiver selected; insert it if disconnected |
| `receiver.receiver: "acquiring"` | Receiver is connected; the service is trying to acquire its interfaces |
| `receiver.receiver: "waiting-for-backend"` | USB input is acquired; the output service is reconnecting |
| `receiver.receiver: "sleeping"` | Output is paused for system sleep; a receiver plugged in or re-enumerated during sleep is still captured |
| `receiver.receiver: "acquired"` | Release every mouse button and move slightly |
| `receiver.receiver: "forwarding"` | Receiver input is being forwarded |
| `accessibility: false` | Check MC203SE's Accessibility grant below |
| `receiver.enhancements: "active"` | Enhancement policy is enabled; this alone does not prove receiver forwarding |
| Nonempty `pending_revision` | Release buttons and let gestures/scrolling stop so configuration can switch |
| Nonempty `error` or `input_diagnostic` | Save the exact message before restarting or changing configuration |

While the output service reconnects, receiver status may be unavailable in JSON.
Use the `STATE` entries in `scripts/status.sh` output to see current progress.

Input observations are evidence of what was seen, not a guarantee every future
input or application action will succeed.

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

## Clicks work but gestures or scrolling stop

Check `accessibility`, `error`, `input_diagnostic` and `capabilities --json` first.
If permission remains true, do not reset it merely because an action failed.
After an input or action failure, the helper cancels the current gesture and
automatically tries to re-enable enhancements. It also reattaches when the virtual
mouse is replaced. Release all mouse buttons and check status again. Recovery
requires the input source and permission to be available; no configuration apply
or new Accessibility grant is needed for a transient failure.

If the problem began with a configuration change, reapply your last known-good
working YAML after all buttons are released:

```sh
"$mc203se" config apply "$HOME/mc203se.yaml" --json
"$mc203se" status --json
```

Use a file you have kept unchanged since it worked. If the error remains, save
it and restart only the user session from the source checkout:

```sh
sh scripts/session.sh disable
sh scripts/session.sh enable
```

Check status afterward. If a new configuration or session still fails, report
the error and shortest reproduction. Do not clear Keychain or Accessibility records as a
routine recovery step.

## Accessibility is enabled but reports false

Request permission from the installed helper:

```sh
"$mc203se" permissions
```

In **System Settings → Privacy & Security → Accessibility**, check **MC203SE** at
`/Library/Application Support/MC203SE/MC203SE.app`. Add it with **+** if absent.
Terminal's permission is not a substitute. Recheck `status --json` after enabling.

Normal updates use the same signing certificate and should retain the grant.
If this began after an update, inspect the signing/install error before toggling
permissions. Use the migration below only for an intentional identity change.

## Signing or upgrade errors

Keep the original login Keychain certificate and ignored `.local-signing.mk`.
Run signing setup as your ordinary user, without `sudo`. If it reports a missing
saved identity, restore that identity rather than generating certificates
repeatedly. The local private key must never be uploaded.

Only if the old identity cannot be restored, or you deliberately choose a new
one, migrate to a new identity. Signing setup reuses any existing certificate
named **MC203SE Local Development**, so remove the old one first:

1. In the source checkout, delete the saved profile: `rm .local-signing.mk`.
2. Open **Keychain Access**, select the **login** keychain, search for
   `MC203SE Local Development`, and delete every matching certificate and its
   private key.
3. From the source checkout, create the new identity, rebuild and install:

   ```sh
   python3 scripts/setup-signing.py
   make check
   sh scripts/session.sh disable
   sh scripts/install.sh --check --allow-signing-change
   sudo sh scripts/install.sh --install --allow-signing-change
   sh scripts/session.sh enable
   "$mc203se" permissions
   ```

4. In **Accessibility**, remove the old MC203SE entry, add the installed app
   again, and enable it once. Other users of the session repeat
   `sh scripts/session.sh enable` and this step in their own login sessions.

Verify permission and receiver readiness afterward. This is an identity
migration, not a normal update step; the installer does not reset permissions
automatically.

## A button has no visible effect or the wrong function

Confirm the active profile and wait for any pending revision to clear. The
shipped default maps rear side to Back and front side to Forward. The optional
system-pointer profile changes rear side to desktop gestures; middle stays
native in both.

Native middle/side buttons need an app that uses those events. Test middle on
an ordinary web link; a middle click on empty space may do nothing. Native side
button 4/5 is not the same as the `back` / `forward` actions. For a physical hold
or drag, select native `passthrough` / `button`, not a generated click action.
DPI is hardware-only. See [button modes](input-configuration.md#physical-buttons-and-native-mapping).

For unavailable OS actions, inspect `capabilities --json` and its reason. Media,
brightness, Look Up and zoom depend on the app or hardware. A successful event
send does not prove the app supports it.

## Scrolling or gesture speed feels wrong

- Smooth scroll speed: tune `scroll.pixels_per_step` directly; 40 is the normal
  base value, range 20–80. It has no effect with smoothing disabled.
- Direction: `scroll.reverse` inverts the direction already chosen by macOS.
- App differences: inspect `applications`; rules select the app under the pointer.
- Shift scrolling requires horizontal content. Command scrolling sends **pinch
  zoom**, which some pages/apps do not support. Try a supported app or page before
  treating no response as a mouse fault.
- Continuous gesture travel: use `gestures.pointer_scale` in system-pointer mode;
  receiver mode instead uses DPI-dependent count distances. These do not change
  ordinary cursor speed. Another mouse/trackpad can move a system-pointer gesture
  while the TAIDU gesture button is held; this is the documented mode tradeoff.

## Report a problem

Include macOS version and architecture, project version/source revision,
confirmation of 2.4 GHz mode, the shortest steps and expected/actual behavior.
Include relevant status fields and only the relevant YAML rules. The
`scripts/status.sh` output also includes recent lifecycle diagnostics; inspect
it before sharing and remove usernames, personal paths or unrelated content.
Do not upload raw keyboard/mouse captures, device serials, vendor installers or
signing material. There is no network telemetry or raw-key log in the adapter.

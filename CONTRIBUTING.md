# Contributing

Changes should stay specific to the MC203SE 2.4 GHz receiver profile. Keep
physical receiver handling, deterministic input recognition and user-session
macOS effects separate. The input baseline is Mac Mouse Fix 2.2.5 plus explicit
native passthrough and native button interchange; do not assume 3.x behavior.

## Local checks

Use macOS and Xcode Command Line Tools, initialize the pinned submodule, then
run checks as an ordinary user:

```sh
git submodule update --init --recursive
make check
```

This builds the receiver, CLI and app, runs automated tests,
Clang analysis, shell syntax and packaging checks. It does not open a receiver,
install services, request Accessibility permission or inject input. Do not
replace the pinned Karabiner dependency incidentally. Preserve dependency and
adapted-source notices, including notices from MMF 2.2.5; later MMF licenses are
not interchangeable.

Without `.local-signing.mk`, offline checks use ad-hoc signing. To install a local
build, run `python3 scripts/setup-signing.py` once and keep its certificate in
Keychain. The installer rejects ad-hoc packages and unintended identity changes;
see the README for an explicit one-time migration. Test signing changes with
different executable contents, not only identical rebuilds. Never commit signing
keys, exported identities, keychain passwords or local signing profiles.

After setup, the explicit native signing check signs two different inert
executables and checks update identity plus rejection of a weaker requirement:

```sh
MC203SE_SIGNING_SMOKE=1 python3 -B tests/signing_policy_tests.py NativeCertificate
```

It uses the existing Keychain identity without installing, changing trust/TCC or
executing the test programs. Default offline checks skip this opt-in case.

Add focused, repeatable checks for changed behavior. Cover full press/release
sequences, cancellation and configuration changes during activity; native button
mapping must preserve hold/drag, swaps and shared-target release behavior.
Receiver mode recognizes pre-split frames; system-pointer mode recognizes
raw-authorized CG markers and the explicitly accepted global movement stream.
Keep USB callbacks free of synchronous IPC, parsing, file access and application
queries. Queue limits and failure handling must stay bounded.

The optional process-cost benchmark exercises the production input service,
local IPC and native report splitting without hardware or event injection:

```sh
make benchmark
```

For the narrower recognition-engine measurement:

```sh
make build/button-engine-tests
build/button-engine-tests --benchmark
```

Report the actual command, build flags and measurement boundary. Neither
benchmark measures USB-to-application latency. `make benchmark` covers both
ordinary movement and signed 16-bit extremes, and checks report totals and
button/displacement checksums; Karabiner and OS/application delivery are excluded.

## Reproductions and acceptance

A passing CI check is offline evidence. Desktop actions, private macOS APIs,
Accessibility behavior, device recovery and application responses require
explicit physical acceptance on the target OS. Record the tested version and
exact artifact; keep “schema accepted”, “offline test passed”, “OS output
observed” and “application behavior verified” distinct. See
[validation](docs/validation.md) and [input configuration](docs/input-configuration.md).

For issues, include macOS/architecture, receiver mode, relevant configuration
with private values removed, service status and concise reproduction steps.
Do not upload raw input/key logs, personal captures, serial numbers, registry
dumps, vendor installers, signing material or build outputs. Diagnostics should
use lifecycle events and aggregate counters. Do not run two receiver owners or
multiple utilities transforming the same virtual mouse output.

Hardware DPI remapping remains unverified. Changes to device writes or endpoint
ownership need a bounded experiment with a fresh backup, observation and restore
plan; ordinary configuration must not rewrite mouse memory.

Keep the English and Simplified Chinese READMEs aligned when changing commands,
requirements, defaults or validation claims. CI runs `make check` on macOS
without mouse hardware or installation; it does not certify a signed/notarized
release or real input acceptance.

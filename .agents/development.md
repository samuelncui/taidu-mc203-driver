# Development

Keep changes specific to the MC203SE 2.4 GHz receiver profile. The root receiver owns USB capture and native forwarding; the user session owns recognition and macOS effects. Preserve [the design invariants](design.md), and add only the mechanism needed for a current requirement. This project is unreleased: the receiver/session wire format and install receipt accept the current version only, so change paired components together instead of adding compatibility shims.

## Source map and conventions

- [Receiver and acquisition](../src/receiver.mm) and [report conversion](../src/report.hpp) own the physical input boundary. Keep USB callbacks free of synchronous IPC, file access, YAML parsing and application queries. Discard undecodable frames, recover failed resources in the owner loop and keep listening for devices. Backend loss must not release valid USB ownership; never replay stale input.
- [Input service](../src/input_service.mm) maps physical sources to native holds or private markers. [Configuration parsing](../src/input_config.cpp) produces bounded runtime policy; [local channels](../src/local_channel.cpp) authenticate peers and bound work. Copy request-owned state before adding metadata to cached state.
- [Pointer input](../src/pointer_input.mm), [source matching](../src/pointer_source.hpp), [button engine](../src/button_engine.cpp), [effects](../src/mac_effects.mm) and [scroll engine](../src/scroll_engine.cpp) own user-session input and output. Maintain the separate receiver and system-pointer recognition orders and strict button/wheel source gates. Cancel a failed interval and retry readiness on the next poll instead of requiring configuration reapplication.
- [Virtual mouse backend](../src/virtual_mouse_backend.cpp) uses the pinned official Karabiner client. Preserve whole-frame movement splitting and bounded outstanding requests. The official package 8.6.0 / driver 1.8.0 is installed separately and remains unmodified.

Native mappings resolve from physical sources, not from another mapping's target. Multiple sources targeting one button keep it down until all sources release. Configuration switching waits for button and effect idle, then uses the receiver/session prepare and commit exchange. When changing either rule, test press, hold, drag, release, cancellation and helper loss. Keep the English and Simplified Chinese user guides aligned when changing public commands, defaults or acceptance claims.

## Build and checks

On macOS with Xcode Command Line Tools, initialize the pinned submodules, then run:

```sh
git submodule update --init --recursive
make -j4 check
```

The gate builds the receiver, CLI and app; runs C++/Objective-C++ and Python tests, Clang analysis, shell syntax and plist checks. `make benchmark` measures production service, local IPC and report splitting with a fake sink; it excludes USB, Karabiner and application delivery. `build/button-engine-tests --benchmark` measures the narrower recognizer. State the exact command and measurement boundary when reporting performance. Follow the local environment's required execution permissions for builds and tests.

Offline builds may use ad-hoc signing. Installation requires a persistent certificate configured through [setup-signing.py](../scripts/setup-signing.py); [sign-app.sh](../scripts/sign-app.sh) pins the app identifier and certificate leaf. The [installer](../scripts/install.sh) rejects ad-hoc or weaker requirements and checks the candidate against the installed certificate-pinned identity. Candidate and installed code hashes may differ; a preflight snapshot records both, and staged publication must match that snapshot. Install failures before the new receiver starts restore the previous app and receiver and restart it ([design](design.md#session-lifecycle-and-os-effects)). A signing change is an explicit one-time migration and may require a new manual Accessibility grant. Signing configuration failure must invalidate the build, never reuse stale output. Do not commit keys, exported identities, Keychain passwords or local signing profiles.

A privileged AppleScript process may be denied access to a checkout under
Documents even after administrator authorization. For that execution path, copy
this tree, which `install.sh` resolves relative to `$0`, into a private temporary
directory: `scripts/install.sh`, `scripts/service.sh`, `scripts/signing-policy.sh`,
`scripts/launchd/*.plist`, `build/mc203se-receiver` and `build/MC203SE.app`.
Verify byte identity and signing, and invoke `scripts/install.sh` there.
Enable/disable the helper as the logged-in user. Remove the staging directory
after verification; no Documents or TCC permission change is needed for this
installation path.

The optional native signing smoke uses the existing Keychain identity to sign two different inert executables without installation or TCC changes:

```sh
MC203SE_SIGNING_SMOKE=1 python3 -B tests/signing_policy_tests.py NativeCertificate
```

Pure tests, schema acceptance, OS event dispatch and observed application behavior are different evidence levels. Use [validation](validation.md) for the current state. Do not run two receiver owners or another utility transforming the same virtual service. Keep raw input logs, serial numbers, personal captures and signing material out of issues and commits.

## Documentation changes

User guides and configuration reference live in `docs/`; design, conventions and
validation evidence live in `.agents/`. Root README and CONTRIBUTING files are
short entrypoints; licenses stay in their standard locations. Configuration
examples are part of the user reading path. Keep one explanation per fact and
align the English and Chinese setup guides.

For a full documentation review, use the reusable `audience-doc-review` workflow:
two new empty-context reviewers read the complete user and developer sets
respectively, independently of the writers. Integrate their findings and verify
links, executable YAML examples and claims against the source. Record coverage
and remaining gaps in [validation](validation.md), without treating documentation
review as physical device acceptance.

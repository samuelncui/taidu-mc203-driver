# Development

Keep changes specific to the MC203SE 2.4 GHz receiver profile. The adapter owns USB capture and the forwarding of movement, wheel and five buttons; gestures, remapping and scrolling effects [belong to other software](design.md#gestures-and-scrolling). Preserve [the design invariants](design.md), and add only the mechanism needed for a current requirement. This project is unreleased: the install receipt accepts the current version only, so change paired pieces together instead of adding compatibility shims.

## Source map and conventions

- [Receiver and acquisition](../src/receiver.mm) and [report conversion](../src/report.hpp) own the physical input boundary. Keep USB callbacks free of synchronous IPC and file access. Discard undecodable frames, recover failed resources in the owner loop and keep listening for devices. Backend loss must not release valid USB ownership; never replay stale input.
- [Virtual mouse backend](../src/virtual_mouse_backend.cpp) uses the pinned official Karabiner client. Preserve whole-frame movement splitting and bounded outstanding requests. The official package 8.6.0 / driver 1.8.0 is installed separately and remains unmodified.

Keep the English and Simplified Chinese user guides aligned when changing public commands or acceptance claims.

## Build and checks

On macOS with Xcode Command Line Tools, initialize the pinned submodule, then run:

```sh
git submodule update --init --recursive
make -j4 check
```

The gate builds the receiver and the button probe; runs C++/Objective-C++ and Python tests, Clang analysis, shell syntax and plist checks. State the exact command and measurement boundary when reporting performance. Follow the local environment's required execution permissions for builds and tests. Builds carry no version number; identify one by its source revision.

A privileged AppleScript process may be denied access to a checkout under
Documents even after administrator authorization. For that execution path, copy
this tree, which `install.sh` resolves relative to `$0`, into a private temporary
directory: `scripts/install.sh`, `scripts/service.sh`, `scripts/launchd/*.plist`
and `build/mc203se-receiver`. Verify byte identity and invoke
`scripts/install.sh` there. Remove the staging directory after verification; no
Documents or TCC permission change is needed for this installation path.

Pure tests and observed device behavior are different evidence levels. Use [validation](validation.md) for the current state. [`button-probe`](../tools/button_probe.cpp) is a read-only observer of the virtual mouse's button transitions. Do not run two receiver owners. Keep raw input logs, serial numbers and personal captures out of issues and commits.

## Documentation changes

User guides live in `docs/`; design, conventions and validation evidence live in
`.agents/`. Root README and CONTRIBUTING files are short entrypoints; licenses
stay in their standard locations. Keep one explanation per fact and align the
English and Chinese setup guides.

For a full documentation review, use the reusable `audience-doc-review` workflow:
two new empty-context reviewers read the complete user and developer sets
respectively, independently of the writers. Integrate their findings and verify
links, commands and claims against the source. Record coverage and remaining
gaps in [validation](validation.md), without treating documentation review as
physical device acceptance.

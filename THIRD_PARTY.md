# Third-party software

`deps/karabiner` is the unmodified Git submodule
[Karabiner-DriverKit-VirtualHIDDevice](https://github.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice),
pinned to `ac836ed8a974cd5182495251855cabdb762f50cb`.

- The repository's top-level license is the Unlicense.
- Included pqrs client headers carry the Boost Software License 1.0.
- Vendored headers, including Asio, spdlog/fmt and supporting libraries, retain
  their own copyright and license notices in the submodule.

The project's MIT license does not replace these notices. Keep the submodule
and its notices when distributing source, and review the included dependency
licenses before distributing binaries.

The separately installed official Karabiner package provides its signed daemon
and DriverKit extension. This repository does not redistribute or modify that
package and is not affiliated with its maintainers.

`compat/mac-mouse-fix` contains an optional source patch for Mac Mouse Fix
2.2.5 at revision `c4340078240f19e3ad457de8289179c5a7c096ed`, with its MIT
copyright and license notice. The patch is not built or installed by this
project. Newer Mac Mouse Fix versions use a different license; this notice
does not cover code from those versions.

The runtime's MIT-derived action and scrolling strategies have their notice in
[`effects-MIT.txt`](compat/mac-mouse-fix/effects-MIT.txt) and detailed
[provenance](compat/mac-mouse-fix/effects-provenance.md). The separately marked
GPL `TouchSimulator.m` implementation is not included.

`deps/libyaml` contains an unmodified parser subset of libyaml 0.2.5, under MIT.
Its [license](deps/libyaml/LICENSE) and [source archive checksum](deps/libyaml/README.md)
are retained. It is compiled into the config loader; no system YAML installation
is required.

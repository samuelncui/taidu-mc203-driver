# libyaml parser subset

Unmodified source from libyaml 0.2.5, MIT license (see LICENSE).
Upstream: https://github.com/yaml/libyaml/tree/0.2.5
Release archive: https://pyyaml.org/download/libyaml/yaml-0.2.5.tar.gz
Archive SHA-256:
`c642ae9b75fee120b2d96c712538bd2cf283228d2337df2cf2988e3c02678ef4`

Vendored files are `include/yaml.h`, `src/yaml_private.h` and the parser's
`src/api.c`, `src/reader.c`, `src/scanner.c`, `src/parser.c`. No generated
configuration files, binaries, emitter, document loader or dumper are included.

Compile the C sources with `-I deps/libyaml/include -DYAML_DECLARE_STATIC
-DYAML_VERSION_MAJOR=0 -DYAML_VERSION_MINOR=2 -DYAML_VERSION_PATCH=5
-DYAML_VERSION_STRING='"0.2.5"'`. No configure step or system libyaml is needed.
The public upstream header declares emitter/loader APIs that this parser-only
subset does not implement; the application uses the event parser exclusively.

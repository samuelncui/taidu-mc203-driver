#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu

[ "$#" -ge 2 ] && [ "$#" -le 3 ] || { echo "Usage: $0 APP CERTIFICATE_SHA1_OR_DASH [KEYCHAIN]" >&2; exit 2; }
app=$1 identity=$2 keychain=${3:-}
if [ "$identity" != - ]; then
    [ "${#identity}" -eq 40 ] || { echo 'Signing identity must be an exact certificate SHA-1 fingerprint.' >&2; exit 1; }
    case "$identity" in *[!0-9a-fA-F]*) echo 'Invalid signing certificate fingerprint.' >&2; exit 1;; esac
fi
set -- --force --sign "$identity" --identifier org.mc203se.input --timestamp=none
if [ "$identity" != - ]; then
    requirement="identifier \"org.mc203se.input\" and certificate leaf = H\"$identity\""
    set -- "$@" --requirements "=designated => $requirement"
fi
if [ -n "$keychain" ]; then set -- "$@" --keychain "$keychain"; fi
codesign "$@" "$app"
codesign --verify --strict "$app"

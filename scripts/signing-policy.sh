#!/bin/sh
# SPDX-License-Identifier: MIT
# Read-only signing preflight. Output is a public identity/artifact snapshot;
# callers may compare it after copying without reading a keychain or TCC data.
set -eu
LC_ALL=C
export LC_ALL

fail() {
    echo "$*" >&2
    exit 1
}
requirement() {
    display=$(codesign -d -r- "$1" 2>/dev/null) || fail "Cannot read designated requirement: $1"
    expression=$(printf '%s\n' "$display" | awk '
      /^(# )?designated => / {
        sub(/^(# )?designated => /, ""); result=$0; count++
      }
      END { if (count != 1 || result == "") exit 1; print result }') ||
        fail "Expected exactly one designated requirement: $1"
    csreq -r "=$expression" -t || fail "Invalid designated requirement: $1"
}
code_hash() {
    details=$(codesign -d --verbose=4 "$1" 2>&1) || fail "Cannot inspect code hash: $1"
    hash=$(printf '%s\n' "$details" | awk '/^CDHash=/ { sub(/^CDHash=/, ""); result=$0; count++ }
        END { if (count != 1) exit 1; print result }') || fail "Expected one code hash: $1"
    printf '%s\n' "$hash" | grep -Eq '^[[:xdigit:]]{40}$' || fail "Expected one code hash: $1"
    printf '%s\n' "$hash"
}

[ "$#" -ge 2 ] && [ "$#" -le 3 ] || fail "Usage: sh $0 CANDIDATE INSTALLED_OR_DASH [--allow-signing-change]"
candidate=$1 previous=$2 allow_change=${3:-}
case "$allow_change" in ''|--allow-signing-change) ;; *) fail "Unknown signing policy option: $allow_change";; esac

codesign --verify --deep --strict "$candidate" || fail "Candidate signature is invalid: $candidate"
candidate_requirement=$(requirement "$candidate")
printf '%s\n' "$candidate_requirement" | grep -Eq '^identifier "org\.mc203se\.input" and certificate leaf = H"[[:xdigit:]]{40}"$' ||
    fail "Install requires a certificate-signed app with the exact identifier and certificate-leaf-pin designated requirement; ad-hoc and weaker requirements are not installable."
# This checks the actual certificate/CMS signature, not just the embedded text.
codesign --verify --deep --strict -R "=$candidate_requirement" "$candidate" ||
    fail "Candidate does not satisfy its certificate-pinned requirement: $candidate"
candidate_hash=$(code_hash "$candidate")

previous_requirement=none
previous_hash=none
if [ "$previous" != - ]; then
    codesign --verify --deep --strict -R '=identifier "org.mc203se.input"' "$previous" ||
        fail "Installed app signature or identifier is invalid; restore the original installation baseline."
    previous_requirement=$(requirement "$previous")
    previous_hash=$(code_hash "$previous")
    continuity=yes
    if ! codesign --verify --deep --strict -R "=$previous_requirement" "$candidate"; then continuity=no; fi
    # Canonical equality also rejects a legacy/broadened DR that would allow a
    # different certificate merely because it still claims the same identifier.
    if [ "$continuity" != yes ] || [ "$candidate_requirement" != "$previous_requirement" ]; then
        [ "$allow_change" = --allow-signing-change ] ||
            fail "Signing identity changed. Normal updates must satisfy the installed app's complete designated requirement; use --allow-signing-change only for an explicit one-time certificate migration."
        echo "Explicit signing migration: the new certificate identity may require one manual Accessibility reauthorization." >&2
    fi
fi

printf 'candidate_requirement=%s\ncandidate_cdhash=%s\ninstalled_requirement=%s\ninstalled_cdhash=%s\n' \
    "$candidate_requirement" "$candidate_hash" "$previous_requirement" "$previous_hash"

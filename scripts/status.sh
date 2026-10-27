#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

prefix='/Library/Application Support/MC203SE'
binary="$prefix/mc203se-receiver"
subsystem='org.mc203se.adapter'

for directory in /Library '/Library/Application Support'; do
    if [ -L "$directory" ] || [ ! -d "$directory" ] || [ "$(stat -f %u "$directory")" != 0 ]; then
        echo "Install parent is not a root-owned plain directory: $directory" >&2
        exit 1
    fi
    directory_mode=$(stat -f %Lp "$directory")
    [ "$((0$directory_mode & 022))" -eq 0 ] || { echo "Install parent is group/world writable: $directory" >&2; exit 1; }
done
if [ -L "$prefix" ]; then
    echo "Refusing symlink install directory: $prefix" >&2
    exit 1
fi
if [ -d "$prefix" ] && [ -f "$binary" ] && [ ! -L "$binary" ] && [ -x "$binary" ]; then
    [ "$(stat -f %u "$prefix")" = 0 ] || { echo "Install directory is not root-owned." >&2; exit 1; }
    [ "$(stat -f %u "$binary")" = 0 ] || { echo "Receiver binary is not root-owned." >&2; exit 1; }
    prefix_mode=$(stat -f %Lp "$prefix")
    binary_mode=$(stat -f %Lp "$binary")
    [ "$((0$prefix_mode & 022))" -eq 0 ] || { echo "Install directory is group/world writable." >&2; exit 1; }
    [ "$((0$binary_mode & 022))" -eq 0 ] || { echo "Receiver binary is group/world writable." >&2; exit 1; }
    "$binary" --check || echo "Receiver check failed with exit status $?; service state follows." >&2
else
    echo "Receiver adapter is not installed."
fi

for label in org.mc203se.adapter org.mc203se.karabiner-daemon; do
    echo "$label:"
    if launchctl print "system/$label" >/dev/null 2>&1; then
        launchctl print "system/$label" | awk '/state =|pid =|last exit code =/ { print }'
    else
        echo "$label: not loaded"
    fi
done
echo "Recent adapter state (unified log subsystem $subsystem):"
log show --last 10m --style compact --info --predicate 'subsystem == "org.mc203se.adapter" && process == "mc203se-receiver"'

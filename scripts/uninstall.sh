#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$project_dir/scripts/service.sh"

prefix='/Library/Application Support/MC203SE'
binary="$prefix/mc203se-receiver"
binary_new="$prefix/mc203se-receiver.new"
binary_old="$prefix/mc203se-receiver.previous"
state_file="$prefix/install-state"
state_tmp="$prefix/install-state.new"
adapter_job='/Library/LaunchDaemons/org.mc203se.adapter.plist'
daemon_job='/Library/LaunchDaemons/org.mc203se.karabiner-daemon.plist'
daemon='/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice/Applications/Karabiner-VirtualHIDDevice-Daemon.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Daemon'

fail() { echo "$*" >&2; exit 1; }
path_exists() { [ -e "$1" ] || [ -L "$1" ]; }
root_directory() {
    [ ! -L "$1" ] && [ -d "$1" ] || fail "Not a plain directory: $1"
    [ "$(stat -f %u "$1")" = 0 ] || fail "Directory is not root-owned: $1"
    mode_bits=$(stat -f %Lp "$1")
    [ "$((0$mode_bits & 022))" -eq 0 ] || fail "Directory is group/world writable: $1"
}
root_file() {
    [ ! -L "$1" ] && [ -f "$1" ] || fail "Not a plain file: $1"
    [ "$(stat -f %u "$1")" = 0 ] || fail "File is not root-owned: $1"
    mode_bits=$(stat -f %Lp "$1")
    [ "$((0$mode_bits & 022))" -eq 0 ] || fail "File is group/world writable: $1"
}
loaded_job_program_matches() {
    launchctl print "system/$1" 2>/dev/null | awk -v expected="$2" '
      /^[[:space:]]*program[[:space:]]*=/ {
        sub(/^[[:space:]]*program[[:space:]]*=[[:space:]]*/, "")
        if ($0 == expected) found=1
      }
      END { exit !found }'
}
check_job_plist() {
    plist=$1 label=$2 executable=$3 has_run_arg=$4
    [ "$(/usr/libexec/PlistBuddy -c 'Print :Label' "$plist" 2>/dev/null)" = "$label" ] ||
        fail "Unexpected launchd label in $plist"
    [ "$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$plist" 2>/dev/null)" = "$executable" ] ||
        fail "Unexpected launchd executable in $plist"
    if [ "$has_run_arg" = yes ]; then
        [ "$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:1' "$plist" 2>/dev/null)" = --run ] ||
            fail "Unexpected receiver launchd arguments in $plist"
    else
        ! /usr/libexec/PlistBuddy -c 'Print :ProgramArguments:1' "$plist" >/dev/null 2>&1 ||
            fail "Unexpected extra daemon arguments in $plist"
    fi
    ! /usr/libexec/PlistBuddy -c 'Print :ProgramArguments:2' "$plist" >/dev/null 2>&1 ||
        fail "Unexpected extra launchd arguments in $plist"
    ! /usr/libexec/PlistBuddy -c 'Print :Program' "$plist" >/dev/null 2>&1 ||
        fail "Unexpected launchd Program override in $plist"
}

[ "$#" -eq 0 ] || { echo "Usage: sudo $0" >&2; exit 2; }
[ "$(id -u)" = 0 ] || { echo "Uninstall requires sudo." >&2; exit 3; }
root_directory /Library
root_directory '/Library/Application Support'
root_directory /Library/LaunchDaemons
if path_exists "$prefix"; then root_directory "$prefix"; fi

if ! path_exists "$state_file"; then
    for path in "$binary" "$binary_new" "$binary_old" "$state_tmp" "$adapter_job" "$daemon_job"; do
        path_exists "$path" && fail "Install ownership is unknown; preserving $path"
    done
    job_loaded org.mc203se.adapter && fail "Receiver launchd ownership is unknown; refusing removal."
    job_loaded org.mc203se.karabiner-daemon && fail "Karabiner launchd ownership is unknown; refusing removal."
    echo "MC203SE adapter is not installed."
    exit 0
fi

root_directory "$prefix"
root_file "$state_file"
state_lines=$(wc -l < "$state_file" | tr -d ' ')
state_format=$(sed -n '1p' "$state_file")
[ "$state_format:$state_lines" = format=3:2 ] ||
    fail "Unsupported or invalid install receipt: $state_file. Remove an earlier version with its own uninstall.sh."
state_daemon_owned=$(sed -n '2p' "$state_file")
case "$state_daemon_owned" in daemon_job_owned=yes|daemon_job_owned=no) ;; *) fail "Invalid daemon ownership in $state_file";; esac

for path in "$binary" "$binary_new" "$binary_old" "$state_tmp"; do
    if path_exists "$path"; then root_file "$path"; fi
done
if path_exists "$adapter_job"; then
    root_file "$adapter_job"
    check_job_plist "$adapter_job" org.mc203se.adapter "$binary" yes
elif job_loaded org.mc203se.adapter; then
    fail "Receiver launchd job is loaded but its plist is missing."
fi
if job_loaded org.mc203se.adapter; then
    loaded_job_program_matches org.mc203se.adapter "$binary" || fail "Loaded receiver job has an unexpected executable."
fi

case "$state_daemon_owned" in
    daemon_job_owned=yes)
        if path_exists "$daemon_job"; then
            root_file "$daemon_job"
            check_job_plist "$daemon_job" org.mc203se.karabiner-daemon "$daemon" no
        elif job_loaded org.mc203se.karabiner-daemon; then
            fail "Owned Karabiner launchd job is loaded but its plist is missing."
        fi
        if job_loaded org.mc203se.karabiner-daemon; then
            loaded_job_program_matches org.mc203se.karabiner-daemon "$daemon" ||
                fail "Loaded Karabiner job has an unexpected executable."
        fi
        ;;
    daemon_job_owned=no)
        path_exists "$daemon_job" && fail "Receipt says Karabiner job is shared; refusing to remove $daemon_job"
        job_loaded org.mc203se.karabiner-daemon && fail "Receipt says Karabiner job is shared; refusing to stop it"
        ;;
esac

# Every path is validated before stopping or deleting anything. The official
# Karabiner driver, daemon app, logs, socket data, and package receipt are shared.
stop_job org.mc203se.adapter 20 || fail "Receiver stop failed; daemon and installed files were preserved."
if [ "$state_daemon_owned" = daemon_job_owned=yes ]; then
    stop_job org.mc203se.karabiner-daemon 20 || fail "Owned daemon stop failed; installed files were preserved."
fi
rm -f "$adapter_job" "$binary" "$binary_new" "$binary_old" "$state_tmp" "$state_file"
if [ "$state_daemon_owned" = daemon_job_owned=yes ]; then rm -f "$daemon_job"; fi
rmdir "$prefix" 2>/dev/null || echo "Additional files remain in MC203SE; preserved for inspection." >&2
echo "Adapter and owned launchd jobs removed. Official Karabiner driver, daemon app, and shared data retained."
echo "Reinsert the TAIDU receiver to restore native USB bindings. Its original button fault may return."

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
control_socket="$prefix/control.sock"
state_file="$prefix/install-state"
state_tmp="$prefix/install-state.new"
agent_app="$prefix/MC203SE.app"
agent_new="$prefix/MC203SE.new.app"
agent_old="$prefix/MC203SE.previous.app"
agent_binary="$agent_app/Contents/MacOS/mc203se"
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

agent_bundle_paths() {
    bundle=$1 bundle_owner=$2
    for directory in "$bundle" "$bundle/Contents" "$bundle/Contents/MacOS" "$bundle/Contents/_CodeSignature"; do
        path_exists "$directory" || continue
        [ ! -L "$directory" ] && [ -d "$directory" ] || fail "Not a plain bundle directory: $directory"
        if [ "$bundle_owner" = root ]; then root_directory "$directory"; fi
    done
    for file in "$bundle/Contents/Info.plist" "$bundle/Contents/MacOS/mc203se" "$bundle/Contents/_CodeSignature/CodeResources"; do
        path_exists "$file" || continue
        [ ! -L "$file" ] && [ -f "$file" ] || fail "Not a plain bundle file: $file"
        if [ "$bundle_owner" = root ]; then root_file "$file"; fi
    done
    find "$bundle" -print | while IFS= read -r entry; do
        case "$entry" in
            "$bundle"|"$bundle/Contents"|"$bundle/Contents/MacOS"|"$bundle/Contents/_CodeSignature"|\
            "$bundle/Contents/Info.plist"|"$bundle/Contents/MacOS/mc203se"|"$bundle/Contents/_CodeSignature/CodeResources") ;;
            *) fail "Unexpected bundle entry; preserving it: $entry" ;;
        esac
    done || fail "Bundle structure validation failed: $bundle"
}
agent_bundle_remove() {
    remove_bundle=$1
    # The ownership receipt also covers an interrupted staging copy. Validate
    # every existing entry, then remove only known files and empty directories.
    agent_bundle_paths "$remove_bundle" root
    rm -f "$remove_bundle/Contents/MacOS/mc203se" "$remove_bundle/Contents/Info.plist" "$remove_bundle/Contents/_CodeSignature/CodeResources"
    for remove_directory in "$remove_bundle/Contents/MacOS" "$remove_bundle/Contents/_CodeSignature" "$remove_bundle/Contents" "$remove_bundle"; do
        if path_exists "$remove_directory"; then rmdir "$remove_directory"; fi
    done
}
agent_process_running() {
    process_list=$(ps -axo command=) || fail "Cannot inspect running session processes"
    printf '%s\n' "$process_list" | awk -v executable="$agent_binary" '
      { sub(/^[[:space:]]*/, ""); if ($0 == executable || index($0, executable " ") == 1) found=1 }
      END { exit !found }'
}
agent_must_be_stopped() {
    agent_process_running && fail "MC203SE session agent is running; run sh scripts/session.sh disable as its user before updating or uninstalling."
    console_user=$(stat -f %u /dev/console) || fail "Cannot identify the console user"
    case "$console_user" in ''|*[!0-9]*) fail "Invalid console user";; esac
    user_processes=$(ps -axo uid=) || fail "Cannot inspect active user sessions"
    session_uids=$(printf '%s\n%s\n' "$console_user" "$user_processes" | awk '$1 ~ /^[0-9]+$/ && $1 > 0 && !seen[$1]++ { print $1 }')
    for session_uid in $session_uids; do
        if launchctl print "gui/$session_uid/org.mc203se.input" >/dev/null 2>&1; then
            fail "MC203SE user job is loaded for UID $session_uid; run sh scripts/session.sh disable as that user first."
        fi
    done
}

[ "$#" -eq 0 ] || { echo "Usage: sudo $0" >&2; exit 2; }
[ "$(id -u)" = 0 ] || { echo "Uninstall requires sudo." >&2; exit 3; }
root_directory /Library
root_directory '/Library/Application Support'
root_directory /Library/LaunchDaemons
if path_exists "$prefix"; then root_directory "$prefix"; fi

if ! path_exists "$state_file"; then
    for path in "$binary" "$binary_new" "$binary_old" "$state_tmp" "$adapter_job" "$daemon_job" "$agent_app" "$agent_new" "$agent_old"; do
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
[ "$state_format:$state_lines" = format=2:3 ] || fail "Unsupported or invalid install receipt: $state_file"
[ "$(sed -n '3p' "$state_file")" = agent_bundle_owned=yes ] || fail "Invalid agent ownership in $state_file"
state_daemon_owned=$(sed -n '2p' "$state_file")
case "$state_daemon_owned" in daemon_job_owned=yes|daemon_job_owned=no) ;; *) fail "Invalid daemon ownership in $state_file";; esac
for bundle in "$agent_app" "$agent_new" "$agent_old"; do
    if path_exists "$bundle"; then
        agent_bundle_paths "$bundle" root
    fi
done
agent_must_be_stopped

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
agent_must_be_stopped
for bundle in "$agent_app" "$agent_new" "$agent_old"; do
    if path_exists "$bundle"; then agent_bundle_remove "$bundle"; fi
done
rm -f "$adapter_job" "$binary" "$binary_new" "$binary_old" "$state_tmp" "$state_file"
# The stopped receiver no longer owns a leftover control socket.
if [ -S "$control_socket" ]; then rm -f "$control_socket"; fi
if [ "$state_daemon_owned" = daemon_job_owned=yes ]; then rm -f "$daemon_job"; fi
rmdir "$prefix" 2>/dev/null || echo "Additional files remain in MC203SE; preserved for inspection." >&2
# Users who are not logged in still have a session job plist. Remove it as that
# user, so their next login does not start a missing app.
for user_plist in /Users/*/Library/LaunchAgents/org.mc203se.input.plist; do
    [ -f "$user_plist" ] && [ ! -L "$user_plist" ] || continue
    plist_owner=$(stat -f %u "$user_plist") || continue
    case "$plist_owner" in ''|0|*[!0-9]*) continue;; esac
    [ "$(/usr/libexec/PlistBuddy -c 'Print :Label' "$user_plist" 2>/dev/null)" = org.mc203se.input ] || continue
    sudo -u "#$plist_owner" rm -f "$user_plist" || echo "Could not remove $user_plist; remove it as that user." >&2
done
echo "Adapter, owned session bundle and owned launchd jobs removed. Official Karabiner driver, daemon app, and shared data retained."
echo "Reinsert the TAIDU receiver to restore native USB bindings. Its original button fault may return."

#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$project_dir/scripts/service.sh"
agent_app='/Library/Application Support/MC203SE/MC203SE.app'
agent_binary="$agent_app/Contents/MacOS/mc203se"
label=org.mc203se.input
user_uid=$(id -u)
domain="gui/$user_uid"
source_plist="$project_dir/scripts/launchd/$label.plist"
user_directory="$HOME/Library/LaunchAgents"
user_plist="$user_directory/$label.plist"
temp_plist="$user_plist.new"

fail() {
    echo "$*" >&2
    exit 1
}
path_exists() {
    [ -e "$1" ] || [ -L "$1" ]
}
owned_directory() {
    [ ! -L "$1" ] && [ -d "$1" ] || fail "Not a plain directory: $1"
    [ "$(stat -f %u "$1")" = "$2" ] || fail "Unexpected directory owner: $1"
    permissions=$(stat -f %Lp "$1")
    [ "$((0$permissions & 022))" -eq 0 ] || fail "Directory is group/world writable: $1"
}
owned_file() {
    [ ! -L "$1" ] && [ -f "$1" ] || fail "Not a plain file: $1"
    [ "$(stat -f %u "$1")" = "$2" ] || fail "Unexpected file owner: $1"
    permissions=$(stat -f %Lp "$1")
    [ "$((0$permissions & 022))" -eq 0 ] || fail "File is group/world writable: $1"
}
check_session_plist() {
    plist=$1
    plutil -lint "$plist" >/dev/null || fail "Invalid session plist: $plist"
    [ "$(/usr/libexec/PlistBuddy -c 'Print :Label' "$plist")" = "$label" ] || fail "Unexpected session label: $plist"
    [ "$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$plist")" = "$agent_binary" ] || fail "Unexpected session executable: $plist"
    [ "$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:1' "$plist")" = --agent ] || fail "Unexpected session arguments: $plist"
    ! /usr/libexec/PlistBuddy -c 'Print :ProgramArguments:2' "$plist" >/dev/null 2>&1 || fail "Unexpected extra session arguments: $plist"
    ! /usr/libexec/PlistBuddy -c 'Print :Program' "$plist" >/dev/null 2>&1 || fail "Unexpected session Program override: $plist"
}
session_loaded() {
    launchctl print "$domain/$label" >/dev/null 2>&1
}
session_program_matches() {
    launchctl print "$domain/$label" 2>/dev/null | awk -v expected="$agent_binary" '
      /^[[:space:]]*program[[:space:]]*=/ {
        sub(/^[[:space:]]*program[[:space:]]*=[[:space:]]*/, "")
        if ($0 == expected) found=1
      }
      END { exit !found }'
}
session_pid() {
    snapshot=$(launchctl print "$domain/$label" 2>/dev/null) || return 1
    printf '%s\n' "$snapshot" | awk '
      /^[[:space:]]*pid[[:space:]]*=/ {
        sub(/^[[:space:]]*pid[[:space:]]*=[[:space:]]*/, ""); print; exit
      }'
}
session_process_running() {
    snapshot=$(ps -axo uid=,command=) || fail "Cannot inspect session processes"
    printf '%s\n' "$snapshot" | awk -v expected_uid="$user_uid" -v executable="$agent_binary" '
      $1 == expected_uid {
        sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")
        if ($0 == executable || index($0, executable " ") == 1) found=1
      }
      END { exit !found }'
}
stop_session() {
    previous_pid=
    if session_loaded; then
        session_program_matches || fail "Loaded session job has an unexpected executable; preserving it."
        previous_pid=$(session_pid) || fail "Cannot inspect session job before stopping it."
        case "$previous_pid" in '') ;; *[!0-9]*|0*) fail "Invalid session job PID; preserving it.";; esac
        launchctl bootout "$domain/$label" || fail "Session bootout failed; installed files preserved."
    fi
    tries=0
    while :; do
        if ! session_loaded && { [ -z "$previous_pid" ] || process_stopped "$previous_pid"; } && ! session_process_running; then return 0; fi
        [ "$tries" -lt 20 ] || fail "Session stop timed out; inspect this user's job/process before retrying."
        sleep 1
        tries=$((tries + 1))
    done
}
check_installed_agent() {
    for directory in /Library '/Library/Application Support' '/Library/Application Support/MC203SE' "$agent_app" "$agent_app/Contents" "$agent_app/Contents/MacOS" "$agent_app/Contents/_CodeSignature"; do
        owned_directory "$directory" 0
    done
    for file in "$agent_app/Contents/Info.plist" "$agent_binary" "$agent_app/Contents/_CodeSignature/CodeResources"; do owned_file "$file" 0; done
    [ -x "$agent_binary" ] || fail "Installed agent is not executable."
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$agent_app/Contents/Info.plist")" = "$label" ] || fail "Unexpected installed bundle identifier."
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$agent_app/Contents/Info.plist")" = mc203se ] || fail "Unexpected installed bundle executable."
    codesign --verify --deep --strict -R='identifier "org.mc203se.input"' "$agent_app" || fail "Installed session bundle signature verification failed."
}

[ "$#" -eq 1 ] || fail "Usage: sh $0 enable|disable|status"
case "$1" in enable|disable|status) ;; *) fail "Usage: sh $0 enable|disable|status";; esac
[ "$user_uid" -ne 0 ] || fail "Run session.sh as the logged-in user, without sudo."
owned_directory "$HOME" "$user_uid"
if path_exists "$HOME/Library"; then owned_directory "$HOME/Library" "$user_uid"; fi
if path_exists "$user_directory"; then owned_directory "$user_directory" "$user_uid"; fi
if path_exists "$user_plist"; then owned_file "$user_plist" "$user_uid"; check_session_plist "$user_plist"; fi
if session_loaded; then
    path_exists "$user_plist" || fail "Loaded session job has no owned plist; preserving it."
    session_program_matches || fail "Loaded session job has an unexpected executable; preserving it."
fi

case "$1" in
    enable)
        check_installed_agent
        check_session_plist "$source_plist"
        if session_loaded; then echo "MC203SE session job is already enabled for UID $user_uid."; exit 0; fi
        ! session_process_running || fail "An MC203SE agent is already running outside this user's job; stop it first."
        if [ ! -d "$HOME/Library" ]; then mkdir -m 0755 "$HOME/Library"; fi
        if [ ! -d "$user_directory" ]; then mkdir -m 0755 "$user_directory"; fi
        [ ! -e "$temp_plist" ] && [ ! -L "$temp_plist" ] || fail "Session plist temp already exists: $temp_plist"
        install -m 0644 "$source_plist" "$temp_plist"
        mv -f "$temp_plist" "$user_plist"
        launchctl bootstrap "$domain" "$user_plist"
        echo "MC203SE session job enabled for UID $user_uid."
        echo "Request Accessibility when ready: \"$agent_binary\" permissions"
        ;;
    disable)
        stop_session
        if path_exists "$user_plist"; then rm -f "$user_plist"; fi
        echo "MC203SE session job disabled. Your configuration is preserved."
        ;;
    status)
        if session_loaded; then launchctl print "$domain/$label"; else echo "MC203SE session job is disabled for UID $user_uid."; fi
        ;;
esac

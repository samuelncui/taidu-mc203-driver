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
agent_app="$prefix/MC203SE.app"
agent_new="$prefix/MC203SE.new.app"
agent_old="$prefix/MC203SE.previous.app"
agent_binary="$agent_app/Contents/MacOS/mc203se"
agent_source="$project_dir/build/MC203SE.app"
daemon_app='/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice/Applications/Karabiner-VirtualHIDDevice-Daemon.app'
daemon="$daemon_app/Contents/MacOS/Karabiner-VirtualHIDDevice-Daemon"
daemon_socket='/Library/Application Support/org.pqrs/tmp/rootonly/karabiner_virtual_hid_device_service.sock'
adapter_job='/Library/LaunchDaemons/org.mc203se.adapter.plist'
daemon_job='/Library/LaunchDaemons/org.mc203se.karabiner-daemon.plist'
# Karabiner-Elements registers this job for the same shared daemon.
external_daemon_label=org.pqrs.service.daemon.Karabiner-VirtualHIDDevice-Daemon
adapter_source="$project_dir/scripts/launchd/org.mc203se.adapter.plist"
daemon_source="$project_dir/scripts/launchd/org.mc203se.karabiner-daemon.plist"

mode=${1:---check}
signing_change=${2:-}
case "$mode" in --check|--install) ;; *) echo "Usage: $0 [--check|--install] [--allow-signing-change]" >&2; exit 2;; esac
[ "$#" -le 2 ] || { echo "Usage: $0 [--check|--install] [--allow-signing-change]" >&2; exit 2; }
case "$signing_change" in ''|--allow-signing-change) ;; *) echo "Unexpected option: $signing_change" >&2; exit 2;; esac

fail() {
    echo "$*" >&2
    exit 1
}
path_exists() {
    [ -e "$1" ] || [ -L "$1" ]
}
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
daemon_running() {
    ps -axo uid=,command= | awk -v executable="$daemon" '
      { line=$0; sub(/^[[:space:]]*0[[:space:]]+/, "", line);
        if (line == executable) found=1 }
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
read_state() {
    state_daemon_owned=
    path_exists "$state_file" || return 1
    root_file "$state_file"
    state_lines=$(wc -l < "$state_file" | tr -d ' ')
    state_format=$(sed -n '1p' "$state_file")
    [ "$state_format:$state_lines" = format=2:3 ] || fail "Unsupported or invalid install receipt: $state_file"
    [ "$(sed -n '3p' "$state_file")" = agent_bundle_owned=yes ] || fail "Invalid agent ownership in $state_file"
    state_daemon_owned=$(sed -n '2p' "$state_file")
    case "$state_daemon_owned" in daemon_job_owned=yes|daemon_job_owned=no) ;; *) fail "Invalid daemon ownership in $state_file";; esac
    return 0
}
write_state() {
    daemon_owned=$1
    [ ! -L "$state_tmp" ] || fail "Refusing symlink receipt temp: $state_tmp"
    [ ! -e "$state_tmp" ] || fail "Receipt temp already exists: $state_tmp"
    umask 077
    printf 'format=2\ndaemon_job_owned=%s\nagent_bundle_owned=yes\n' "$daemon_owned" > "$state_tmp"
    chown root:wheel "$state_tmp"
    chmod 0644 "$state_tmp"
    mv -f "$state_tmp" "$state_file"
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
agent_bundle_check() {
    bundle=$1 bundle_owner=$2
    agent_bundle_paths "$bundle" "$bundle_owner"
    for directory in "$bundle" "$bundle/Contents" "$bundle/Contents/MacOS" "$bundle/Contents/_CodeSignature"; do
        [ -d "$directory" ] || fail "Missing bundle directory: $directory"
    done
    for file in "$bundle/Contents/Info.plist" "$bundle/Contents/MacOS/mc203se" "$bundle/Contents/_CodeSignature/CodeResources"; do
        [ -f "$file" ] || fail "Missing bundle file: $file"
    done
    [ -x "$bundle/Contents/MacOS/mc203se" ] || fail "Agent executable is not executable: $bundle"
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist")" = org.mc203se.input ] ||
        fail "Unexpected session bundle identifier: $bundle"
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$bundle/Contents/Info.plist")" = mc203se ] ||
        fail "Unexpected session bundle executable: $bundle"
    codesign --verify --deep --strict -R='identifier "org.mc203se.input"' "$bundle" || fail "Session bundle signature verification failed: $bundle"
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

daemon_ready() {
    daemon_running && [ ! -L "$daemon_socket" ] && [ -S "$daemon_socket" ]
}
wait_for_daemon_ready() {
    tries=0
    while [ "$tries" -lt 100 ]; do
        daemon_ready && return 0
        sleep 0.1
        tries=$((tries + 1))
    done
    return 1
}

# Validate every destination before install changes any machine state.
[ -f "$project_dir/build/mc203se-receiver" ] && [ ! -L "$project_dir/build/mc203se-receiver" ] ||
    fail "Build the receiver with make check first."
agent_bundle_check "$agent_source" source
[ -x "$daemon" ] || fail "Install the official Karabiner VirtualHIDDevice 8.6.0 package first."
codesign --verify --deep --strict -R='anchor apple generic and certificate leaf[subject.OU] = "G43BCU2T37" and identifier "org.pqrs.Karabiner-VirtualHIDDevice-Daemon"' "$daemon_app"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$daemon_app/Contents/Info.plist")" = 8.6.0 ] ||
    fail "This build supports Karabiner package 8.6.0 / driver 1.8.0 only."
systemextensionsctl list | awk '
  $1=="*" && $2=="*" && $3=="G43BCU2T37" &&
  $4=="org.pqrs.Karabiner-DriverKit-VirtualHIDDevice" &&
  $5=="(1.8.0/1.8.0)" && /\[activated enabled\]/ { found=1 }
  END { exit !found }' || fail "Enable the official Karabiner driver in System Settings first."
for directory in /Library '/Library/Application Support' /Library/LaunchDaemons; do
    root_directory "$directory"
done
if path_exists "$prefix"; then root_directory "$prefix"; fi
for directory in "$prefix"; do
    [ ! -L "$directory" ] || fail "Refusing symlink path: $directory"
done
for source in "$adapter_source" "$daemon_source"; do plutil -lint "$source" >/dev/null; done
check_job_plist "$adapter_source" org.mc203se.adapter "$binary" yes
check_job_plist "$daemon_source" org.mc203se.karabiner-daemon "$daemon" no

state_present=no
if path_exists "$state_file"; then
    read_state
    state_present=yes
fi
installed_app=$agent_app
if [ "$state_present" = yes ]; then
    [ "$(stat -f %u "$state_file")" = 0 ] || fail "Install receipt is not root-owned."
    # An interrupted swap can leave only the previous app; installation restores
    # it first. A previous app next to the installed one is a stale backup.
    if ! path_exists "$agent_app" && path_exists "$agent_old"; then
        installed_app=$agent_old
        echo "An interrupted update left $agent_old; installation restores it first."
    elif path_exists "$agent_old"; then
        agent_bundle_paths "$agent_old" root
    fi
    if path_exists "$installed_app"; then
        agent_bundle_check "$installed_app" root
    else
        fail "Install receipt exists but the installed app is missing; restore the original installation baseline before updating."
    fi
    for path in "$binary" "$binary_old"; do
        if path_exists "$path"; then root_file "$path"; fi
    done
    if path_exists "$adapter_job"; then
        root_file "$adapter_job"
        check_job_plist "$adapter_job" org.mc203se.adapter "$binary" yes
    elif job_loaded org.mc203se.adapter; then
        fail "Owned receiver job is loaded but its plist is missing."
    fi
    if job_loaded org.mc203se.adapter; then
        loaded_job_program_matches org.mc203se.adapter "$binary" || fail "Loaded receiver job has an unexpected executable."
    fi
else
    for path in "$binary" "$binary_new" "$binary_old" "$adapter_job" "$state_file" "$state_tmp" "$agent_app" "$agent_new" "$agent_old"; do
        path_exists "$path" && fail "Unowned destination already exists: $path"
    done
    job_loaded org.mc203se.adapter && fail "Unowned receiver launchd job already exists."
fi
signing_previous=-
if [ "$state_present" = yes ]; then signing_previous=$installed_app; fi
signing_snapshot=$(sh "$project_dir/scripts/signing-policy.sh" "$agent_source" "$signing_previous" "$signing_change") ||
    fail "Signing policy preflight failed; installed files and services were left untouched."
[ ! -e "$agent_new" ] && [ ! -L "$agent_new" ] || fail "Session bundle update temp already exists: $agent_new"
agent_must_be_stopped
[ ! -e "$binary_new" ] && [ ! -L "$binary_new" ] || fail "Receiver update temp already exists: $binary_new"
[ ! -e "$state_tmp" ] && [ ! -L "$state_tmp" ] || fail "Receipt temp already exists: $state_tmp"

daemon_owned=no
if [ "$state_present" = yes ]; then
    case "$state_daemon_owned" in
        daemon_job_owned=yes)
            daemon_owned=yes
            if path_exists "$daemon_job"; then
                root_file "$daemon_job"
                check_job_plist "$daemon_job" org.mc203se.karabiner-daemon "$daemon" no
            elif job_loaded org.mc203se.karabiner-daemon; then
                fail "Owned daemon job is loaded but its plist is missing."
            fi
            if job_loaded org.mc203se.karabiner-daemon; then
                loaded_job_program_matches org.mc203se.karabiner-daemon "$daemon" ||
                    fail "Loaded Karabiner job has an unexpected executable."
            fi
            ;;
        daemon_job_owned=no)
            path_exists "$daemon_job" && fail "Unowned Karabiner launchd plist conflicts with this install."
            job_loaded org.mc203se.karabiner-daemon && fail "Unowned Karabiner launchd job conflicts with this install."
            ;;
    esac
else
    path_exists "$daemon_job" && fail "Unowned Karabiner launchd plist already exists."
    job_loaded org.mc203se.karabiner-daemon && fail "Unowned Karabiner launchd job already exists."
fi

daemon_is_running=no
socket_check_deferred=no
if path_exists "$daemon_socket" && [ -L "$daemon_socket" ]; then
    fail "Refusing symlink daemon socket path: $daemon_socket"
fi
if daemon_running; then
    daemon_is_running=yes
    if [ "$(id -u)" = 0 ]; then
        daemon_ready || fail "Karabiner daemon process exists without its service socket; refusing to start a competitor."
    elif [ "$mode" = --check ]; then
        socket_check_deferred=yes
    else
        fail "Root is required to verify the shared daemon socket before installation."
    fi
fi

echo "Preflight passed. No USB device has been opened."
[ "$socket_check_deferred" != yes ] || echo "Runtime daemon socket readiness could not be checked without root; installation checks it before starting the receiver."
[ "$mode" = --install ] || exit 0
[ "$(id -u)" = 0 ] || fail "Installation requires sudo; --check does not install anything."

if [ ! -d "$prefix" ]; then install -d -o root -g wheel -m 0755 "$prefix"; fi
# Recover an interrupted swap, then drop stale backups from an earlier install.
if ! path_exists "$agent_app" && path_exists "$agent_old"; then
    mv "$agent_old" "$agent_app"
    signing_previous=$agent_app
fi
if path_exists "$agent_old"; then agent_bundle_remove "$agent_old"; fi
if ! path_exists "$binary" && path_exists "$binary_old"; then mv "$binary_old" "$binary"; fi
rm -f "$binary_old"
new_receipt=no
daemon_started=no
receiver_stopped=no
published=no
committed=no
cleanup_install() {
    install_result=$?
    trap - 0 HUP INT TERM
    if [ "$committed" != yes ]; then
        # Roll back to the previous app and receiver, or remove a fresh install.
        if [ "$published" = yes ]; then
            if [ "$state_present" = yes ]; then
                if path_exists "$agent_old"; then
                    if path_exists "$agent_app"; then agent_bundle_remove "$agent_app"; fi
                    mv "$agent_old" "$agent_app" || fail "Cannot restore previous session bundle: $agent_old"
                fi
                # The backup is a hard link, still identical if the swap did not happen.
                if [ "$binary_old" -ef "$binary" ]; then
                    rm -f "$binary_old"
                elif path_exists "$binary_old"; then
                    mv -f "$binary_old" "$binary" || fail "Cannot restore previous receiver: $binary_old"
                fi
            else
                if path_exists "$agent_app"; then agent_bundle_remove "$agent_app"; fi
                rm -f "$binary" "$adapter_job"
            fi
        fi
        if [ "$new_receipt" = yes ]; then
            if [ "$daemon_started" = yes ] && stop_job org.mc203se.karabiner-daemon 20; then rm -f "$daemon_job"; fi
            # A remaining owned daemon job keeps the receipt so uninstall can remove it.
            path_exists "$daemon_job" || rm -f "$state_file"
        fi
        if [ "$receiver_stopped" = yes ] && path_exists "$binary" && path_exists "$adapter_job" &&
            ! job_loaded org.mc203se.adapter; then
            launchctl bootstrap system "$adapter_job" ||
                echo "Could not restart the previous receiver; run: sudo launchctl bootstrap system $adapter_job" >&2
        fi
    fi
    if path_exists "$agent_new"; then agent_bundle_remove "$agent_new"; fi
    rm -f "$binary_new" "$state_tmp"
    exit "$install_result"
}
trap cleanup_install 0
trap 'exit 1' HUP INT TERM
if [ "$state_present" = no ]; then new_receipt=yes; fi

install -d -o root -g wheel -m 0755 "$agent_new" "$agent_new/Contents" "$agent_new/Contents/MacOS" "$agent_new/Contents/_CodeSignature"
install -o root -g wheel -m 0755 "$agent_source/Contents/MacOS/mc203se" "$agent_new/Contents/MacOS/mc203se"
install -o root -g wheel -m 0644 "$agent_source/Contents/Info.plist" "$agent_new/Contents/Info.plist"
install -o root -g wheel -m 0644 "$agent_source/Contents/_CodeSignature/CodeResources" "$agent_new/Contents/_CodeSignature/CodeResources"
agent_bundle_check "$agent_new" root
if [ "$signing_previous" = - ] && path_exists "$agent_app"; then
    fail "An installed app appeared during staging; its identity was not part of preflight and it was preserved."
fi
staged_signing_snapshot=$(sh "$project_dir/scripts/signing-policy.sh" "$agent_new" "$signing_previous" "$signing_change") ||
    fail "Staged signing policy check failed; the installed app was preserved."
[ "$staged_signing_snapshot" = "$signing_snapshot" ] ||
    fail "Candidate or installed signing identity/artifact changed during staging; the installed app was preserved."
install -o root -g wheel -m 0755 "$project_dir/build/mc203se-receiver" "$binary_new"

# Start the shared daemon before publication; it does not use the new files.
# A daemon or Karabiner-Elements job started by other software is never claimed.
if [ "$daemon_is_running" != yes ] && ! job_loaded org.mc203se.karabiner-daemon &&
    ! job_loaded "$external_daemon_label"; then
    # Record ownership first so a failed bootstrap remains safely uninstallable.
    write_state yes
    install -o root -g wheel -m 0644 "$daemon_source" "$daemon_job"
    daemon_owned=yes
    daemon_started=yes
    launchctl bootstrap system "$daemon_job"
fi
wait_for_daemon_ready || fail "Karabiner daemon process and service socket did not become ready; installed files were left unchanged."

# Stop only our verified receiver job, immediately before replacing its files,
# and recheck the user-session stop barrier before replacing its bundle.
stop_job org.mc203se.adapter 20 || fail "Receiver stop failed; its executable and install receipt were left untouched."
receiver_stopped=yes
agent_must_be_stopped
# Cleanup restores both previous artifacts, or removes a fresh install, until
# the new receiver has started.
write_state "$daemon_owned"
published=yes
if path_exists "$agent_app"; then mv "$agent_app" "$agent_old"; fi
mv "$agent_new" "$agent_app"
if path_exists "$binary"; then ln -f "$binary" "$binary_old"; fi
mv -f "$binary_new" "$binary"
install -o root -g wheel -m 0644 "$adapter_source" "$adapter_job"
launchctl bootstrap system "$adapter_job"
committed=yes
if path_exists "$agent_old"; then agent_bundle_remove "$agent_old"; fi
rm -f "$binary_old"
echo "Installed. Keep the mouse in 2.4 GHz mode; the service automatically attempts to acquire existing and newly connected receivers. Check with sh scripts/status.sh."
echo "Release all buttons and confirm a real click and scroll. If forwarding is reported but buttons fail, retain the status instead of repeatedly reinserting the receiver."

echo "Session bundle installed. As your logged-in user, run: sh scripts/session.sh enable"
echo "Request Accessibility only when ready: \"$agent_binary\" permissions"

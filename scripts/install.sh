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
case "$mode" in --check|--install) ;; *) echo "Usage: $0 [--check|--install]" >&2; exit 2;; esac
[ "$#" -le 1 ] || { echo "Usage: $0 [--check|--install]" >&2; exit 2; }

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
    [ "$state_format:$state_lines" = format=3:2 ] ||
        fail "Unsupported or invalid install receipt: $state_file. Remove an earlier version with its own uninstall.sh first."
    state_daemon_owned=$(sed -n '2p' "$state_file")
    case "$state_daemon_owned" in daemon_job_owned=yes|daemon_job_owned=no) ;; *) fail "Invalid daemon ownership in $state_file";; esac
    return 0
}
write_state() {
    daemon_owned=$1
    [ ! -L "$state_tmp" ] || fail "Refusing symlink receipt temp: $state_tmp"
    [ ! -e "$state_tmp" ] || fail "Receipt temp already exists: $state_tmp"
    umask 077
    printf 'format=3\ndaemon_job_owned=%s\n' "$daemon_owned" > "$state_tmp"
    chown root:wheel "$state_tmp"
    chmod 0644 "$state_tmp"
    mv -f "$state_tmp" "$state_file"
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
if [ "$state_present" = yes ]; then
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
    for path in "$binary" "$binary_new" "$binary_old" "$adapter_job" "$state_tmp"; do
        path_exists "$path" && fail "Unowned destination already exists: $path"
    done
    job_loaded org.mc203se.adapter && fail "Unowned receiver launchd job already exists."
fi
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
# Recover an interrupted swap, then drop a stale backup from an earlier install.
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
        # Roll back to the previous receiver, or remove a fresh install.
        if [ "$published" = yes ]; then
            if [ "$state_present" = yes ]; then
                # The backup is a hard link, still identical if the swap did not happen.
                if [ "$binary_old" -ef "$binary" ]; then
                    rm -f "$binary_old"
                elif path_exists "$binary_old"; then
                    mv -f "$binary_old" "$binary" || fail "Cannot restore previous receiver: $binary_old"
                fi
            else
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
    rm -f "$binary_new" "$state_tmp"
    exit "$install_result"
}
trap cleanup_install 0
trap 'exit 1' HUP INT TERM
if [ "$state_present" = no ]; then new_receipt=yes; fi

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

# Stop only our verified receiver job, immediately before replacing its file.
stop_job org.mc203se.adapter 20 || fail "Receiver stop failed; its executable and install receipt were left untouched."
receiver_stopped=yes
# Cleanup restores the previous receiver, or removes a fresh install, until the
# new receiver has started.
write_state "$daemon_owned"
published=yes
if path_exists "$binary"; then ln -f "$binary" "$binary_old"; fi
mv -f "$binary_new" "$binary"
install -o root -g wheel -m 0644 "$adapter_source" "$adapter_job"
launchctl bootstrap system "$adapter_job"
committed=yes
rm -f "$binary_old"
echo "Installed. Keep the mouse in 2.4 GHz mode; the service automatically attempts to acquire existing and newly connected receivers. Check with sh scripts/status.sh."
echo "Release all buttons and confirm a real click and scroll. If forwarding is reported but buttons fail, retain the status instead of repeatedly reinserting the receiver."

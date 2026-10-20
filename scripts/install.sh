#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
prefix='/Library/Application Support/MC203SE'
binary="$prefix/mc203se-receiver"
binary_new="$prefix/mc203se-receiver.new"
state_file="$prefix/install-state"
state_tmp="$prefix/install-state.new"
daemon_app='/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice/Applications/Karabiner-VirtualHIDDevice-Daemon.app'
daemon="$daemon_app/Contents/MacOS/Karabiner-VirtualHIDDevice-Daemon"
daemon_socket='/Library/Application Support/org.pqrs/tmp/rootonly/karabiner_virtual_hid_device_service.sock'
adapter_job='/Library/LaunchDaemons/org.mc203se.adapter.plist'
daemon_job='/Library/LaunchDaemons/org.mc203se.karabiner-daemon.plist'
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
job_loaded() { launchctl print "system/$1" >/dev/null 2>&1; }
job_pid() {
    launchctl print "system/$1" 2>/dev/null | awk '
      /^[[:space:]]*pid[[:space:]]*=/ {
        sub(/^[[:space:]]*pid[[:space:]]*=[[:space:]]*/, "")
        print
        exit
      }'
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
    [ "$state_lines" = 2 ] || fail "Invalid install receipt: $state_file"
    state_format=$(sed -n '1p' "$state_file")
    state_daemon_owned=$(sed -n '2p' "$state_file")
    [ "$state_format" = 'format=1' ] || fail "Unsupported install receipt: $state_file"
    case "$state_daemon_owned" in daemon_job_owned=yes|daemon_job_owned=no) ;; *) fail "Invalid daemon ownership in $state_file";; esac
    return 0
}
write_state() {
    daemon_owned=$1
    [ ! -L "$state_tmp" ] || fail "Refusing symlink receipt temp: $state_tmp"
    [ ! -e "$state_tmp" ] || fail "Receipt temp already exists: $state_tmp"
    umask 077
    printf 'format=1\ndaemon_job_owned=%s\n' "$daemon_owned" > "$state_tmp"
    chown root:wheel "$state_tmp"
    chmod 0644 "$state_tmp"
    mv -f "$state_tmp" "$state_file"
}
daemon_ready() {
    daemon_running && [ ! -L "$daemon_socket" ] && [ -S "$daemon_socket" ]
}
process_stopped() {
    process_snapshot=$(ps -axo pid=,state= 2>/dev/null) || return 1
    [ -n "$process_snapshot" ] || return 1
    printf '%s\n' "$process_snapshot" | awk -v expected="$1" '
      NF >= 2 { rows++ }
      $1 == expected { found=1; if ($2 ~ /^Z/) stopped=1 }
      END {
        if (rows == 0) exit 1
        if (!found || stopped) exit 0
        exit 1
      }'
}
wait_for_job_stop() {
    label=$1 pid=$2 timeout=$3
    tries=0
    while [ "$tries" -lt "$timeout" ]; do
        if ! launchctl print "system/$label" >/dev/null 2>&1; then
            if [ -z "$pid" ] || process_stopped "$pid"; then return 0; fi
        fi
        sleep 1
        tries=$((tries + 1))
    done
    return 1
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
    [ "$(stat -f %u "$state_file")" = 0 ] || fail "Install receipt is not root-owned."
    if path_exists "$binary"; then root_file "$binary"; fi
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
    for path in "$binary" "$binary_new" "$adapter_job" "$state_file" "$state_tmp"; do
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
# Persist ownership before launchd changes, so a later failed install can be safely removed.
write_state "$daemon_owned"

# Stop only our verified receiver job before replacing its executable.
if job_loaded org.mc203se.adapter; then
    previous_adapter_pid=$(job_pid org.mc203se.adapter)
    case "$previous_adapter_pid" in ''|*[!0-9]*) fail "Could not read a valid PID for the loaded receiver job; update stopped before replacement.";; esac
    launchctl bootout system/org.mc203se.adapter
    if ! wait_for_job_stop org.mc203se.adapter "$previous_adapter_pid" 20; then
        fail "Previous receiver process did not exit within 20 seconds; its executable was left untouched. Retry after it stops."
    fi
fi
install -o root -g wheel -m 0755 "$project_dir/build/mc203se-receiver" "$binary_new"
mv -f "$binary_new" "$binary"
install -o root -g wheel -m 0644 "$adapter_source" "$adapter_job"

# A separately running official daemon is shared and is never claimed by this install.
if [ "$daemon_is_running" != yes ] && ! job_loaded org.mc203se.karabiner-daemon; then
    # Record ownership first so a failed bootstrap remains safely uninstallable.
    write_state yes
    install -o root -g wheel -m 0644 "$daemon_source" "$daemon_job"
    daemon_owned=yes
    launchctl bootstrap system "$daemon_job"
fi
wait_for_daemon_ready || fail "Karabiner daemon process and service socket did not become ready; receiver was not started."
launchctl bootstrap system "$adapter_job"
echo "Installed. Wait for 'STATE needs-replug' or 'STATE waiting-for-receiver' in unified log subsystem org.mc203se.adapter, then reinsert the receiver in 2.4 GHz mode."
echo "After sleep, login with an already-connected receiver, or stopping the adapter, a replug may be required."

#!/bin/sh
# SPDX-License-Identifier: MIT
# Shared stop barrier for this product's already-validated launchd jobs.

job_loaded() { launchctl print "system/$1" >/dev/null 2>&1; }

job_pid() {
    job_snapshot=$(launchctl print "system/$1" 2>/dev/null) || return 1
    printf '%s\n' "$job_snapshot" | awk '
      /^[[:space:]]*pid[[:space:]]*=/ {
        sub(/^[[:space:]]*pid[[:space:]]*=[[:space:]]*/, "")
        print
        exit
      }'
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
    wait_label=$1 wait_pid=$2 wait_limit=$3
    wait_tries=0
    while :; do
        if ! job_loaded "$wait_label"; then
            if [ -z "$wait_pid" ] || process_stopped "$wait_pid"; then return 0; fi
        fi
        [ "$wait_tries" -lt "$wait_limit" ] || return 1
        sleep 1
        wait_tries=$((wait_tries + 1))
    done
}

stop_job() {
    stop_label=$1 stop_timeout=$2
    job_loaded "$stop_label" || return 0
    stop_pid=$(job_pid "$stop_label") || {
        echo "Cannot read system/$stop_label before stopping it; inspect its state." >&2
        return 1
    }
    # A loaded job in its throttle interval has no PID and still needs bootout.
    case "$stop_pid" in
        '') ;;
        *[!0-9]*|0*) echo "Invalid PID for system/$stop_label; refusing to stop it." >&2; return 1 ;;
    esac
    launchctl bootout "system/$stop_label" || return 1
    wait_for_job_stop "$stop_label" "$stop_pid" "$stop_timeout" || {
        echo "Stop timed out for system/$stop_label (previous PID ${stop_pid:-none}); inspect launchd and process state before retrying." >&2
        return 1
    }
}

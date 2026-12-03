#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
# Sourced by the gate. When GATE_TIMING_LOCK names a lock file, rows that produce a timing number run while
# this gate holds that lock, and only when the PC has room (GATE_TIMING_MAX_ACTIVE guests or fewer, at least
# GATE_TIMING_MIN_FREE_GB of Windows memory free). Rows without a timing result run without it.
# Prints the number of active guests. Fails (no room) if the list fails, is empty or takes over 60 s.
timing_active() {
    local list
    list=$(timeout -k 5 "${TIMING_READ_TIMEOUT:-60}" "${TIMING_QVM:-tools/qvm}" list 2>/dev/null) || return 1
    [[ -n $list ]] || return 1
    grep -c ' active' <<<"$list" || true
}
timing_free_gb() {
    local free
    free=$(timeout -k 5 "${TIMING_READ_TIMEOUT:-60}" "${TIMING_POWERSHELL:-powershell.exe}" -NoProfile -Command '[int]((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory/1MB)' 2>/dev/null | tr -dc 0-9) || return 1
    [[ -n $free ]] || return 1
    echo "$free"
}
# Room only when both numbers were read and both limits hold. Any failed read is no room.
timing_room() {
    local active free
    active=$(timing_active) || return 1
    free=$(timing_free_gb) || return 1
    (( active <= ${GATE_TIMING_MAX_ACTIVE:-8} && free >= ${GATE_TIMING_MIN_FREE_GB:-16} ))
}
# One timed run per hold: wait for room outside the lock, take it, check again at once, release if room is gone.
timing_lock() {
    [[ -n ${GATE_TIMING_LOCK:-} ]] || return 0
    timing_unlock
    exec {timing_fd}>"$GATE_TIMING_LOCK"
    while true; do
        until timing_room; do sleep 60; done
        flock "$timing_fd"
        timing_room && break
        flock -u "$timing_fd"
    done
    printf 'Timing lock taken %s with %s active guests\n' "$(date '+%I:%M %p')" "$(timing_active)"
}
timing_unlock() {
    [[ -n ${timing_fd:-} ]] || return 0
    flock -u "$timing_fd"
    exec {timing_fd}>&-
    unset timing_fd
    printf 'Timing lock released %s\n' "$(date '+%I:%M %p')"
}

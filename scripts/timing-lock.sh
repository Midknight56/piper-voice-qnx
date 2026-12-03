#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
# Sourced by the gate. When GATE_TIMING_LOCK names a lock file, rows that produce a timing number run while
# this gate holds that lock, and only when the PC has room (GATE_TIMING_MAX_ACTIVE guests or fewer, at least
# GATE_TIMING_MIN_FREE_GB of Windows memory free). Rows without a timing result run without it.
timing_active() { tools/qvm list 2>/dev/null | grep -c ' active'; }
timing_free_gb() {
    command -v powershell.exe >/dev/null || { echo 999; return; }
    powershell.exe -NoProfile -Command '[int]((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory/1MB)' 2>/dev/null | tr -dc 0-9
}
timing_room() {
    (( $(timing_active) <= ${GATE_TIMING_MAX_ACTIVE:-8} )) && (( $(timing_free_gb) >= ${GATE_TIMING_MIN_FREE_GB:-16} ))
}
timing_lock() {
    [[ -n ${GATE_TIMING_LOCK:-} ]] || return 0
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

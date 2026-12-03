#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
# Checks scripts/timing-lock.sh: no room when the guest list fails, is empty or is slow; one timed run per hold.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
source scripts/timing-lock.sh
# A gate may export the shared lock; this test must never touch it.
unset GATE_TIMING_LOCK
work=$(mktemp -d)
names=(memory nomemory failing empty slow busy quiet lock)
cleanup() {
    local name
    for name in "${names[@]}"; do rm -f -- "$work/$name"; done
    rmdir -- "$work"
}
trap cleanup EXIT
fake() { printf '#!/usr/bin/env bash\n%s\n' "$2" >"$work/$1"; chmod +x "$work/$1"; }
fake memory 'echo 40'
export TIMING_POWERSHELL=$work/memory TIMING_READ_TIMEOUT=1
expect_no_room() { if TIMING_QVM=$work/$1 timing_room; then echo "FAIL $2 counted as room"; exit 1; fi; }
fake failing 'exit 1'
expect_no_room failing 'a failed guest list'
fake empty 'exit 0'
expect_no_room empty 'an empty guest list'
fake slow 'sleep 5; echo "x inactive"'
expect_no_room slow 'a guest list slower than the limit'
fake busy 'for i in 1 2 3 4 5 6 7 8 9; do echo "g$i active"; done'
expect_no_room busy 'nine active guests'
fake quiet 'echo "g1 active"; echo "g2 inactive"'
TIMING_QVM=$work/quiet timing_room || { echo 'FAIL one active guest was not room'; exit 1; }
fake nomemory 'exit 0'
if TIMING_QVM=$work/quiet TIMING_POWERSHELL=$work/nomemory timing_room; then
    echo 'FAIL unknown free memory counted as room'
    exit 1
fi

export TIMING_QVM=$work/quiet
timing_lock
timing_unlock
lock=$work/lock
GATE_TIMING_LOCK=$lock timing_lock >/dev/null
if flock -n "$lock" true; then echo 'FAIL lock was free while a timed row held it'; exit 1; fi
# A second take releases the first hold; it must not wait on its own lock.
GATE_TIMING_LOCK=$lock timing_lock >/dev/null
if flock -n "$lock" true; then echo 'FAIL lock was free after the second take'; exit 1; fi
timing_unlock >/dev/null
flock -n "$lock" true || { echo 'FAIL lock still held after timing_unlock'; exit 1; }
echo 'PASS no room on a failed, empty or slow guest list; one timed run per hold'

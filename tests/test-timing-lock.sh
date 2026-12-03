#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
# The timing lock helper holds the shared lock between timing_lock and timing_unlock, and is a no-op without it.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
source scripts/timing-lock.sh
lock=$(mktemp)
trap 'rm -f -- "$lock"' EXIT
timing_room() { true; }
timing_lock
timing_unlock
GATE_TIMING_LOCK=$lock timing_lock >/dev/null
if flock -n "$lock" true; then echo 'FAIL lock was free while a timed row held it'; exit 1; fi
timing_unlock >/dev/null
flock -n "$lock" true || { echo 'FAIL lock still held after timing_unlock'; exit 1; }
echo 'PASS timing lock is held only between timing_lock and timing_unlock'

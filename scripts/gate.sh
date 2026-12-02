#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
cd "$(dirname "$0")/.." || exit 1
source scripts/lib/gate-lib.sh
gate_begin "Piper voice"
gate_case T0 "Write hello to the speech device" tests/target/t0-skeleton.sh "${1:-helper-lane2-2}"
gate_todo T1 "Build unchanged Piper and record the first error"
gate_todo T2 "Native and cross builds speak Hello to a file"
gate_todo T3 "Run upstream tests on the guest"
gate_todo T4 "Test queue, lanes, cache and fade on the host"
gate_todo T5 "Read back a file made by the speech service"
gate_todo T6 "Read back 50 sentences from sound capture"
gate_todo T7 "Interrupt 1000 times and play cached alerts with engine down"
gate_todo T8 "Run 10000 requests under load and faults"
gate_todo T9 "Check voice setup and alert permission"

# Report outcomes only. The shared formatter also measures the machine run.
set -o pipefail
{
    echo '# Piper voice checks'
    echo
    echo '| Test | Check | Result | Last line |'
    echo '| --- | --- | --- | --- |'
    printf '%s\n' "${GATE_ROWS[@]}" | cut -d '|' -f 1-5 | sed 's/$/|/'
    echo
    echo "Red: $GATE_RED of ${#GATE_ROWS[@]}."
} | tee "evidence/gate-$(date +%Y%m%d-%H%M%S).md" || exit 2
(( GATE_RED == 0 ))

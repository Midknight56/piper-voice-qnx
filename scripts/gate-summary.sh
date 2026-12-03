#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
# Check that every gate row that ran left exactly one result line in the summary.
# Usage: gate-summary.sh SUMMARY REQUESTED_ROW_OR_EMPTY ID...
set -u
report=$1 requested=$2
shift 2
status=0
for id in "$@"; do
    if [[ $id == T6 ]]; then rows=(T6a T6b); else rows=("$id"); fi
    for row in "${rows[@]}"; do
        [[ -z $requested || $requested == "$row" || ($id == T6 && $requested == T6) ]] || continue
        count=$(grep -Ec "^$row (PASS|FAIL)\. " "$report")
        if ((count != 1)); then
            printf 'FAIL %s has %s result lines in %s\n' "$row" "$count" "$report"
            status=1
        fi
    done
done
((status)) || echo 'PASS every row has one result line'
exit "$status"

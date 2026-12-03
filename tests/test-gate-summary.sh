#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
# The summary check must reject a record that lacks a row and accept a full one.
set -u
cd "$(dirname "$0")/.."
ids=(T0 T1 T2 T3 T4 T5 T6 T7 T8 T9)
full=evidence/gate-20261203/summary.txt
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
grep -v '^T9 ' "$full" >"$work/no-t9.txt"
cat "$full" <(grep '^T7 ' "$full") >"$work/two-t7.txt"
fail=0
bash scripts/gate-summary.sh "$full" '' "${ids[@]}" >/dev/null || { echo 'FAIL full record rejected'; fail=1; }
if bash scripts/gate-summary.sh "$work/no-t9.txt" '' "${ids[@]}" >/dev/null; then echo 'FAIL missing T9 accepted'; fail=1; fi
if bash scripts/gate-summary.sh "$work/two-t7.txt" '' "${ids[@]}" >/dev/null; then echo 'FAIL repeated T7 accepted'; fail=1; fi
grep -v '^T6b ' "$full" >"$work/t6a-only.txt"
bash scripts/gate-summary.sh "$work/t6a-only.txt" T6a "${ids[@]}" >/dev/null || { echo 'FAIL single row run rejected'; fail=1; }
((fail)) || echo 'PASS gate summary check rejects a missing or repeated row'
exit "$fail"

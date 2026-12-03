#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
cd "$(dirname "$0")/../../../.."
build=$(mktemp -d)
# Keep the test's own exit status after the cleanup.
trap 'status=$?; rm -f "$build/pcm-recovery"; rmdir "$build"; exit $status' EXIT
tests=src/service/qnx/tests
source_file=${QV_TEST_OUTPUT_SOURCE:-src/service/qnx/output.c}
"${CC:-cc}" -std=c11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -Werror \
    -I"$tests/fake" -Iinclude -Isrc/ipc -Isrc/service/core -Isrc/service/qnx \
    "$tests/pcm_recovery.c" "$source_file" src/service/core/fade.c -o "$build/pcm-recovery"
"$build/pcm-recovery"
python3 -B "$tests/pcm_recovery_trace.py"

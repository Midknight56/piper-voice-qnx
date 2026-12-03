#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

usage() {
    echo 'Usage: bash scripts/demo.sh [--help]'
}
if [[ $# == 1 && $1 == --help ]]; then
    usage
    exit 0
fi
if (( $# )); then
    usage >&2
    exit 2
fi

vm=piper-voice-qnx-g51
qvm=${QVM_TOOL:-$PWD/tools/qvm}
service=${QV_TEST_SERVICE:-build/qnx-x86_64/qvoice}
piper=${QV_TEST_PIPER:-build/engine-test/piper}
voice=en_US-joe-medium
engine=("$piper/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz})
model=("$piper/$voice.onnx" "$piper/$voice.onnx.json")
for input in "$service" "${engine[@]}" "${model[@]}"; do
    if [[ ! -s $input ]]; then
        printf 'Missing demo input: %s. See the demo setup in BUILD.md.\n' "$input" >&2
        exit 2
    fi
done

exec 8>"${TMPDIR:-/tmp}/qvoice-file-$vm.lock"
if ! flock -n 8; then
    echo 'The speech demo is already running.' >&2
    exit 2
fi
active() {
    "$qvm" list | awk -v name="$vm" '$1 == name && $2 == "active" { found = 1 }
                                      END { exit !found }'
}
if active; then
    echo 'The demo guest is already running.' >&2
    exit 2
fi

mkdir -p build/demo
output=$(mktemp -d "$PWD/build/demo/run.XXXXXXXX")
remote=/tmp/piper-demo
starting=1
cleanup() {
    local status=$?
    if ((starting)); then
        "$qvm" down "$vm" >"$output/down.log" 2>&1 || status=1
        if active; then
            echo 'The demo guest is still running. See down.log.' >&2
            status=1
        fi
    fi
    if ((status)); then printf 'Demo logs: %s\n' "$output" >&2; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Keep the existing lower cap when one was set for this host.
limit=${QVM_MAX:-11}
if ((limit > 11)); then limit=11; fi
QVM_MAX=$limit "$qvm" up "$vm" >"$output/boot.log" 2>&1 || {
    status=$?
    if grep -Fq 'is already up' "$output/boot.log" || ! active; then starting=0; fi
    echo 'The demo could not start its guest. See boot.log.' >&2
    exit "$status"
}

"$qvm" ssh "$vm" "mkdir -p $remote/models"
"$qvm" put "$vm" "$service" "$remote/qvoice"
"$qvm" put "$vm" "${engine[@]}" film/guest.py src/service/qnx/tests/devices.py "$remote/"
"$qvm" put "$vm" "${model[@]}" "$remote/models/"
"$qvm" sudo "$vm" 'apk add onnxruntime=1.24.4-r0' >"$output/runtime.log" 2>&1
"$qvm" ssh "$vm" "cd $remote && chmod 755 qvoice qvoice-engine && tar xzf espeak-ng-data.tgz"
if ! "$qvm" sudo "$vm" "cd $remote && python3 guest.py demo"; then
    for log in service.log engine.log; do
        "$qvm" get "$vm" "$remote/$log" "$output/" || :
    done
    exit 1
fi
"$qvm" get "$vm" "$remote/speech.wav" "$output/"
printf 'WAV: %s/speech.wav\n' "$output"

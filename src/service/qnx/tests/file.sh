#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
qvm_tool=${QVM_TOOL:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/tools/qvm}
cd "$(dirname "$0")/../../../.."
vm=${1:?Usage: file.sh MACHINE}
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || exit 2
tests=src/service/qnx/tests
piper=${QV_TEST_PIPER:-build/engine-test/piper}
service=${QV_TEST_SERVICE:-build/qnx-x86_64/qvoice}
output=build/qvoice-file-test/$vm
voice=en_US-joe-medium
sentence='The quick brown fox jumps over the lazy dog.'
mkdir -p "$output"
for file in "$service" "$piper/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz} \
    "$piper/$voice.onnx" "$piper/$voice.onnx.json"; do
    [[ -s $file ]] || { echo "Missing test input: $file" >&2; exit 2; }
done
exec 8>"${TMPDIR:-/tmp}/qvoice-file-$vm.lock"
flock -n 8
if systemctl is-active --quiet "qvm-$vm"; then
    echo "$vm is already in use" >&2
    exit 2
fi
while ! error=$("$qvm_tool" up "$vm" 2>&1 >/dev/null); do
    case "$error" in
    *"limit reached:"*) sleep 60;;
    *"did not answer ssh"*) "$qvm_tool" down "$vm" >/dev/null; exit 1;;
    *) printf '%s\n' "$error" >&2; exit 1;;
    esac
done
cleanup() {
    "$qvm_tool" down "$vm" >/dev/null
    if [[ -n ${service_job:-} ]]; then wait "$service_job" 2>/dev/null || :; fi
    if [[ -n ${engine_job:-} ]]; then wait "$engine_job" 2>/dev/null || :; fi
}
trap cleanup EXIT
remote=$("$qvm_tool" ssh "$vm" 'mktemp -d "$HOME/qvoice-file.XXXXXXXX"')
[[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]]
"$qvm_tool" ssh "$vm" "mkdir '$remote/models'"
"$qvm_tool" put "$vm" "$service" "$piper/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz} \
    "$tests/"{devices.py,responsive.py} "$remote/"
"$qvm_tool" put "$vm" "$piper/$voice.onnx" "$piper/$voice.onnx.json" "$remote/models/"
"$qvm_tool" sudo "$vm" 'apk add onnxruntime=1.24.4-r0' >"$output/runtime.log" 2>&1
"$qvm_tool" ssh "$vm" "cd '$remote' && chmod 755 ./qvoice ./qvoice-engine && tar xzf espeak-ng-data.tgz"
"$qvm_tool" sudo "$vm" "cd '$remote' && exec ./qvoice --wav '$remote/speech.wav' </dev/null >service.log 2>&1" \
    >"$output/service-ssh.log" 2>&1 &
service_job=$!
"$qvm_tool" sudo "$vm" "cd '$remote' && echo \$\$ >engine.pid && export LD_LIBRARY_PATH='$remote' && \
    exec nice -n 5 ./qvoice-engine '$voice' '$remote/models' '$remote/espeak-ng-data' 22050 \
    </dev/null >engine.log 2>&1" >"$output/engine-ssh.log" 2>&1 &
engine_job=$!
if ! timeout 40s "$qvm_tool" ssh "$vm" "cd '$remote' && python3 devices.py '$sentence'"; then
    "$qvm_tool" get "$vm" "$remote/service.log" "$output/" || :
    "$qvm_tool" get "$vm" "$remote/engine.log" "$output/" || :
    exit 1
fi
"$qvm_tool" get "$vm" "$remote/speech.wav" "$output/"
bash tests/target/listen.sh "$output/speech.wav" "$sentence"
timeout 40s "$qvm_tool" sudo "$vm" "cd '$remote' && python3 responsive.py engine.pid"
echo 'PASS T5 speech file through say, control and events'

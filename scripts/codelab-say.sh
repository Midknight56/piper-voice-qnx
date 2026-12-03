#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# != 2 || ! $1 =~ ^[a-z0-9][a-z0-9-]{0,30}$ || -z $2 ]]; then
    echo 'Usage: codelab-say.sh MACHINE "SENTENCE"' >&2
    exit 2
fi

qvm_tool=${QVM_TOOL:-$PWD/tools/qvm}
vm=$1
sentence=$2
remote_sentence="'${sentence//\'/\'\\\'\'}'"
piper=build/engine-test/piper
voice=en_US-joe-medium
output="build/qvoice-file-test/$vm"
mkdir -p "$output"

while ! error=$("$qvm_tool" up "$vm" 2>&1 >/dev/null); do
    case "$error" in
        *"limit reached:"*) sleep 60 ;;
        *"did not answer ssh"*)
            "$qvm_tool" down "$vm" >/dev/null
            echo "Could not open a remote shell on $vm." >&2
            exit 1 ;;
        *) printf '%s\n' "$error" >&2; exit 1 ;;
    esac
done
trap '"$qvm_tool" down "$vm" >/dev/null' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

remote=$("$qvm_tool" ssh "$vm" 'mktemp -d "$HOME/qvoice-file.XXXXXXXX"')
[[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]]
"$qvm_tool" ssh "$vm" "mkdir '$remote/models'"
"$qvm_tool" put "$vm" build/qnx-x86_64/{qvoice,speechctl} \
    "$piper/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz} \
    src/service/qnx/tests/devices.py "$remote/"
"$qvm_tool" put "$vm" "$piper/$voice.onnx" "$piper/$voice.onnx.json" "$remote/models/"
"$qvm_tool" sudo "$vm" 'apk add onnxruntime=1.24.4-r0' >"$output/runtime.log" 2>&1
"$qvm_tool" ssh "$vm" "cd '$remote' && chmod 755 ./qvoice ./qvoice-engine ./speechctl && tar xzf espeak-ng-data.tgz"
"$qvm_tool" sudo "$vm" "cd '$remote' && exec ./qvoice --wav '$remote/speech.wav' </dev/null >service.log 2>&1" \
    >"$output/service-ssh.log" 2>&1 &
"$qvm_tool" ssh "$vm" "waitfor /dev/speech/say 10 && \
    waitfor /dev/speech/ctl 10 && waitfor /dev/speech/events 10"
"$qvm_tool" sudo "$vm" "cd '$remote' && export LD_LIBRARY_PATH='$remote' && \
    exec nice -n 5 ./qvoice-engine '$voice' '$remote/models' '$remote/espeak-ng-data' 22050 \
    </dev/null >engine.log 2>&1" >"$output/engine-ssh.log" 2>&1 &
"$qvm_tool" ssh "$vm" "cd '$remote' && python3 -c 'import devices; devices.wait_state(idle=1, engine=1)'"
"$qvm_tool" ssh "$vm" "cd '$remote' && ./speechctl say $remote_sentence && ./speechctl wait 5000"
"$qvm_tool" get "$vm" "$remote/speech.wav" "$output/"
bash tests/target/listen.sh "$output/speech.wav" "$sentence"

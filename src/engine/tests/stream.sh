#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eo pipefail
qvm_tool=${QVM_TOOL:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)/tools/qvm}
cd "$(dirname "$0")/../../.."
vm=${1:?usage: stream.sh MACHINE [--native]}
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || exit 2
mode=${2:-fixture}
[[ $mode == fixture || $mode == --native ]] || exit 2
exec 8>"${TMPDIR:-/tmp}/qvoice-stream-$vm.lock"
flock -n 8 || { echo "Another stream test is using $vm" >&2; exit 1; }
if systemctl is-active --quiet "qvm-$vm"; then
    echo "$vm is already in use" >&2
    exit 1
fi

source ~/qnx800/qnxsdp-env.sh >/dev/null
output=build/engine-test
mkdir -p "$output"
qcc -Vgcc_ntox86_64 -D_QNX_SOURCE -std=c11 -Wall -Wextra -Werror \
    -Iinclude -Isrc/ipc src/engine/tests/fake_service.c -o "$output/fake_service"
bash src/engine/build.sh --fixture "$output/qvoice-engine"

while ! error=$("$qvm_tool" up "$vm" 2>&1 >/dev/null); do
    case "$error" in
    *"limit reached:"*) sleep 60;;
    *"did not answer ssh"*) "$qvm_tool" down "$vm" >/dev/null; exit 1;;
    *) printf '%s\n' "$error" >&2; exit 1;;
    esac
done
trap '"$qvm_tool" down "$vm" >/dev/null' EXIT
remote=$("$qvm_tool" ssh "$vm" 'mktemp -d "$HOME/qvoice-stream.XXXXXXXX"')
[[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]] || exit 1
"$qvm_tool" put "$vm" "$output/fake_service" "$output/qvoice-engine" "$remote/"
"$qvm_tool" ssh "$vm" "cd '$remote' && chmod 755 ./fake_service ./qvoice-engine && \
    ./fake_service fixture ./qvoice-engine fixture . . 22050"
if [[ $mode == --native ]]; then
    piper="$output/piper"
    mkdir -p "$piper"
    if [[ ! -s $piper/libpiper.so || ! -s $piper/espeak-ng-data.tgz ]]; then
        echo 'Building the pinned Piper library for the speech test'
        if ! PIPER_NATIVE_LOG="$piper/native.log" \
            bash scripts/build-native.sh "$vm" >"$piper/native-build.txt"; then
            cat "$piper/native-build.txt" >&2
            echo "See $piper/native.log" >&2
            exit 1
        fi
        native=$(sed -n 's/^Guest work directory: //p' "$piper/native-build.txt")
        [[ $native =~ ^/[a-zA-Z0-9_./-]+$ ]] || exit 1
        "$qvm_tool" get "$vm" "$native/build/libpiper.so" "$piper/"
        cp "build/native/$vm/espeak-ng-data.tgz" "$piper/"
    fi
    tar cf "$piper/engine-source.tar" src/engine/engine.c src/engine/piper_voice.{h,cpp} \
        include/qspeech.h src/ipc/qvoice_msgs.h upstream/piper1-gpl/libpiper/include/piper.h
    voice=en_US-joe-medium
    voice_url=https://huggingface.co/rhasspy/piper-voices/resolve/670c4b326e8dfbdbbe6c14a9c5f56d4bb93dcd05/en/en_US/joe/medium
    for ext in onnx onnx.json; do
        if [[ ! -s $piper/$voice.$ext ]]; then
            curl -fsSL --retry 2 -o "$piper/$voice.$ext.download" "$voice_url/$voice.$ext"
            mv "$piper/$voice.$ext.download" "$piper/$voice.$ext"
        fi
    done
    printf '%s  %s\n' \
        abf4b998e34045cbd00eaf050de2de620f81ded6eb8b85a24b022a1c2b3f08d2 "$piper/$voice.onnx" \
        9b91a652090ffa8a49e36569afa9acc8ead2b3a22a950e8e6ca11914f3e85d56 "$piper/$voice.onnx.json" \
        | sha256sum --check --status
    if ! "$qvm_tool" sudo "$vm" 'apk add onnxruntime=1.24.4-r0' >"$piper/runtime.txt" 2>&1; then
        echo "Could not install the pinned speech runtime. See $piper/runtime.txt" >&2
        exit 1
    fi
    "$qvm_tool" ssh "$vm" "mkdir -p '$remote/piper/models'"
    "$qvm_tool" put "$vm" "$piper/"{libpiper.so,engine-source.tar,espeak-ng-data.tgz} "$remote/piper/"
    "$qvm_tool" put "$vm" "$piper/$voice.onnx" "$piper/$voice.onnx.json" "$remote/piper/models/"
    if ! "$qvm_tool" ssh "$vm" "cd '$remote/piper' && export LD_LIBRARY_PATH='$remote/piper' && \
        tar xf engine-source.tar && tar xzf espeak-ng-data.tgz && \
        cc -D_QNX_SOURCE -std=c11 -Wall -Wextra -Werror -O2 -Iinclude -Isrc/ipc \
        -c src/engine/engine.c -o engine.o && \
        c++ -D_QNX_SOURCE -std=c++17 -Wall -Wextra -Werror -O2 \
        -Iupstream/piper1-gpl/libpiper/include -c src/engine/piper_voice.cpp -o voice.o && \
        c++ engine.o voice.o -L. -lpiper -o qvoice-engine && \
        '$remote/fake_service' piper /system/bin/nice -n 5 ./qvoice-engine \
        '$voice' '$remote/piper/models' '$remote/piper/espeak-ng-data' 22050" \
        2>"$piper/guest.log"; then
        echo "Native speech check stopped. See $piper/guest.log" >&2
        exit 1
    fi
    "$qvm_tool" get "$vm" "$remote/piper/qvoice-engine" "$piper/"
    "$qvm_tool" get "$vm" "$remote/piper/hello.pcm" "$piper/"
    python3 - "$piper" <<'PY'
import sys
import wave
from pathlib import Path

folder = Path(sys.argv[1])
samples = (folder / "hello.pcm").read_bytes()
with wave.open(str(folder / "hello.wav"), "wb") as output:
    output.setparams((1, 2, 22050, 0, "NONE", "not compressed"))
    output.writeframes(samples)
print(f"PASS saved Hello to a mono WAV file with {len(samples) // 2} frames")
PY
fi

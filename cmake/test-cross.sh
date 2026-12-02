#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
qvm_tool=${QVM_TOOL:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tools/qvm}
cd "$(dirname "$0")/.."

status=0
./scripts/build-cross.sh || status=$?
for target in x86_64 aarch64; do
    library=build/cross/$target/lib/libpiper.so
    case "$target" in
        x86_64) machine='Advanced Micro Devices X86-64' ;;
        aarch64) machine='AArch64' ;;
    esac
    if [[ ! -s $library ]]; then
        echo "Missing $library" >&2
        status=1
    elif readelf -hW "$library" | awk -v machine="$machine" '
        /Class:/ && $2 == "ELF64" { width = 1 }
        /Type:/ && $2 == "DYN" { shared = 1 }
        /Machine:/ { sub(/^[[:space:]]*Machine:[[:space:]]*/, ""); target = ($0 == machine) }
        END { exit !(width && shared && target) }
    ' && ! readelf -dW "$library" | grep -F ' [libonnxruntime.so.1]' >/dev/null; then
        echo "$target PASS: 64 bit shared libpiper with runtime loaded separately"
    else
        echo "Wrong file type, machine or runtime dependency for $library" >&2
        status=1
    fi
done
(( status == 0 )) || exit "$status"
[[ ${1:-} != --build-only ]] || exit 0

vm=${1:?usage: test-cross.sh MACHINE JOE_MODEL NATIVE_FIXTURE_DIR}
model=$(realpath -e -- "${2:?Joe model required}")
fixture=$(realpath -e -- "${3:?native fixture directory required}")
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ && ${model##*/} =~ ^[a-zA-Z0-9_.-]+$ ]]
test -s "$fixture/espeak-ng-data.tgz"
test -s "$fixture/hello.wav"
printf '%s  %s\n' \
    abf4b998e34045cbd00eaf050de2de620f81ded6eb8b85a24b022a1c2b3f08d2 "$model" \
    9b91a652090ffa8a49e36569afa9acc8ead2b3a22a950e8e6ca11914f3e85d56 "$model.json" \
    | sha256sum --check --status
echo 'Joe model and settings checksums matched'

up_log=build/cross/qvm-up-$vm.log
while ! "$qvm_tool" up "$vm" >/dev/null 2>"$up_log"; do
    if grep -Fq 'limit reached:' "$up_log"; then
        echo 'Guest pool is full. Retrying in 60 seconds.'
        sleep 60
        continue
    fi
    if ! grep -Fq 'is already up' "$up_log"; then
        "$qvm_tool" down "$vm" >/dev/null
    fi
    echo "Could not start test guest. See $up_log" >&2
    exit 1
done
trap '"$qvm_tool" down "$vm" >/dev/null' EXIT
"$qvm_tool" sudo "$vm" apk add onnxruntime=1.24.4-r0 >/dev/null
"$qvm_tool" ssh "$vm" 'apk info -v | grep -Fx onnxruntime-1.24.4-r0'
guest=$("$qvm_tool" ssh "$vm" 'mktemp -d "$HOME/piper-cross.XXXXXXXX"')
[[ $guest =~ ^/[a-zA-Z0-9_./-]+$ ]]
cli=build/cross/x86_64/bin/piper_exe
if [[ ! -s $cli ]]; then
    echo "Missing $cli" >&2
    exit 1
fi
"$qvm_tool" put "$vm" "$cli" build/cross/x86_64/lib/libpiper.so \
    "$model" "$model.json" "$fixture/espeak-ng-data.tgz" "$guest/"
"$qvm_tool" ssh "$vm" "cd '$guest' && tar xzf espeak-ng-data.tgz && chmod +x piper_exe && \
    printf 'Hello\n' | env LD_LIBRARY_PATH='$guest' ./piper_exe \
    --model '${model##*/}' --espeak_data '$guest/espeak-ng-data' \
    --speaker 0 --length_scale 1 --noise_scale 0 --noise_w 0 --output_file hello.wav"
"$qvm_tool" get "$vm" "$guest/hello.wav" build/cross/x86_64/hello.wav

python3 - "$fixture/hello.wav" build/cross/x86_64/hello.wav <<'PY'
import math
import struct
import sys
from pathlib import Path


def decode(filename):
    raw = Path(filename).read_bytes()
    if raw[:4] != b"RIFF" or raw[8:12] != b"WAVE" or len(raw) < 44:
        raise SystemExit(f"Invalid WAV header: {filename}")
    if struct.unpack_from("<I", raw, 4)[0] != len(raw) - 8:
        raise SystemExit(f"Invalid WAV file length: {filename}")

    chunks = {}
    offset = 12
    while offset + 8 <= len(raw):
        name, size = struct.unpack_from("<4sI", raw, offset)
        offset += 8
        if offset + size > len(raw):
            raise SystemExit(f"Truncated WAV chunk: {filename}")
        chunks[name] = raw[offset:offset + size]
        offset += size + (size % 2)

    fmt = chunks.get(b"fmt ", b"")
    audio = chunks.get(b"data", b"")
    if offset != len(raw) or len(fmt) < 16 or not audio or len(audio) % 4:
        raise SystemExit(f"Invalid WAV chunks: {filename}")
    if struct.unpack_from("<HHIIHH", fmt) != (3, 1, 22050, 88200, 4, 32):
        raise SystemExit(f"Expected mono float32 at 22050 Hz: {filename}")

    samples = [value for (value,) in struct.iter_unpack("<f", audio)]
    if not all(map(math.isfinite, samples)) or not any(samples):
        raise SystemExit(f"Invalid or silent WAV samples: {filename}")
    return samples


expected, actual = map(decode, sys.argv[1:])
if len(expected) != len(actual):
    raise SystemExit(f"WAV frame count differs: {len(expected)} vs {len(actual)}")
error = max(abs(a - b) for a, b in zip(expected, actual))
if error > 1e-5:
    raise SystemExit(f"Decoded samples differ from the Hello fixture: max error {error:g}")
print(f"Hello PASS: mono float32, 22050 Hz, {len(actual)} frames, max sample error {error:g}")
PY

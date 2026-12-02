#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
qvm_tool=${QVM_TOOL:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/tools/qvm}

vm=${1:?usage: t2-smoke.sh MACHINE GUEST_BUILD_DIR JOE_MODEL OUTPUT_DIR}
remote=${2:?guest build directory required}
model=${3:?Joe model path required}
output=${4:?local output directory required}
[[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]] || { echo 'Invalid guest build directory' >&2; exit 2; }
model=$(realpath -e -- "$model")
model_name=${model##*/}
[[ $model_name =~ ^[a-zA-Z0-9_.-]+$ ]] || { echo 'Invalid model file name' >&2; exit 2; }

printf '%s  %s\n' \
    abf4b998e34045cbd00eaf050de2de620f81ded6eb8b85a24b022a1c2b3f08d2 "$model" \
    9b91a652090ffa8a49e36569afa9acc8ead2b3a22a950e8e6ca11914f3e85d56 "$model.json" \
    | sha256sum --check --status || { echo 'Joe model or settings checksum did not match' >&2; exit 1; }
echo 'Joe model and settings checksums matched'
guest_test=$("$qvm_tool" ssh "$vm" "mktemp -d '$remote/t2.XXXXXXXX'")
[[ $guest_test =~ ^/[a-zA-Z0-9_./-]+$ ]] || exit 1
"$qvm_tool" put "$vm" "$model" "$model.json" "$guest_test/"

echo 'Piper input: Hello'
"$qvm_tool" ssh "$vm" "cd '$guest_test' && printf 'Hello\n' | '$remote/build/src/main/piper_exe' \
    --model '$model_name' --espeak_data '$remote/build/espeak_ng-install/share/espeak-ng-data' \
    --speaker 0 --length_scale 1 --noise_scale 0 --noise_w 0 --output_file hello.wav"
mkdir -p "$output"
"$qvm_tool" get "$vm" "$guest_test/hello.wav" "$output/hello.wav"

python3 - "$output/hello.wav" <<'PY'
import math
import struct
import sys
from pathlib import Path

data = Path(sys.argv[1]).read_bytes()
if len(data) < 44 or data[:4] != b"RIFF" or data[8:12] != b"WAVE":
    raise SystemExit("Missing RIFF/WAVE header")
riff_size, = struct.unpack_from("<I", data, 4)
if riff_size != len(data) - 8:
    raise SystemExit(f"RIFF size {riff_size} does not match file size {len(data) - 8}")

chunks = {}
offset = 12
while offset + 8 <= len(data):
    name, size = struct.unpack_from("<4sI", data, offset)
    start = offset + 8
    end = start + size
    if end > len(data):
        raise SystemExit(f"Truncated WAV chunk: {name!r}")
    chunks[name] = data[start:end]
    offset = end + (size % 2)

fmt = chunks.get(b"fmt ", b"")
audio = chunks.get(b"data", b"")
if len(fmt) < 16 or not audio or offset != len(data):
    raise SystemExit("WAV has missing format or audio data")
encoding, channels, rate, byte_rate, align, bits = struct.unpack_from("<HHIIHH", fmt)
sample_type = {(1, 16): "<h", (3, 32): "<f"}.get((encoding, bits))
if (channels, rate) != (1, 22050) or sample_type is None:
    raise SystemExit(f"Unexpected WAV format: {encoding=}, {channels=}, {rate=}, {bits=}")
if align != bits // 8 or byte_rate != rate * align or len(audio) % align:
    raise SystemExit("WAV sample sizes do not match its header")
peak = 0
for (sample,) in struct.iter_unpack(sample_type, audio):
    if not math.isfinite(sample):
        raise SystemExit("WAV contains a nonfinite sample")
    peak = max(peak, abs(sample))
if not peak:
    raise SystemExit("WAV contains only silence")
print(f"T2 PASS: mono {bits}-bit WAV, {rate} Hz, {len(audio) // align} frames, peak {peak:.6g}")
PY

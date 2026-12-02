#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu
fixtures=$(realpath "${1:?usage: listen-test.sh FIXTURE_DIRECTORY}")
cd "$(dirname "$0")"
silence="$fixtures/silence.wav"
python3 - "$silence" <<'PY'
import sys
import wave

with wave.open(sys.argv[1], "wb") as wav:
    wav.setparams((1, 2, 22050, 0, "NONE", "not compressed"))
    wav.writeframes(bytes(22050 * 2))
PY

reject() {
    local file=$1 status=0
    ./listen.sh "$file" Hello || status=$?
    if [[ $status != 1 ]]; then
        printf 'FAIL %s returned %s, expected speech rejection (1)\n' \
            "${file##*/}" "$status" >&2
        exit 1
    fi
    printf 'PASS rejected %s\n' "${file##*/}"
}

reject "$silence"
./listen.sh "$fixtures/hello.wav" Hello
printf 'PASS accepted hello.wav\n'
reject "$fixtures/unrelated.wav"
./listen.sh "$fixtures/unrelated.wav" 'The weather is sunny today'
printf 'PASS accepted unrelated.wav with its own text\n'

status=0
WHISPER_CLI="$fixtures/missing-whisper-cli" ./listen.sh "$fixtures/hello.wav" Hello || status=$?
if [[ $status != 2 ]]; then
    printf 'FAIL missing recognizer returned %s, expected setup error (2)\n' "$status" >&2
    exit 1
fi
printf 'PASS reported missing recognizer as a setup error\n'

#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
# Usage: SOUND_DRIVER_REPO=<clone or URL> bash tests/host/test-fetch-sound-driver.sh
# Needs the QNX kit (qcc). Checks the pinned build passes and an older driver commit is refused.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."

mkdir -p build
out=$(mktemp -d "$PWD/build/fetch-test.XXXXXXXX")
trap 'rm -rf -- "$out"' EXIT

bash scripts/fetch-sound-driver.sh "$out/pinned" >"$out/pinned.log" 2>&1 || { cat "$out/pinned.log"; echo 'FAIL pinned driver was refused'; exit 1; }
grep -q '^PASS sound driver 71e1f8b5d81c4798ebef5176dd166fb6fe9b2a12' "$out/pinned.log"
test -s "$out/pinned/x86_64/sndrv-ctrl-virtio_snd.so"
test -s "$out/pinned/io_snd_virtio.conf"

if SOUND_DRIVER_COMMIT=a42d7f78a230a43fbe0ce6e9efcf587e7c9cf096 bash scripts/fetch-sound-driver.sh "$out/older" >"$out/older.log" 2>&1; then
    echo 'FAIL an older driver commit was accepted'
    exit 1
fi
grep -q 'does not match the tested driver' "$out/older.log" || { cat "$out/older.log"; echo 'FAIL older driver refused for the wrong reason'; exit 1; }
echo 'PASS fetch-sound-driver builds the pinned driver and refuses another commit'

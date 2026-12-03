#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
# Build the pinned Virtio Sound Driver and place the files the full test needs in one folder.
# Usage: scripts/fetch-sound-driver.sh [folder]   (default: build/sound-driver)
# Then: export QV_SOUND_DIR=<folder>
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

repo=${SOUND_DRIVER_REPO:-https://github.com/Midknight56/qnx-virtio-snd.git}
commit=${SOUND_DRIVER_COMMIT:-71e1f8b5d81c4798ebef5176dd166fb6fe9b2a12}
dest=$(realpath -m -- "${1:-build/sound-driver}")

# Checksums of the files the 3 Dec 2026 release test used. A build at the pinned commit gives the same bytes.
declare -A expected=(
    [x86_64/sndrv-ctrl-virtio_snd.so]=2043a632d4a59093541cc3fa34659b9318cbb38c7d6116eb998262cb2909cbde
    [io_snd_virtio.conf]=f593ef01f47a13101f364812c62b15ab58fa4bb2c7989c5982b8abc451dad2e3
)

command -v qcc >/dev/null || { echo 'FAIL qcc not found: source qnxsdp-env.sh first' >&2; exit 1; }
mkdir -p build
work=$(mktemp -d "$PWD/build/sound-driver-src.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

git clone -q "$repo" "$work/driver"
git -C "$work/driver" checkout -q "$commit"
(cd "$work/driver" && ./scripts/build.sh) >"$work/build.log" 2>&1 || {
    tail -20 "$work/build.log" >&2
    echo 'FAIL driver build' >&2
    exit 1
}

mkdir -p "$dest/x86_64"
cp "$work/driver/build/x86_64/sndrv-ctrl-virtio_snd.so" "$dest/x86_64/"
cp "$work/driver/conf/io_snd_virtio.conf" "$dest/"
for file in "${!expected[@]}"; do
    actual=$(sha256sum "$dest/$file" | cut -d' ' -f1)
    if [[ $actual != "${expected[$file]}" ]]; then
        echo "FAIL $file checksum $actual does not match the tested driver" >&2
        exit 1
    fi
done
echo "$commit" >"$dest/SOURCE-COMMIT.txt"
echo "PASS sound driver $commit in $dest"
echo "export QV_SOUND_DIR=$dest"

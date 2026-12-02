#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu
cd "$(dirname "$0")/.."
src=upstream/piper1-gpl
url=https://github.com/OHF-Voice/piper1-gpl
tag=v1.8.0
if [[ ! -e $src ]]; then
    git clone --depth 1 --branch "$tag" -- "$url" "$src"
fi
[[ $(git -C "$src" remote get-url origin) == "$url" &&
   $(git -C "$src" rev-parse HEAD) == "$(git -C "$src" rev-parse "refs/tags/$tag^{commit}")" &&
   -z $(git -C "$src" status --porcelain) ]] || {
    echo "Expected a clean $tag checkout from $url in $src" >&2
    exit 1
}
git -C "$src" rev-parse HEAD

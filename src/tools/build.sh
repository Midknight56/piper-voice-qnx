#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -e -o pipefail
cd "$(dirname "$0")/../.."
source ~/qnx800/qnxsdp-env.sh >/dev/null
set -u
out=${1:?Usage: build.sh OUTPUT_DIR [x86_64|aarch64]}
case ${2:-x86_64} in
    x86_64) variant=gcc_ntox86_64; ar=ntox86_64-ar ;;
    aarch64) variant=gcc_ntoaarch64le; ar=ntoaarch64-ar ;;
    *) echo 'Choose x86_64 or aarch64' >&2; exit 2 ;;
esac
mkdir -p "$out"
flags=("-V$variant" -D_QNX_SOURCE -std=c11 -Wall -Wextra -Werror -Iinclude)
qcc "${flags[@]}" -c src/tools/qspeech.c -o "$out/qspeech.o"
"$QNX_HOST/usr/bin/$ar" rcs "$out/libqspeech.a" "$out/qspeech.o"
qcc "${flags[@]}" src/tools/speechctl.c "$out/libqspeech.a" -o "$out/speechctl"

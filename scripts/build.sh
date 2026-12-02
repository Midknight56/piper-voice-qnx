#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu
cd "$(dirname "$0")/.."
: "${QNX_TARGET:?source ~/qnx800/qnxsdp-env.sh first}"
make all
for arch in x86_64 aarch64; do
    for artifact in qvoice speechctl libqspeech.a; do
        test -s "build/qnx-$arch/$artifact"
    done
done

#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu
cd "$(dirname "$0")/.."
: "${QNX_TARGET:?source ~/qnx800/qnxsdp-env.sh first}"
make all

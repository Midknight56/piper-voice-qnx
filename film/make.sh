#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
case "${1:-}:$#" in
    record:2) bash film/record.sh "$2" ;;
    render:2|check:2) python3 -B film/render.py "$1" "$2" ;;
    test:1) python3 -Bu -m unittest discover -s film -v ;;
    *) echo 'Usage: bash film/make.sh {record TAKE | render TAKE | check TAKE | test}' >&2
       exit 2 ;;
esac

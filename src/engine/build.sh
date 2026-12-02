#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eo pipefail
cd "$(dirname "$0")/../.."
kind=${1:?usage: build.sh x86_64|aarch64|--fixture OUTPUT [PIPER_LIB_DIR [RUNTIME_LIB_DIR]]}
output=${2:?engine output path required}
case "$kind" in
x86_64|--fixture) variant=gcc_ntox86_64;;
aarch64) variant=gcc_ntoaarch64le;;
*) exit 2;;
esac

source ~/qnx800/qnxsdp-env.sh >/dev/null
scripts/fetch-upstream.sh >/dev/null
mkdir -p build "$(dirname "$output")"
objects=$(mktemp -d build/engine-objects.XXXXXXXX)
trap 'rm -f -- "$objects/"*.o; rmdir -- "$objects"' EXIT
includes=(-Iinclude -Isrc/ipc -Iupstream/piper1-gpl/libpiper/include)
common=(-V"$variant" -D_QNX_SOURCE -Wall -Wextra -Werror -O2 "${includes[@]}")
qcc "${common[@]}" -std=c11 -c src/engine/engine.c -o "$objects/engine.o"
q++ "${common[@]}" -std=c++17 -c src/engine/piper_voice.cpp -o "$objects/piper_voice.o"
if [[ $kind == --fixture ]]; then
    q++ "${common[@]}" -std=c++17 -c src/engine/tests/piper_fixture.cpp -o "$objects/fixture.o"
    link=("$objects/fixture.o")
else
    libs=$(realpath -e "${3:?Piper library directory required}")
    runtime=$(realpath -e "${4:-$libs}")
    test -r "$libs/libpiper.so"
    link=(-L"$libs" "-Wl,-rpath-link,$libs:$runtime" -lpiper)
fi
q++ -V"$variant" "$objects/engine.o" "$objects/piper_voice.o" "${link[@]}" -o "$output"

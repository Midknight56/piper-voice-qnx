#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
qvm_tool=${QVM_TOOL:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/tools/qvm}
cd "$(dirname "$0")/.."
vm=${1:?Usage: test-alert.sh MACHINE [--client-only]}
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || exit 2
mode=${2:-}
[[ $# -le 2 && ( -z $mode || $mode == --client-only ) ]] || exit 2
if [[ ! -f src/tools/qspeech.c || ! -f src/tools/speechctl.c ]]; then
    echo 'FAIL T9: speech client sources are missing'
    exit 1
fi
source ~/qnx800/qnxsdp-env.sh >/dev/null
out=build/t9
mkdir -p "$out"
bash src/tools/build.sh "$out"
qcc -Vgcc_ntox86_64 -D_QNX_SOURCE -std=c11 -Wall -Wextra -Werror \
    -Iinclude -Isrc/ipc policy/t9-client.c "$out/libqspeech.a" -o "$out/t9-client"
if [[ -z ${QV_TEST_SERVICE:-} ]]; then
    make build/qnx-x86_64/qvoice
fi
cp -- "${QV_TEST_SERVICE:-build/qnx-x86_64/qvoice}" "$out/qvoice"
exec 8>"${TMPDIR:-/tmp}/qvoice-t9-$vm.lock"
flock -n 8
if systemctl is-active --quiet "qvm-$vm"; then
    echo "$vm is already in use" >&2
    exit 2
fi
while ! error=$("$qvm_tool" up "$vm" 2>&1 >/dev/null); do
    case "$error" in
    *"limit reached:"*) sleep 60 ;;
    *"did not answer ssh"*) "$qvm_tool" down "$vm" >/dev/null; exit 1 ;;
    *) printf '%s\n' "$error" >&2; exit 1 ;;
    esac
done
trap '"$qvm_tool" down "$vm" >/dev/null' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
remote=$("$qvm_tool" ssh "$vm" 'mktemp -d "$HOME/qvoice-t9.XXXXXXXX"')
[[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]]
"$qvm_tool" put "$vm" "$out/"{qvoice,t9-client,speechctl} policy/t9-target.sh conf/run-qvoice.sh "$remote/"
"$qvm_tool" ssh "$vm" "cd '$remote' && chmod 755 ./t9-client ./speechctl && ./t9-client absent"
timeout 45s "$qvm_tool" sudo "$vm" "cd '$remote' && sh ./t9-target.sh $mode"

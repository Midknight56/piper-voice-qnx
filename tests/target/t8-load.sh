#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eo pipefail
qvm_tool=${QVM_TOOL:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/tools/qvm}
cd "$(dirname "$0")/../.."
vm=${1:?Usage: t8-load.sh MACHINE}
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || exit 2
source ~/qnx800/qnxsdp-env.sh >/dev/null
set -u

mkdir -p build
stage=$(mktemp -d "$PWD/build/qvoice-load.XXXXXXXX")
echo "T8 output: $stage"
exec 8>"${TMPDIR:-/tmp}/qvoice-file-$vm.lock"
flock -n 8
if systemctl is-active --quiet "qvm-$vm"; then
    echo 'FAIL T8 test machine is in use' >&2
    exit 2
fi
booted=0
cleanup() {
    if ((booted)); then "$qvm_tool" down "$vm" >/dev/null; fi
    rm -f -- "$stage/cache.raw"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
make build/qnx-x86_64/qvoice >"$stage/build.log" 2>&1
qcc -Vgcc_ntox86_64 -D_QNX_SOURCE -std=c11 -Wall -Wextra -Werror \
    -Iinclude -Isrc/ipc tests/target/t7-engine.c -o "$stage/t7-engine"
truncate -s 24M "$stage/cache.raw"
while ! "$qvm_tool" up "$vm" -- -drive "file=$stage/cache.raw,if=ide,index=1,format=raw" \
    >/dev/null 2>"$stage/boot.log"; do
    case $(cat "$stage/boot.log") in
        *"limit reached:"*) sleep 60 ;;
        *) if systemctl is-active --quiet "qvm-$vm"; then booted=1; fi
           echo "FAIL T8 setup. See $stage/boot.log" >&2; exit 1 ;;
    esac
done
booted=1
remote=$("$qvm_tool" ssh "$vm" 'mktemp -d "$HOME/qvoice-t8.XXXXXXXX"')
[[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]]
"$qvm_tool" put "$vm" build/qnx-x86_64/qvoice "$stage/t7-engine" tests/target/t8-load.py \
    "$QNX_TARGET/x86_64/sbin/mkqnx6fs" "$remote/"
if ! "$qvm_tool" sudo "$vm" "cd '$remote' && chmod 755 qvoice t7-engine mkqnx6fs && mkdir cache &&
    waitfor /dev/hd1 10 && ./mkqnx6fs -q /dev/hd1 && mount -t qnx6 /dev/hd1 cache" \
    >"$stage/cache.log" 2>&1; then
    echo "FAIL T8 disposable cache setup. See $stage/cache.log" >&2
    exit 1
fi
timeout 300s "$qvm_tool" sudo "$vm" "cd '$remote' && python3 -u t8-load.py"

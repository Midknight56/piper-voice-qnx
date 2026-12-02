#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
cd "$(dirname "$0")/../.."
vm=${1:?Usage: t7-alert.sh MACHINE}
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || exit 2
count=${QV_T7_ATTEMPTS:-1000}
[[ $count =~ ^[1-9][0-9]{0,3}$ ]] || exit 2

exec 8>"${TMPDIR:-/tmp}/qvoice-t7-$vm.lock"
flock -n 8
if systemctl is-active --quiet "qvm-$vm"; then
    echo "T7 machine already in use: $vm" >&2
    exit 2
fi

stage=$(mktemp -d "${TMPDIR:-/tmp}/qvoice-t7.XXXXXXXX")
booted=0
cleanup() {
    if ((booted)); then qvm down "$vm" >/dev/null; fi
    rm -f -- "$stage/qvoice" "$stage/t7-engine" "$stage/boot.log"
    rmdir -- "$stage"
}
trap cleanup EXIT
set +u
source ~/qnx800/qnxsdp-env.sh >/dev/null
set -u
sdk=(-Vgcc_ntox86_64 -D_QNX_SOURCE -std=c11 -Wall -Wextra -Werror)
qcc "${sdk[@]}" -Iinclude -Isrc/ipc tests/target/t7-engine.c -o "$stage/t7-engine"
if [[ -n ${QV_TEST_SERVICE:-} ]]; then
    cp -- "$QV_TEST_SERVICE" "$stage/qvoice"
else
    # The post change run takes the integrated service via QV_TEST_SERVICE.
    qcc "${sdk[@]}" -Iinclude -Isrc/ipc -Isrc/service/core \
        src/service/qnx/{qvoice,service,output}.c src/service/core/*.c \
        -lslog2 -lasound -o "$stage/qvoice"
fi
if qvm up "$vm" >"$stage/boot.log" 2>&1; then
    booted=1
else
    case $(cat "$stage/boot.log") in
        *"did not answer ssh"*) booted=1;;
    esac
    sed '/did not answer ssh/s/ after .*$//' "$stage/boot.log" >&2
    exit 1
fi
remote=$(qvm ssh "$vm" 'mktemp -d "$HOME/qvoice-t7.XXXXXXXX"')
[[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]]
qvm put "$vm" "$stage/qvoice" "$stage/t7-engine" tests/target/t7-alert.py "$remote/"
timeout 180s qvm sudo "$vm" "cd '$remote' && chmod 755 qvoice t7-engine && python3 t7-alert.py '$count'"

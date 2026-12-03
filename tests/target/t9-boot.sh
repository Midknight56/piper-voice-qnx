#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eo pipefail
cd "$(dirname "$0")/../.."

mode=${1:-after}
case "$mode" in before|after) ;; *) echo 'Use before or after' >&2; exit 2 ;; esac
source ~/qnx800/qnxsdp-env.sh >/dev/null
set -u

guest=piper-voice-qnx-g61
remote=/opt/qvoice
stage=$(mktemp -d "${TMPDIR:-/tmp}/qvoice-boot.XXXXXXXX")
guest_owned=0
cleanup() {
    local status=$?
    if ((guest_owned)); then
        bash tools/qvm down "$guest" >/dev/null
        if bash tools/qvm list | awk -v name="$guest" '$1 == name && $2 == "inactive" {found=1} END {exit !found}'; then
            echo 'PASS guest stopped'
        else
            echo 'FAIL T9 boot: guest is still active' >&2
            status=1
        fi
    fi
    rm -rf -- "$stage"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

voice=en_US-joe-medium
piper=${QV_BOOT_PIPER:-build/engine-test/piper}
for file in qvoice-engine libpiper.so espeak-ng-data.tgz "$voice.onnx" "$voice.onnx.json"; do
    if [[ ! -s $piper/$file ]]; then
        echo "Missing speech input: $piper/$file" >&2
        exit 2
    fi
done
make build/qnx-x86_64/qvoice build/qnx-x86_64/speechctl >"$stage/build.log" 2>&1
python3 tests/target/t9-boot.py "$stage"
cp conf/qvoice.conf "$stage/qvoice.conf"
printf '\nQV_ALERT_BANK=/opt/qvoice/bank.tsv\n' >>"$stage/qvoice.conf"

while :; do
    listing=$(bash tools/qvm list)
    if awk -v name="$guest" '$1 == name && $2 == "active" {found=1} END {exit !found}' <<<"$listing"; then
        echo 'FAIL T9 boot: test guest is in use' >&2
        exit 2
    fi
    active=$(awk '$2 == "active" && $1 ~ /^(stillwatch|piper-voice-qnx)-/ {++n} END {print n+0}' <<<"$listing")
    ((active <= 2)) && break
    sleep 60
done

if ! bash tools/qvm up "$guest" >"$stage/up.log" 2>&1; then
    if ! grep -q 'is already up' "$stage/up.log"; then guest_owned=1; fi
    echo 'FAIL T9 boot: could not open the setup session' >&2
    exit 1
fi
guest_owned=1
bash tools/qvm put "$guest" build/qnx-x86_64/{qvoice,speechctl} \
    "$piper/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz} "$piper/$voice.onnx" "$piper/$voice.onnx.json" \
    "$stage/"{bank.tsv,alert.wav,qvoice.conf} conf/run-qvoice.sh tests/target/t9-boot.py /tmp/
bash tools/qvm sudo "$guest" "mkdir -p '$remote/models' && cd /tmp &&
    cp qvoice speechctl qvoice-engine libpiper.so bank.tsv alert.wav qvoice.conf run-qvoice.sh t9-boot.py '$remote/' &&
    cp '$voice.onnx' '$voice.onnx.json' '$remote/models/' && cd '$remote' &&
    chmod 755 qvoice speechctl qvoice-engine && tar xzf /tmp/espeak-ng-data.tgz &&
    apk add onnxruntime=1.24.4-r0" >"$stage/install.log" 2>&1 || {
        tail -8 "$stage/install.log" >&2
        exit 1
    }
if [[ $mode == after ]]; then
    bash tools/qvm put "$guest" conf/boot-qvoice.sh /tmp/
    bash tools/qvm sudo "$guest" "sh /tmp/boot-qvoice.sh --install"
fi

console=$(bash tools/qvm info "$guest" | sed -n 's/^dir=//p')/console.log
offset=$(wc -c <"$console")
bash tools/qvm sudo "$guest" 'touch /dev/shmem/qvoice-before-reboot && shutdown -q' >/dev/null 2>&1 || :

marker='Process count:'
if [[ $mode == after ]]; then marker='Speech ready finished'; fi
for ((attempt = 0; attempt < 90; attempt++)); do
    if tail -c "+$((offset + 1))" "$console" | grep -F "$marker" >/dev/null; then break; fi
    sleep 1
done
if ((attempt == 90)); then
    echo 'FAIL T9 boot: startup marker missing from console' >&2
    exit 1
fi
if [[ $mode == after ]]; then echo 'PASS ready line finished before the first remote check'; fi
bash tools/qvm sudo "$guest" "python3 -u '$remote/t9-boot.py' 2>&1"

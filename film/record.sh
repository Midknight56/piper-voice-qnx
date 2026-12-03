#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
root=$PWD
take=$(realpath -m -- "${1:?Supply a new take folder}")
vm=piper-voice-qnx-g10
qvm=$root/tools/qvm
remote=/tmp/piper-film
assets=${QV_TEST_PIPER:-build/engine-test/piper}
service=${QV_TEST_SERVICE:-build/qnx-x86_64/qvoice}
sound=${QV_SOUND_DIR:-../_shared/sound}
if [[ -z ${QV_SOUND_DIR:-} && ! -d $sound ]]; then sound=../../_shared/sound; fi
driver=$sound/x86_64/sndrv-ctrl-virtio_snd.so
config=$sound/io_snd_virtio.conf
voice=en_US-joe-medium

for input in "$service" "$driver" "$config" \
    "$assets/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz,"$voice.onnx","$voice.onnx.json"}; do
    if [[ ! -s $input ]]; then
        printf 'Missing film input: %s\n' "$input" >&2
        exit 2
    fi
done
for program in ssh sshpass python3; do command -v "$program" >/dev/null; done
[[ $take != *,* ]] || { echo 'Use a take path without a comma.' >&2; exit 2; }
exec 8>"${TMPDIR:-/tmp}/qvoice-file-$vm.lock"
flock -n 8

active() {
    "$qvm" list | awk -v name="$vm" '$1 == name && $2 == "active" { found = 1 }
                                           END { exit !found }'
}
if active; then
    echo 'The film guest is in use.' >&2
    exit 2
fi
mkdir -- "$take"
booted=0
driver_job=
cleanup() {
    if ((booted)); then "$qvm" down "$vm" >"$take/down.log" 2>&1; fi
    if [[ -n $driver_job ]]; then wait "$driver_job" 2>/dev/null || :; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if "$qvm" up "$vm" -- -audiodev "wav,id=snd0,path=$take/device.wav,out.frequency=22050,out.format=s16,timer-period=1000" \
        -device virtio-sound-pci,audiodev=snd0 >"$take/boot.log" 2>&1; then
    booted=1
else
    if ! grep -Fq 'is already up' "$take/boot.log" && active; then booted=1; fi
    echo 'Capture setup stopped. See boot.log in the take folder.' >&2
    exit 1
fi

sed 's/^disable_sw_mixer=.*/disable_sw_mixer=1/' "$config" >"$take/io_snd_virtio.conf"
grep -Fxq 'disable_sw_mixer=1' "$take/io_snd_virtio.conf"
"$qvm" put "$vm" "$driver" "$take/io_snd_virtio.conf" /tmp/
"$qvm" sudo "$vm" 'hostname piper && apk add onnxruntime=1.24.4-r0' >"$take/setup.log" 2>&1
"$qvm" sudo "$vm" 'slay -f io-snd 2>/dev/null; cp /tmp/sndrv-ctrl-virtio_snd.so /usr/lib/ &&
    chmod 755 /usr/lib/sndrv-ctrl-virtio_snd.so &&
    exec io-snd -c /tmp/io_snd_virtio.conf </dev/null' >"$take/device.log" 2>&1 &
driver_job=$!
"$qvm" ssh "$vm" 'waitfor /dev/snd/controlC0 10'
"$qvm" ssh "$vm" "mkdir -p $remote/models"
"$qvm" put "$vm" "$service" "$remote/qvoice"
"$qvm" put "$vm" "$assets/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz} \
    film/guest.py src/service/qnx/tests/devices.py "$remote/"
"$qvm" put "$vm" "$assets/$voice.onnx" "$assets/$voice.onnx.json" "$remote/models/"
"$qvm" ssh "$vm" "cd $remote && mv guest.py show && chmod 755 qvoice qvoice-engine show &&
    tar xzf espeak-ng-data.tgz"
"$qvm" sudo "$vm" "cd $remote && ./show prepare" >"$take/prepare.log" 2>&1
port=$("$qvm" info "$vm" | sed -n 's/^ssh_port=\([0-9]*\) .*/\1/p')
[[ $port =~ ^[0-9]+$ ]]
python3 -B film/session.py "$port" "$take"
cleanup
booted=0
driver_job=
if active; then
    booted=1
    echo 'The film guest is still active. See down.log.' >&2
    exit 1
fi
python3 -B film/render.py validate "$take"
printf 'Saved terminal and device sound in %s\n' "$take"

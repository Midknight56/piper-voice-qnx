#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
qvm_tool=${QVM_TOOL:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/tools/qvm}
cd "$(dirname "$0")/../.."
vm=${1:?Usage: t7-alert.sh MACHINE}
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || exit 2
count=${QV_T7_ATTEMPTS:-1000}
[[ $count =~ ^[1-9][0-9]{0,3}$ ]] || exit 2
boot=()
mode=()
if [[ ${QV_T7_DIRECT:-0} == 1 ]]; then
    boot+=(--sound)
    mode+=(direct)
    sound=${QV_SOUND_DIR:-../_shared/sound}
    if [[ -z ${QV_SOUND_DIR:-} && ! -d $sound ]]; then sound=../../_shared/sound; fi
    driver=$sound/x86_64/sndrv-ctrl-virtio_snd.so
    config=$sound/io_snd_virtio.conf
    [[ -s $driver && -s $config ]] || { echo 'T7 sound files missing' >&2; exit 77; }
fi
measure=${QV_T7_MEASURE:-0}
if [[ $measure == 1 && ${#mode[@]} == 0 ]]; then
    echo 'T7 alert measurement needs direct output.' >&2
    exit 2
fi

exec 8>"${TMPDIR:-/tmp}/qvoice-file-$vm.lock"
flock -n 8
if systemctl is-active --quiet "qvm-$vm"; then
    echo "T7 machine already in use: $vm" >&2
    exit 2
fi

stage=$(mktemp -d "${TMPDIR:-/tmp}/qvoice-t7.XXXXXXXX")
booted=0
cleanup() {
    if ((booted)); then "$qvm_tool" down "$vm" >/dev/null; fi
    if [[ -n ${driver_job:-} ]]; then wait "$driver_job" 2>/dev/null || :; fi
    if [[ -n ${measure_job:-} ]]; then
        kill "$measure_job" 2>/dev/null || :
        wait "$measure_job" 2>/dev/null || :
    fi
    rm -f -- "$stage/qvoice" "$stage/t7-engine" "$stage/boot.log" "$stage/driver.log" \
        "$stage/measure.port" "$stage/out.wav" "$stage/t7-capture.so" "$stage/qemu" "$stage/qemu.path"
    rmdir -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
set +u
source ~/qnx800/qnxsdp-env.sh >/dev/null
set -u
sdk=(-Vgcc_ntox86_64 -D_QNX_SOURCE -std=c11 -Wall -Wextra -Werror)
qcc "${sdk[@]}" -Iinclude -Isrc/ipc tests/target/t7-engine.c -o "$stage/t7-engine"
if [[ -n ${QV_TEST_SERVICE:-} ]]; then
    cp -- "$QV_TEST_SERVICE" "$stage/qvoice"
else
    make build/qnx-x86_64/qvoice >/dev/null
    cp -- build/qnx-x86_64/qvoice "$stage/qvoice"
fi
if [[ $measure == 1 ]]; then
    capture=$stage/out.wav
    command -v "${QEMU:-qemu-system-x86_64}" >"$stage/qemu.path"
    cc -Wall -Wextra -Werror -fPIC -shared tests/target/t7-capture.c -ldl -o "$stage/t7-capture.so"
    cat >"$stage/qemu" <<'SH'
#!/usr/bin/env bash
set -eu
stage=$(dirname "$0")
export QV_T7_CAPTURE="$stage/out.wav"
export LD_PRELOAD="$stage/t7-capture.so"
exec "$(cat "$stage/qemu.path")" "$@"
SH
    chmod +x "$stage/qemu"
    boot=(--qemu "$stage/qemu" -- -audiodev "wav,id=snd0,path=$capture,out.format=s16,out.frequency=44100,out.channels=2,timer-period=1000"
        -device virtio-sound-pci,audiodev=snd0)
fi
while ! "$qvm_tool" up "$vm" "${boot[@]}" >"$stage/boot.log" 2>&1; do
    case $(cat "$stage/boot.log") in
        *"limit reached:"*) sleep 60; continue;;
        *"did not answer ssh"*) booted=1;;
    esac
    sed '/did not answer ssh/s/ after .*$//' "$stage/boot.log" >&2
    exit 1
done
booted=1
guests=$("$qvm_tool" list | awk '$2 == "active" { ++n } END { print n+0 }')
echo "T7 active guests at boot: $guests"
if ((${#mode[@]})); then
    capture=${capture:-$("$qvm_tool" info "$vm" | sed -n 's/^dir=//p')/out.wav}
    "$qvm_tool" put "$vm" "$driver" "$config" /tmp/
    "$qvm_tool" sudo "$vm" 'slay -f io-snd 2>/dev/null; cp /tmp/sndrv-ctrl-virtio_snd.so /usr/lib/ &&
        chmod 755 /usr/lib/sndrv-ctrl-virtio_snd.so &&
        exec io-snd -c /tmp/io_snd_virtio.conf </dev/null >/tmp/vsnd-start.log 2>&1' \
        >"$stage/driver.log" 2>&1 &
    driver_job=$!
    "$qvm_tool" ssh "$vm" 'waitfor /dev/snd/controlC0 10'
fi
remote=$("$qvm_tool" ssh "$vm" 'mktemp -d "$HOME/qvoice-t7.XXXXXXXX"')
[[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]]
"$qvm_tool" put "$vm" "$stage/qvoice" "$stage/t7-engine" tests/target/t7-alert.py "$remote/"
if [[ $measure == 1 ]]; then
    python3 -B tests/target/t7-measure.py "$capture" "$stage/measure.port" "$count" &
    measure_job=$!
    for ((i = 0; i < 100; i++)); do
        [[ -s $stage/measure.port ]] && break
        sleep 0.02
    done
    port=$(cat "$stage/measure.port")
    [[ $port =~ ^[0-9]+$ ]]
    mode+=("$port")
fi
timeout 180s "$qvm_tool" sudo "$vm" "cd '$remote' && chmod 755 qvoice t7-engine &&
    python3 t7-alert.py '$count' ${mode[*]}"
if [[ $measure == 1 ]]; then
    wait "$measure_job"
    measure_job=
fi
if ((${#mode[@]})); then
    "$qvm_tool" down "$vm" >/dev/null
    booted=0
    python3 tests/target/t7-alert.py capture "$capture" "$count"
fi

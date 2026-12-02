#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -euo pipefail
qvm_tool=${QVM_TOOL:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/tools/qvm}
cd "$(dirname "$0")/../../../.."
vm=${1:?Usage: sound.sh MACHINE}
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || exit 2
sound=${QV_SOUND_DIR:-../_shared/sound}
if [[ -z ${QV_SOUND_DIR:-} && ! -d $sound ]]; then
    sound=../../_shared/sound
fi
driver=$sound/x86_64/sndrv-ctrl-virtio_snd.so
config=$sound/io_snd_virtio.conf
if [[ ! -s $driver || ! -s $config ]]; then
    echo 'TODO T6 shared sound driver is missing'
    exit 77
fi

tests=src/service/qnx/tests
piper=${QV_TEST_PIPER:-build/engine-test/piper}
service=${QV_TEST_SERVICE:-build/qnx-x86_64/qvoice}
voice=en_US-joe-medium
device=${QV_TEST_PCM:-pcmPreferredp}
count=${QV_TEST_SOUND_COUNT:-50}
[[ $count =~ ^([1-9]|[1-4][0-9]|50)$ ]] || exit 2
[[ $device =~ ^[a-zA-Z0-9_.,:-]+$ ]] || exit 2
mkdir -p build
output=$(mktemp -d "$PWD/build/qvoice-sound.XXXXXXXX")
phrases=(
    'The quick brown fox jumps over the lazy dog.'
    'The weather is sunny today.'
    'The kitchen door is closed.'
    'A small bird landed on the fence.'
    'We will meet by the river.'
)
for ((i = 0; i < count; ++i)); do
    echo "${phrases[i % ${#phrases[@]}]}"
done >"$output/sentences.txt"

exec 8>"${TMPDIR:-/tmp}/qvoice-file-$vm.lock"
flock -n 8
if systemctl is-active --quiet "qvm-$vm"; then
    echo "$vm is already in use" >&2
    exit 2
fi
while ! error=$("$qvm_tool" up "$vm" --sound 2>&1 >/dev/null); do
    case "$error" in
    *"limit reached:"*) sleep 60;;
    *"did not answer ssh"*) "$qvm_tool" down "$vm" >/dev/null; exit 1;;
    *) printf '%s\n' "$error" >&2; exit 1;;
    esac
done
cleanup() {
    "$qvm_tool" down "$vm" >/dev/null
    if [[ -n ${driver_job:-} ]]; then wait "$driver_job" 2>/dev/null || :; fi
    if [[ -n ${service_job:-} ]]; then wait "$service_job" 2>/dev/null || :; fi
    if [[ -n ${engine_job:-} ]]; then wait "$engine_job" 2>/dev/null || :; fi
}
trap cleanup EXIT
capture_dir=$(qvm info "$vm" | sed -n 's/^dir=//p')
remote=$("$qvm_tool" ssh "$vm" 'mktemp -d "$HOME/qvoice-sound.XXXXXXXX"')
[[ $remote =~ ^/[a-zA-Z0-9_./-]+$ && -d $capture_dir ]]
"$qvm_tool" put "$vm" "$driver" "$config" /tmp/
"$qvm_tool" sudo "$vm" 'slay -f io-snd 2>/dev/null; cp /tmp/sndrv-ctrl-virtio_snd.so /usr/lib/ &&
    chmod 755 /usr/lib/sndrv-ctrl-virtio_snd.so &&
    exec io-snd -c /tmp/io_snd_virtio.conf </dev/null >/tmp/vsnd-start.log 2>&1' \
    >"$output/driver-ssh.log" 2>&1 &
driver_job=$!
if ! "$qvm_tool" ssh "$vm" 'waitfor /dev/snd/controlC0 10'; then
    "$qvm_tool" get "$vm" /tmp/vsnd-start.log "$output/" || :
    echo "FAIL T6 sound device did not appear. See $output/vsnd-start.log" >&2
    exit 1
fi
"$qvm_tool" ssh "$vm" "mkdir '$remote/models'"
"$qvm_tool" put "$vm" "$service" "$piper/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz} \
    "$tests/"{devices.py,play_capture.py} "$output/sentences.txt" "$remote/"
"$qvm_tool" put "$vm" "$piper/$voice.onnx" "$piper/$voice.onnx.json" "$remote/models/"
"$qvm_tool" sudo "$vm" 'apk add onnxruntime=1.24.4-r0' >"$output/runtime.log" 2>&1
"$qvm_tool" ssh "$vm" "cd '$remote' && chmod 755 ./qvoice ./qvoice-engine && tar xzf espeak-ng-data.tgz"
"$qvm_tool" sudo "$vm" "cd '$remote' && exec ./qvoice --pcm '$device' </dev/null >service.log 2>&1" \
    >"$output/service-ssh.log" 2>&1 &
service_job=$!
"$qvm_tool" sudo "$vm" "cd '$remote' && export LD_LIBRARY_PATH='$remote' && exec nice -n 5 ./qvoice-engine \
    '$voice' '$remote/models' '$remote/espeak-ng-data' 22050 </dev/null >engine.log 2>&1" \
    >"$output/engine-ssh.log" 2>&1 &
played=0
for ((i = 1; i <= count; ++i)); do
    timeout 100s "$qvm_tool" ssh "$vm" "cd '$remote' && python3 play_capture.py '$i'" || { played=$?; break; }
    # Let the capture file receive the final buffer before recording its end.
    sleep 0.15
    stat -c %s "$capture_dir/out.wav" >>"$output/offsets.txt"
    if ((i % 10 == 0)); then echo "Captured $i speech requests"; fi
done
"$qvm_tool" get "$vm" "$remote/service.log" "$output/"
"$qvm_tool" get "$vm" "$remote/engine.log" "$output/"
cleanup
trap - EXIT
cp "$capture_dir/out.wav" "$output/capture.wav"
echo "T6 capture folder: $output"
[[ $played == 0 ]] || exit "$played"
echo 'PASS playback and idle signals for captured sentences'
python3 "$tests/split_capture.py" "$output" "$count"

bad=0
declare -a jobs
collect_readback() {
    local clip=$1
    wait "${jobs[clip]}" || bad=1
    cat "$output/readback-$clip.txt"
}
i=0
while IFS= read -r expected; do
    ((i += 1))
    if ((i > 2)); then collect_readback "$((i - 2))"; fi
    bash tests/target/listen.sh "$output/$i.wav" "$expected" >"$output/readback-$i.txt" 2>&1 &
    jobs[i]=$!
done <"$output/sentences.txt"
if ((i > 1)); then collect_readback "$((i - 1))"; fi
collect_readback "$i"
[[ $bad == 0 ]]
if [[ $count == 50 ]]; then
    echo 'PASS T6 read back 50 captured sentences'
else
    echo "PASS T6 smoke read back $count captured sentences"
fi

#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -o pipefail
cd "$(dirname "$0")/.." || exit 1
root=$PWD

ids=(T0 T1 T2 T3 T4 T5 T6 T7 T8 T9)
if [[ ${1:-} == --case && $# == 3 ]]; then
    requested=$2
    vm=$3
    if [[ ! $requested =~ ^(T[0-9]|T6[ab])$ ]]; then
        echo 'Choose T0 to T9, T6a or T6b.' >&2
        exit 2
    fi
elif [[ $# == 1 ]]; then
    requested=
    vm=$1
else
    echo 'Usage: gate.sh MACHINE or gate.sh --case T0..T9|T6a|T6b MACHINE' >&2
    exit 2
fi
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || exit 2
# GATE_PC_CHECK may name a host script that prints "free" when the PC can take a full run.
if [[ -z $requested && -n ${GATE_PC_CHECK:-} ]]; then
    gaming=$(powershell.exe -NoProfile -File "$GATE_PC_CHECK" | tr -d '\r')
    if [[ $gaming != free ]]; then
        echo 'Start the full gate when the PC is free.' >&2
        exit 2
    fi
fi
mkdir -p build/gate || exit 1
run=$(mktemp -d "$PWD/build/gate/run.XXXXXXXX") || exit 1
piper=${QV_TEST_PIPER:-build/engine-test/piper}
voice=en_US-joe-medium
base=https://huggingface.co/rhasspy/piper-voices/resolve/670c4b326e8dfbdbbe6c14a9c5f56d4bb93dcd05/en/en_US/joe/medium
exec 9>"${TMPDIR:-/tmp}/qvoice-gate-$vm.lock"
flock -n 9 || exit 2
if systemctl is-active --quiet "qvm-$vm"; then
    echo 'The test machine is in use.' >&2
    exit 2
fi

boot_guest() {
    while ! "$root/tools/qvm" up "$vm" "$@" >/dev/null 2>"$run/boot.log"; do
        if grep -Fq 'limit reached:' "$run/boot.log"; then
            sleep 60
            continue
        fi
        if ! grep -Fq 'is already up' "$run/boot.log"; then "$root/tools/qvm" down "$vm" >/dev/null; fi
        echo 'Could not start the test guest. See boot.log.' >&2
        return 1
    done
}

with_guest() (
    set -e
    boot_guest
    trap '"$root/tools/qvm" down "$vm" >/dev/null' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    "$@"
)

voice_files() {
    mkdir -p "$piper"
    local ext
    for ext in onnx onnx.json; do
        if [[ ! -s $piper/$voice.$ext ]]; then
            curl -fsSL --retry 2 "$base/$voice.$ext" -o "$piper/$voice.$ext.download"
            mv "$piper/$voice.$ext.download" "$piper/$voice.$ext"
        fi
    done
    printf '%s  %s\n' \
        abf4b998e34045cbd00eaf050de2de620f81ded6eb8b85a24b022a1c2b3f08d2 "$piper/$voice.onnx" \
        9b91a652090ffa8a49e36569afa9acc8ead2b3a22a950e8e6ca11914f3e85d56 "$piper/$voice.onnx.json" \
        | sha256sum --check --status
}

test_t0() {
    source ~/qnx800/qnxsdp-env.sh >/dev/null
    bash scripts/build.sh
    while :; do
        if bash tests/target/t0-skeleton.sh "$vm" >"$run/t0-target.log" 2>&1; then break; fi
        if ! grep -Fq 'limit reached:' "$run/t0-target.log"; then
            echo 'T0 speech device check stopped. See t0-target.log.'
            return 1
        fi
        sleep 60
    done
    tail -n 1 "$run/t0-target.log"
}

unpatched_piper() {
    local status=0
    PIPER_NATIVE_LOG="$run/unpatched.log" bash scripts/build-native.sh "$vm" --unpatched || status=$?
    if [[ $status != 2 ]] ||
        ! grep -E 'endian\.h:126.*platform not supported' "$run/unpatched.log" >/dev/null; then
        echo "T1 expected the original Piper byte order diagnostic. Build exit $status."
        return 1
    fi
    echo 'PASS T1 reproduced the original Piper byte order diagnostic'
}

native_hello() {
    PIPER_NATIVE_LOG="$run/native.log" bash scripts/build-native.sh "$vm" >"$run/native-summary.txt"
    local remote
    remote=$(sed -n 's/^Guest work directory: //p' "$run/native-summary.txt")
    bash patches/native-test/t2-smoke.sh "$vm" "$remote" "$piper/$voice.onnx" "$run/native"
    cp "build/native/$vm/espeak-ng-data.tgz" "$run/native/"
}

test_t2() {
    voice_files
    source ~/qnx800/qnxsdp-env.sh >/dev/null
    with_guest native_hello
    bash cmake/test-cross.sh "$vm" "$piper/$voice.onnx" "$run/native"
    echo 'PASS T2 native and cross builds spoke Hello with matching samples'
}

stage_engines() {
    local arch
    for arch in x86_64 aarch64; do
        bash src/engine/build.sh "$arch" "build/qnx-$arch/qvoice-engine" "build/cross/$arch/lib"
    done
    cp build/qnx-x86_64/qvoice-engine build/cross/x86_64/lib/libpiper.so \
        "$run/native/espeak-ng-data.tgz" "$piper/"
}

audio_inputs() {
    voice_files
    local file
    for file in qvoice-engine libpiper.so espeak-ng-data.tgz; do
        if [[ ! -s $piper/$file ]]; then
            if [[ $piper != build/engine-test/piper ]]; then
                echo "Missing $piper/$file"
                return 2
            fi
            bash src/engine/tests/stream.sh "$vm" --native
            break
        fi
    done
    source ~/qnx800/qnxsdp-env.sh >/dev/null
    make build/qnx-x86_64/qvoice
    export QV_TEST_PIPER="$piper"
}

test_t5() {
    audio_inputs
    bash src/service/qnx/tests/file.sh "$vm"
}

test_t4() {
    make -C tests/host test
    bash src/service/qnx/tests/pcm-recovery.sh
    bash tests/test-gate-summary.sh
    bash tests/test-timing-lock.sh
    python3 -B tests/target/t7-measure-test.py
    echo 'PASS T4 queue, lanes, cache, fade and sound recovery'
}

sentences() {
    cat <<'TEXT'
Please close the front door.
Can you open the window?
The soup is ready to eat.
Take your yellow coat to school.
Your shoes are by the door.
My family is waiting outside.
The dog is waiting for dinner.
She poured milk into the cup.
Please turn off the lamp.
The park is quiet this morning.
Your jacket is in the closet.
A bird is singing in the garden.
This box is full of books.
Your tea is getting cold.
He found a shell on the beach.
Can we meet after lunch?
The lamp is next to the chair.
That plate is for you.
I will bring a bag of apples.
The bus stops at the corner.
Wash your hands with warm water.
My brother is reading a book.
The blue shirt is clean.
The baby smiled at her dad.
Take the stairs to the kitchen.
The train is at the station.
We have enough eggs for breakfast.
The grass is wet from the rain.
His hat fell behind the bench.
Tell me when the water boils.
You can keep the change.
The red cup is yours.
I need a new pair of socks.
Leave the letter on my desk.
She cut the cake into small pieces.
The front gate is closed.
Let's pick some flowers today.
They sat outside in the sun.
I can hear the rain on the roof.
Please put the toy in the box.
Draw a circle on the paper.
The cat climbed onto the bed.
We need some milk from the store.
There is a lamp in the bedroom.
Please give the dog some water.
Keep the bag next to your feet.
Put your money in your pocket.
The train arrived before dark.
Her bike is beside the fence.
The sky is clear this evening.
TEXT
}

record_sentences() (
    set -e
    local sound=${QV_SOUND_DIR:-../_shared/sound}
    if [[ -z ${QV_SOUND_DIR:-} && ! -d $sound ]]; then sound=../../_shared/sound; fi
    local driver=$sound/x86_64/sndrv-ctrl-virtio_snd.so config=$sound/io_snd_virtio.conf
    local output=$run/t6 remote driver_job= service_job= engine_job= booted=0
    local sound_commit have_counters=0 info=$sound/x86_64/vsnd-info
    local rate=22050
    [[ -s $driver && -s $config ]] || { echo 'T6 shared sound files are missing.'; return 2; }
    mkdir -p "$output/captured" "$output/reference"
    sound_commit=$(cat "$sound/SOURCE-COMMIT.txt" 2>/dev/null || :)
    echo "T6 shared sound source: ${sound_commit:-unknown}"
    if [[ -n $sound_commit && $sound_commit != 4c82d163* && ${QV_T6_COUNTERS:-1} == 1 ]]; then
        [[ -s $info ]] || { echo 'T6 driver counter reader is missing.'; return 2; }
        have_counters=1
        mkdir "$output/counters"
    fi
    sentences >"$output/sentences.txt"
    [[ $(sort -u "$output/sentences.txt" | wc -l) == 50 ]]
    cp "$output/sentences.txt" "$output/captured/"
    cp "$output/sentences.txt" "$output/reference/"
    # Use the same model and disable random changes in both renders.
    python3 - "$piper/$voice.onnx.json" "$output/$voice.onnx.json" <<'PY'
import json
import sys
from pathlib import Path
settings = json.loads(Path(sys.argv[1]).read_text())
settings["inference"].update(noise_scale=0, noise_w=0)
Path(sys.argv[2]).write_text(json.dumps(settings))
PY
    exec 8>"${TMPDIR:-/tmp}/qvoice-file-$vm.lock"
    flock -n 8
    if systemctl is-active --quiet "qvm-$vm"; then return 2; fi
    cleanup() {
        if ((booted)); then "$root/tools/qvm" down "$vm" >/dev/null; fi
        for job in "$driver_job" "$service_job" "$engine_job"; do
            if [[ -n $job ]]; then wait "$job" 2>/dev/null || :; fi
        done
    }
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    # Use the direct device at the voice rate and keep the shared config intact.
    sed 's/^disable_sw_mixer=.*/disable_sw_mixer=1/' "$config" >"$output/io_snd_virtio.conf"
    config=$output/io_snd_virtio.conf
    if ! grep -Fxq 'disable_sw_mixer=1' "$config"; then
        echo 'T6 needs a sound config with a mixer setting.'
        return 2
    fi
    boot_guest -- -audiodev "wav,id=snd0,path=$output/out.wav,out.frequency=$rate,timer-period=1000" \
        -device virtio-sound-pci,audiodev=snd0
    booted=1
    local guests
    guests=$("$root/tools/qvm" list | awk '$2 == "active" { ++n } END { print n+0 }')
    echo "T6 active guests at boot: $guests"
    remote=$("$root/tools/qvm" ssh "$vm" 'mktemp -d "$HOME/qvoice-t6.XXXXXXXX"')
    [[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]]
    "$root/tools/qvm" put "$vm" "$driver" "$config" /tmp/
    if ((have_counters)); then
        "$root/tools/qvm" put "$vm" "$info" "$remote/"
        "$root/tools/qvm" ssh "$vm" "chmod 755 '$remote/vsnd-info'"
        [[ $(cat "$sound/SOURCE-COMMIT.txt") == "$sound_commit" ]]
    fi
    "$root/tools/qvm" sudo "$vm" 'slay -f io-snd 2>/dev/null; cp /tmp/sndrv-ctrl-virtio_snd.so /usr/lib/ &&
        chmod 755 /usr/lib/sndrv-ctrl-virtio_snd.so &&
        exec io-snd -c /tmp/io_snd_virtio.conf </dev/null >/tmp/vsnd-start.log 2>&1' \
        >"$output/driver.log" 2>&1 &
    driver_job=$!
    "$root/tools/qvm" ssh "$vm" 'waitfor /dev/snd/controlC0 10'
    "$root/tools/qvm" ssh "$vm" "mkdir '$remote/models'"
    "$root/tools/qvm" put "$vm" "${QV_TEST_SERVICE:-build/qnx-x86_64/qvoice}" \
        "$piper/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz} \
        src/service/qnx/tests/{devices.py,play_capture.py} "$output/sentences.txt" "$remote/"
    "$root/tools/qvm" put "$vm" "$piper/$voice.onnx" "$output/$voice.onnx.json" "$remote/models/"
    "$root/tools/qvm" sudo "$vm" 'apk add onnxruntime=1.24.4-r0' >"$output/runtime.log" 2>&1
    "$root/tools/qvm" ssh "$vm" "cd '$remote' && chmod 755 qvoice qvoice-engine && tar xzf espeak-ng-data.tgz"

    counter_snapshot() {
        local clip moment=$2
        printf -v clip '%02d' "$1"
        "$root/tools/qvm" sudo "$vm" "cd '$remote' && ./vsnd-info" \
            | grep '^vsnd-info 0\.1 counters ' >"$output/counters/$clip-$moment.txt"
    }

    local mode i
    for mode in reference captured; do
        local -a flags=(--wav reference.wav --rate "$rate")
        local trace=0
        if [[ $mode == captured ]]; then
            flags=(--pcm hw:0,0)
            trace=1
        fi
        "$root/tools/qvm" sudo "$vm" "cd '$remote' && echo \$\$ >service.pid && export QV_PCM_TRACE=$trace && exec ./qvoice ${flags[*]} \
            </dev/null >$mode-service.log 2>&1" >"$output/$mode/service.log" 2>&1 &
        service_job=$!
        "$root/tools/qvm" ssh "$vm" 'waitfor /dev/speech/ctl 10'
        "$root/tools/qvm" sudo "$vm" "cd '$remote' && echo \$\$ >engine.pid && export LD_LIBRARY_PATH='$remote' &&
            exec nice -n 5 ./qvoice-engine '$voice' '$remote/models' '$remote/espeak-ng-data' '$rate' \
            </dev/null >$mode-engine.log 2>&1" >"$output/$mode/engine.log" 2>&1 &
        engine_job=$!
        for ((i = 1; i <= 50; ++i)); do
            if [[ $mode == reference ]]; then
                timeout 100s "$root/tools/qvm" ssh "$vm" "cd '$remote' && python3 play_capture.py '$i' &&
                    wc -c <reference.wav" >>"$output/$mode/offsets.txt"
            else
                if ((have_counters)); then counter_snapshot "$i" before; fi
                timeout 100s "$root/tools/qvm" ssh "$vm" "cd '$remote' && python3 play_capture.py '$i'"
                sleep 0.15
                stat -c %s "$output/out.wav" >>"$output/$mode/offsets.txt"
                if ((have_counters)); then counter_snapshot "$i" after; fi
            fi
            if ((i % 10 == 0)); then echo "T6 $mode $i of 50"; fi
        done
        "$root/tools/qvm" sudo "$vm" "cd '$remote' && kill -TERM \$(cat engine.pid) \$(cat service.pid)"
        wait "$engine_job" || :
        wait "$service_job" || :
        engine_job=
        service_job=
        "$root/tools/qvm" get "$vm" "$remote/$mode-service.log" "$output/$mode/"
        "$root/tools/qvm" get "$vm" "$remote/$mode-engine.log" "$output/$mode/"
        if [[ $mode == reference ]]; then
            "$root/tools/qvm" get "$vm" "$remote/reference.wav" "$output/$mode/capture.wav"
        fi
    done
    # Keep the sound driver's own messages: its start log and its system log lines.
    "$root/tools/qvm" sudo "$vm" 'cat /tmp/vsnd-start.log 2>/dev/null; slog2info 2>/dev/null | grep -i -e vsnd -e io-snd' \
        >"$output/io-snd.log" 2>&1 || :
    echo "T6 sound driver completion errors: $(grep -c 'playback completion error' "$output/io-snd.log")"
    cleanup
    booted=0
    driver_job=
    mv "$output/out.wav" "$output/captured/capture.wav"
    for mode in reference captured; do
        python3 src/service/qnx/tests/split_capture.py "$output/$mode" 50
    done
)

test_t6a() {
    local trace_status=0 waveform_status=0
    if [[ -d $run/t6/counters ]]; then
        python3 tests/target/t6_pcm_trace.py "$run/t6" >"$run/T6-position.log" 2>&1 || trace_status=$?
    fi
    python3 tests/target/t6_sound.py "$run/t6" || waveform_status=$?
    if ((trace_status)); then
        tail -n 1 "$run/T6-position.log"
        return "$trace_status"
    fi
    return "$waveform_status"
}

test_t6b() {
    local model=$root/build/listen/ggml-small.en.bin
    local sha=c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d
    if ! printf '%s  %s\n' "$sha" "$model" | sha256sum --check --status; then
        echo 'T6b needs the pinned small.en model. See tests/target/listen-handoff.md.'
        return 2
    fi
    WHISPER_MODEL="$model" bash tests/target/listen.sh --batch "$run/t6"
}

test_t7() {
    local status
    while :; do
        status=0
        QV_T7_ATTEMPTS=1000 QV_T7_DIRECT=0 bash tests/target/t7-alert.sh "$vm" >"$run/t7-target.log" 2>&1 || status=$?
        if ((status == 0)); then break; fi
        if ! grep -Fq 'limit reached:' "$run/t7-target.log"; then
            echo 'T7 alert check stopped. See t7-target.log.'
            return "$status"
        fi
        sleep 60
    done
    grep -F 'PASS next block starts the cached alert in 1000 of 1000 attempts' "$run/t7-target.log"
    grep -F 'PASS engine stopped, alert ID' "$run/t7-target.log"
    echo 'PASS T7 cut in 1000 times and played a cached alert with the engine stopped'
}

test_t9() {
    bash src/tools/test-model.sh
    bash policy/test-alert.sh "$vm"
}

report=$run/summary.txt
result=0
run_case() {
    local id=$1 status=0 outcome
    shift
    printf '%s command ' "$id" | tee -a "$report"
    printf '%q ' bash scripts/gate.sh --case "$id" "$vm" | tee -a "$report"
    printf '\n' | tee -a "$report"
    ( set -e; "$@" ) >"$run/$id.log" 2>&1
    status=$?
    outcome=$(tail -n 1 "$run/$id.log")
    if ((status == 0)); then
        printf '%s PASS. %s\n' "$id" "$outcome" | tee -a "$report"
    else
        if [[ $id == T6[ab] && -n $outcome ]]; then
            printf '%s\n' "$outcome" | tee -a "$report"
        fi
        printf '%s FAIL. Exit %s. See %s/%s.log.\n' "$id" "$status" "$run" "$id" | tee -a "$report"
        result=1
    fi
}

capture_unavailable() {
    echo "T6 recording did not complete. See $run/T6-capture.log."
    return "$capture_status"
}

run_t6() {
    local capture_status id command
    (
        set -e
        if [[ -n ${QV_TEST_SERVICE:-} && -n ${QV_TEST_PIPER:-} ]]; then
            voice_files
        else
            audio_inputs
        fi
        record_sentences
    ) >"$run/T6-capture.log" 2>&1
    capture_status=$?
    grep -F -e 'T6 active guests at boot:' -e 'T6 shared sound source:' "$run/T6-capture.log" || :
    for id in T6a T6b; do
        [[ $requested != T6[ab] || $requested == "$id" ]] || continue
        command=test_${id,,}
        if ((capture_status != 0)); then command=capture_unavailable; fi
        run_case "$id" "$command"
    done
}

test_t2_and_stage() {
    test_t2
    if [[ $piper == build/engine-test/piper ]]; then
        stage_engines
        echo 'PASS T2 matching Hello samples and built both handoff engines'
    fi
}

source scripts/timing-lock.sh
for id in "${ids[@]}"; do
    [[ -z $requested || $requested == "$id" || ($id == T6 && $requested == T6[ab]) ]] || continue
    # Only the rows with a timing result hold the shared timing lock (see scripts/timing-lock.sh).
    case "$id" in
        T6 | T7 | T8 | T9) timing_lock ;;
        *) timing_unlock ;;
    esac
    case "$id" in
        T0) run_case T0 test_t0 ;;
        T1) run_case T1 with_guest unpatched_piper ;;
        T2) run_case T2 test_t2_and_stage ;;
        T3) run_case T3 with_guest bash scripts/run-upstream-tests.sh "$vm" ;;
        T4) run_case T4 test_t4 ;;
        T5) run_case T5 test_t5 ;;
        T6) run_t6 ;;
        T7) run_case T7 test_t7 ;;
        T8) run_case T8 bash tests/target/t8-load.sh "$vm" ;;
        T9) run_case T9 test_t9 ;;
    esac
done

timing_unlock

# Every row that ran must leave exactly one result line in the summary.
bash scripts/gate-summary.sh "$report" "$requested" "${ids[@]}" | tee -a "$report"
((PIPESTATUS[0] == 0)) || result=1
echo "Gate receipts: $run"
exit "$result"

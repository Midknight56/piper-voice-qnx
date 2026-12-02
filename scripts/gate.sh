#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -o pipefail
cd "$(dirname "$0")/.." || exit 1

ids=(T0 T1 T2 T3 T4 T5 T6 T7 T8 T9)
if [[ ${1:-} == --case && $# == 3 ]]; then
    requested=$2
    vm=$3
    if [[ ! $requested =~ ^T[0-9]$ ]]; then
        echo 'Choose one test from T0 to T9.' >&2
        exit 2
    fi
elif [[ $# == 1 ]]; then
    requested=
    vm=$1
else
    echo 'Usage: gate.sh MACHINE or gate.sh --case T0..T9 MACHINE' >&2
    exit 2
fi
[[ $vm =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || exit 2
if [[ -z $requested ]]; then
    gaming=$(powershell.exe -NoProfile -File 'D:\Projects\qnx-hackathon\tools\is-gaming.ps1' | tr -d '\r')
    if [[ $gaming != free ]]; then
        echo 'Start the full gate when the owner is free.' >&2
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
    while ! qvm up "$vm" "$@" >/dev/null 2>"$run/boot.log"; do
        if grep -Fq 'limit reached:' "$run/boot.log"; then
            sleep 60
            continue
        fi
        if ! grep -Fq 'is already up' "$run/boot.log"; then qvm down "$vm" >/dev/null; fi
        echo 'Could not start the test guest. See boot.log.' >&2
        return 1
    done
}

with_guest() (
    set -e
    boot_guest
    trap 'qvm down "$vm" >/dev/null' EXIT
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
    export WHISPER_CLI=${WHISPER_CLI:-$PWD/build/listen/whisper.cpp/build/bin/whisper-cli}
    export WHISPER_MODEL=${WHISPER_MODEL:-$PWD/build/listen/ggml-base.en.bin}
    export WHISPER_SECOND_MODEL=${WHISPER_SECOND_MODEL:-$PWD/build/listen/ggml-small.en.bin}
    if [[ ! -x $WHISPER_CLI || ! -s $WHISPER_MODEL || ! -s $WHISPER_SECOND_MODEL ]]; then
        echo 'Set up both readback models using tests/target/listen-handoff.md.'
        return 2
    fi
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
    echo 'PASS T4 queue, lanes, cache and fade'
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
    local output=$run/t6 remote capture_dir driver_job= service_job= engine_job= booted=0
    local device=${QV_TEST_PCM:-pcmPreferredp}
    [[ $device =~ ^[a-zA-Z0-9_.,:-]+$ ]] || return 2
    [[ -s $driver && -s $config ]] || { echo 'T6 shared sound files are missing.'; return 2; }
    mkdir -p "$output/captured" "$output/reference"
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
        if ((booted)); then qvm down "$vm" >/dev/null; fi
        for job in "$driver_job" "$service_job" "$engine_job"; do
            if [[ -n $job ]]; then wait "$job" 2>/dev/null || :; fi
        done
    }
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    boot_guest --sound
    booted=1
    capture_dir=$(qvm info "$vm" | sed -n 's/^dir=//p')
    remote=$(qvm ssh "$vm" 'mktemp -d "$HOME/qvoice-t6.XXXXXXXX"')
    [[ $remote =~ ^/[a-zA-Z0-9_./-]+$ && -d $capture_dir ]]
    qvm put "$vm" "$driver" "$config" /tmp/
    qvm sudo "$vm" 'slay -f io-snd 2>/dev/null; cp /tmp/sndrv-ctrl-virtio_snd.so /usr/lib/ &&
        chmod 755 /usr/lib/sndrv-ctrl-virtio_snd.so &&
        exec io-snd -c /tmp/io_snd_virtio.conf </dev/null >/tmp/vsnd-start.log 2>&1' \
        >"$output/driver.log" 2>&1 &
    driver_job=$!
    qvm ssh "$vm" 'waitfor /dev/snd/controlC0 10'
    qvm ssh "$vm" "mkdir '$remote/models'"
    qvm put "$vm" "${QV_TEST_SERVICE:-build/qnx-x86_64/qvoice}" \
        "$piper/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz} \
        src/service/qnx/tests/{devices.py,play_capture.py} "$output/sentences.txt" "$remote/"
    qvm put "$vm" "$piper/$voice.onnx" "$output/$voice.onnx.json" "$remote/models/"
    qvm sudo "$vm" 'apk add onnxruntime=1.24.4-r0' >"$output/runtime.log" 2>&1
    qvm ssh "$vm" "cd '$remote' && chmod 755 qvoice qvoice-engine && tar xzf espeak-ng-data.tgz"

    local mode i
    for mode in reference captured; do
        local -a flags=(--wav reference.wav)
        if [[ $mode == captured ]]; then flags=(--pcm "$device"); fi
        qvm sudo "$vm" "cd '$remote' && echo \$\$ >service.pid && exec ./qvoice ${flags[*]} \
            </dev/null >$mode-service.log 2>&1" >"$output/$mode/service.log" 2>&1 &
        service_job=$!
        qvm ssh "$vm" 'waitfor /dev/speech/ctl 10'
        qvm sudo "$vm" "cd '$remote' && echo \$\$ >engine.pid && export LD_LIBRARY_PATH='$remote' &&
            exec nice -n 5 ./qvoice-engine '$voice' '$remote/models' '$remote/espeak-ng-data' 22050 \
            </dev/null >$mode-engine.log 2>&1" >"$output/$mode/engine.log" 2>&1 &
        engine_job=$!
        for ((i = 1; i <= 50; ++i)); do
            if [[ $mode == reference ]]; then
                timeout 100s qvm ssh "$vm" "cd '$remote' && python3 play_capture.py '$i' &&
                    wc -c <reference.wav" >>"$output/$mode/offsets.txt"
            else
                timeout 100s qvm ssh "$vm" "cd '$remote' && python3 play_capture.py '$i'"
                sleep 0.15
                stat -c %s "$capture_dir/out.wav" >>"$output/$mode/offsets.txt"
            fi
            if ((i % 10 == 0)); then echo "T6 $mode $i of 50"; fi
        done
        qvm sudo "$vm" "cd '$remote' && kill -TERM \$(cat engine.pid) \$(cat service.pid)"
        wait "$engine_job" || :
        wait "$service_job" || :
        engine_job=
        service_job=
        qvm get "$vm" "$remote/$mode-service.log" "$output/$mode/"
        qvm get "$vm" "$remote/$mode-engine.log" "$output/$mode/"
        if [[ $mode == reference ]]; then
            qvm get "$vm" "$remote/reference.wav" "$output/$mode/capture.wav"
        fi
    done
    cleanup
    booted=0
    driver_job=
    cp "$capture_dir/out.wav" "$output/captured/capture.wav"
    for mode in reference captured; do
        python3 src/service/qnx/tests/split_capture.py "$output/$mode" 50
    done
)

check_sentences() {
    python3 - "$run/t6" <<'PY'
from array import array
from concurrent.futures import ThreadPoolExecutor
import math
import os
from pathlib import Path
import subprocess
import sys
import wave

folder = Path(sys.argv[1])
rate = 16000
frame = rate // 200
length_budget = 8


def samples(path):
    raw = subprocess.check_output(
        ["sox", "-D", str(path), "-r", str(rate), "-c", "1", "-e", "signed-integer",
         "-b", "16", "-L", "-t", "raw", "-"]
    )
    output = array("h")
    output.frombytes(raw)
    if sys.byteorder != "little":
        output.byteswap()
    return output


def envelope(audio):
    levels = [math.sqrt(sum(value * value for value in audio[i:i + frame]) / frame)
              for i in range(0, len(audio), frame)]
    peak = max(levels, default=0)
    active = [i for i, level in enumerate(levels) if level > peak * 0.025]
    if not active:
        raise ValueError("No speech in clip")
    return [level / peak for level in levels[active[0]:active[-1] + 1]]


def similarity(reference, take):
    energy = sum(level * level for level in reference)
    match = 0
    fit = take
    offset = 0
    fitted_scale = 1
    # Fit a single rate change and a single offset for the whole clip.
    # Local stretches could hide a missing word or a gap.
    scales = [1 + step * 0.005 for step in range(-4, 31)]
    same_length = [scale for scale in scales
                   if abs(len(reference) - round(len(take) / scale)) <= length_budget]
    for scale in same_length or scales:
        candidate = []
        for index in range(round(len(take) / scale)):
            position = index * scale
            low = min(int(position), len(take) - 1)
            high = min(low + 1, len(take) - 1)
            candidate.append(take[low] + (position - low) * (take[high] - take[low]))
        norm = math.sqrt(energy * sum(level * level for level in candidate))
        for shift in range(-8, 9):
            begin = max(0, -shift)
            end = min(len(reference), len(candidate) - shift)
            score = sum(reference[i] * candidate[i + shift] for i in range(begin, end)) / norm
            if score > match:
                match, fit, offset = score, candidate, shift
                fitted_scale = scale

    aligned = [fit[j] if 0 <= j < len(fit) else 0
               for j in range(offset, len(reference) + offset)]
    drop = any(
        sum(part) >= 1.2 and sum(aligned[i:i + 8]) < 0.15 * sum(part)
        for i in range(0, len(reference) - 7, 2)
        if (part := reference[i:i + 8])
    )
    return match, abs(len(reference) - len(fit)), drop, fitted_scale


def write_wave(path, audio):
    with wave.open(str(path), "wb") as wav:
        wav.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        if sys.byteorder != "little":
            audio = audio[:]
            audio.byteswap()
        wav.writeframes(audio.tobytes())


sentences = (folder / "sentences.txt").read_text().splitlines()
if len(sentences) != 50 or len(set(sentences)) != 50:
    raise SystemExit("T6 needs 50 distinct sentences.")
refs = [samples(folder / "reference" / f"{i}.wav") for i in range(1, 51)]
reference_levels = list(map(envelope, refs))
with wave.open(str(folder / "captured" / "1.wav"), "rb") as capture:
    capture_rate = capture.getframerate()

good, wrong = [], []
calibration = folder / "calibration.wav"
for i in range(20):
    source = folder / "reference" / f"{i + 1}.wav"
    speed = 1 / (1.04 + i * 0.0055)
    subprocess.run(["sox", "-D", str(source), "-r", str(capture_rate), "-c", "2",
                    str(calibration), "speed", str(speed), "pad", "0.085", "0.075"], check=True)
    known = envelope(samples(calibration))
    good.append(similarity(reference_levels[i], known)[0])
    wrong.append(similarity(reference_levels[i + 20], known)[0])
calibration.unlink()
if min(good) - max(wrong) < 0.1:
    raise SystemExit("T6 calibration pairs overlap.")
threshold = (min(good) + max(wrong)) / 2
floor = max(wrong) + (threshold - max(wrong)) / 2
lines = ["Pair  Known good  Wrong sentence"]
lines += [f"{i:>4}  {a:>10.4f}  {b:>14.4f}" for i, (a, b) in enumerate(zip(good, wrong), 1)]
lines += [f"Sound match {threshold:.4f}. Integrity floor {floor:.4f}."]
(folder / "calibration.txt").write_text("\n".join(lines) + "\n")


def decide(metrics, matches):
    score, drift, drop, _ = metrics
    return (score >= floor and drift <= length_budget and not drop and
            ((score >= threshold and any(matches)) or (len(matches) == 2 and all(matches))))


borderline = ((floor + threshold) / 2, 0, False, 1)
assert decide((threshold, 0, False, 1), [True])
assert decide(borderline, [True, True])
assert not decide(borderline, [True, False])
assert not decide((threshold, 0, False, 1), [False, False])

audio = refs[0]
start = len(audio) * 35 // 100
end = start + rate // 3
gap_size = rate * 60 // 1000
gap_start = max(
    range(len(audio) // 4, len(audio) * 3 // 4, frame),
    key=lambda i: sum(value * value for value in audio[i:i + gap_size]),
)
bad_examples = {
    "cut speech": audio[:start] + audio[end:],
    "silenced speech": audio[:gap_start] + array("h", [0]) * gap_size + audio[gap_start + gap_size:],
    "inserted gap": audio[:gap_start] + array("h", [0]) * gap_size + audio[gap_start:],
    "wrong sentence": refs[20],
}
for label, damaged in bad_examples.items():
    path = folder / (label.replace(" ", "_") + ".wav")
    write_wave(path, damaged)
    metrics = similarity(reference_levels[0], envelope(samples(path)))
    if decide(metrics, [True, True]):
        raise SystemExit(f"T6 accepted {label} despite the damage.")
    print(f"PASS T6 rejects {label}, score {metrics[0]:.4f}", flush=True)


def readback(clip, text, model):
    result = subprocess.run(
        ["bash", "tests/target/listen.sh", str(clip), text],
        env=dict(os.environ, WHISPER_MODEL=model, WHISPER_SECOND_MODEL="/dev/null"),
        capture_output=True, text=True, timeout=120,
    )
    if result.returncode not in (0, 1):
        raise ValueError(result.stderr.strip() or "Readback could not run.")
    return result.returncode == 0, result.stdout.strip()


def check_words(clip, normalized, text, metrics):
    models = (os.environ["WHISPER_MODEL"], os.environ["WHISPER_SECOND_MODEL"])
    matches = [False, False]
    logs = []
    for rendition in (normalized, clip):
        for index, model in enumerate(models):
            if matches[index]:
                continue
            matches[index], log = readback(rendition, text, model)
            logs.append(log)
            if decide(metrics, matches):
                if rendition == clip:
                    logs.append("Original capture matched after rate aligned readback.")
                return True, "\n".join(logs)
    return False, "\n".join(logs)


def check(item):
    i, text = item
    clip = folder / "captured" / f"{i + 1}.wav"
    metrics = similarity(reference_levels[i], envelope(samples(clip)))
    score, drift, drop, scale = metrics
    ok = False
    log = "Speech integrity check rejected this clip."
    if decide(metrics, [True, True]):
        normalized = folder / "readback" / clip.name
        subprocess.run(["sox", "-D", str(clip), "-r", str(rate), "-c", "1",
                        str(normalized), "speed", str(scale)], check=True)
        ok, log = check_words(clip, normalized, text, metrics)
    return ok, f"{i + 1:02d} {'PASS' if ok else 'FAIL'} score {score:.4f}, " \
        f"rate scale {scale:.3f}, length difference {drift} frames, gap {drop}\n{log}"


passed = 0
(folder / "readback").mkdir(exist_ok=True)
with (folder / "clips.txt").open("w") as log, ThreadPoolExecutor(max_workers=2) as workers:
    for ok, line in workers.map(check, enumerate(sentences)):
        log.write(line + "\n")
        log.flush()
        passed += ok
print(f"{'PASS' if passed == 50 else 'FAIL'} T6 {passed} of 50 distinct captured sentences")
raise SystemExit(passed != 50)
PY
}

test_t6() {
    audio_inputs
    record_sentences
    check_sentences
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
    if ((status == 0)); then
        outcome=$(tail -n 1 "$run/$id.log")
        printf '%s PASS. %s\n' "$id" "$outcome" | tee -a "$report"
    else
        printf '%s FAIL. Exit %s. See %s/%s.log.\n' "$id" "$status" "$run" "$id" | tee -a "$report"
        result=1
    fi
}

test_t2_and_stage() {
    test_t2
    if [[ $piper == build/engine-test/piper ]]; then
        stage_engines
        echo 'PASS T2 matching Hello samples and built both handoff engines'
    fi
}

for id in "${ids[@]}"; do
    [[ -z $requested || $requested == "$id" ]] || continue
    case "$id" in
        T0) run_case T0 test_t0 ;;
        T1) run_case T1 with_guest unpatched_piper ;;
        T2) run_case T2 test_t2_and_stage ;;
        T3) run_case T3 with_guest bash scripts/run-upstream-tests.sh "$vm" ;;
        T4) run_case T4 test_t4 ;;
        T5) run_case T5 test_t5 ;;
        T6) run_case T6 test_t6 ;;
        T7) run_case T7 test_t7 ;;
        T8) run_case T8 bash tests/target/t8-load.sh "$vm" ;;
        T9) run_case T9 test_t9 ;;
    esac
done
echo "Gate receipts: $run"
exit "$result"

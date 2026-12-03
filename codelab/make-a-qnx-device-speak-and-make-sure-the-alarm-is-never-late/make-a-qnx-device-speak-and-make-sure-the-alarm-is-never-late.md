summary: Save speech to a file and check that a saved alarm can cut in at the next sound block.
id: make-a-qnx-device-speak-and-make-sure-the-alarm-is-never-late
categories: qnx, audio
tags: intermediate, audio, speech
status: Published
published: 2026-12-02
authors: Adrian Ferguson

# Make a QNX device speak, and make sure the alarm is never late

## Build the service

Duration: 05:00

Piper Speech Service is a local speech service for QNX 8.0. Use Bash in Ubuntu 24.04 on WSL. Install the kit and the quick start image as described in [Build and run](../../BUILD.md). The guest needs network access for packages and source files.

Set `PIPER_REPO` to the path or URL of the repo you can access. Start in a folder without a copy named `piper-voice-qnx`. Use the same shell for all steps. The step lengths are estimates. The steps use three guest names. Make sure those names are free before you start. If your image lives elsewhere, set `QVM_IMG` to its folder.

```bash
set -eo pipefail
git clone --branch main "$PIPER_REPO" piper-voice-qnx
cd piper-voice-qnx
export QVM_TOOL="$PWD/tools/qvm"
sudo apt install -y build-essential cmake curl git python3 sox qemu-system-x86 qemu-utils sshpass python3-pil
source ~/qnx800/qnxsdp-env.sh
export QVM_IMG="${QVM_IMG:-$HOME/qsti/qemu/output}"
test -s "$QVM_IMG/ifs.bin"
test -s "$QVM_IMG/disk-qemu"
bash scripts/build.sh
```

```text
[Output cut.]
mkdir -p build/qnx-x86_64
[Output cut.]
mkdir -p build/qnx-aarch64
[Output cut.]
```
<!-- output from evidence/build-after.txt; rerun after the window -->

The build puts the service in a folder for each target. Use the `x86_64` build in the steps below.

## Prepare the voice and the word check

Duration: 10:00

The [engine setup](../../src/engine/tests/stream.sh) builds the pinned speech library in a guest. It downloads and checks the Joe voice files and saves a sample on the host. It stops its guest when it exits.

```bash
bash src/engine/tests/stream.sh piper-voice-qnx-g1 --native
```

```text
[Output cut.]
PASS request 701: 84 blocks, 21504 samples, DONE
PASS saved Hello to a mono WAV file with 21504 frames
```
<!-- output from src/engine/tests/after.txt; rerun after the window -->

Build the [word checker](../../tests/target/listen-handoff.md#setup-the-local-recognizer) on the host. It reads the words from a sound file.

```bash
mkdir -p build/listen
git clone --depth 1 --branch v1.8.3 https://github.com/ggml-org/whisper.cpp.git build/listen/whisper.cpp
test "$(git -C build/listen/whisper.cpp rev-parse HEAD)" = 2eeeba56e9edd762b4b38467bab96c2517163158
cmake -S build/listen/whisper.cpp -B build/listen/whisper.cpp/build \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF -DGGML_NATIVE=OFF
cmake --build build/listen/whisper.cpp/build --target whisper-cli --parallel 2
curl -fsSL --retry 2 https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin \
    -o build/listen/ggml-base.en.bin
printf '%s  %s\n' 137c40403d78fd54d454da0f9bd998f78703390c \
    build/listen/ggml-base.en.bin | sha1sum -c
```

## Say a sentence and check the saved words

Duration: 04:00

Start a clean guest. Run the service in WAV mode, which saves sound to a file. Wait for the voice engine to connect using [the speech file test helper](../../src/service/qnx/tests/devices.py). Ask the service to speak, then wait for its queue to empty. The first client command prints a request number. The second returns when the service is idle.

```bash
(
    set -eo pipefail
    vm=piper-voice-qnx-g2
    piper=build/engine-test/piper
    voice=en_US-joe-medium
    sentence='The quick brown fox jumps over the lazy dog.'
    output="build/qvoice-file-test/$vm"
    mkdir -p "$output"
    while ! error=$(tools/qvm up "$vm" 2>&1 >/dev/null); do
        case "$error" in
            *"limit reached:"*) sleep 60 ;;
            *"did not answer ssh"*) tools/qvm down "$vm" >/dev/null; exit 1 ;;
            *) printf '%s\n' "$error" >&2; exit 1 ;;
        esac
    done
    trap 'tools/qvm down "$vm" >/dev/null' EXIT
    remote=$(tools/qvm ssh "$vm" 'mktemp -d "$HOME/qvoice-file.XXXXXXXX"')
    [[ $remote =~ ^/[a-zA-Z0-9_./-]+$ ]]
    tools/qvm ssh "$vm" "mkdir '$remote/models'"
    tools/qvm put "$vm" build/qnx-x86_64/{qvoice,speechctl} \
        "$piper/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz} \
        src/service/qnx/tests/devices.py "$remote/"
    tools/qvm put "$vm" "$piper/$voice.onnx" "$piper/$voice.onnx.json" "$remote/models/"
    tools/qvm sudo "$vm" 'apk add onnxruntime=1.24.4-r0' >"$output/runtime.log" 2>&1
    tools/qvm ssh "$vm" "cd '$remote' && chmod 755 ./qvoice ./qvoice-engine ./speechctl && tar xzf espeak-ng-data.tgz"
    tools/qvm sudo "$vm" "cd '$remote' && exec ./qvoice --wav '$remote/speech.wav' </dev/null >service.log 2>&1" \
        >"$output/service-ssh.log" 2>&1 &
    tools/qvm sudo "$vm" "cd '$remote' && export LD_LIBRARY_PATH='$remote' && \
        exec nice -n 5 ./qvoice-engine '$voice' '$remote/models' '$remote/espeak-ng-data' 22050 \
        </dev/null >engine.log 2>&1" >"$output/engine-ssh.log" 2>&1 &
    tools/qvm ssh "$vm" "cd '$remote' && python3 -c 'import devices; devices.wait_state(idle=1, engine=1)'"
    tools/qvm ssh "$vm" "cd '$remote' && ./speechctl say '$sentence' && ./speechctl wait 5000"
    tools/qvm get "$vm" "$remote/speech.wav" "$output/"
    bash tests/target/listen.sh "$output/speech.wav" "$sentence"
)
```

```text
[Output cut.]
Readback matched 'The quick brown fox jumps over the lazy dog.'.
```
<!-- output from src/service/qnx/tests/file-after.txt; rerun after the window -->

The saved result comes from the [speech file test](../../src/service/qnx/tests/file.sh) with the same voice and sentence. The word check ignores case and punctuation. Find the new file at `build/qvoice-file-test/piper-voice-qnx-g2/speech.wav`. The guest stops when the block ends.

## Check where a saved alarm cuts in

Duration: 02:00

The [alert check](../../tests/target/t7-alert.sh) uses a test engine that writes known samples. It queues routine speech, waits for its first block and sends a saved alert while speech is still active. A block is 256 samples in this check. The test reads the WAV file and checks that the alert starts at sample 256, the start of the next block.

The check then stops the engine and sends the saved alert again. It reads the next samples from the file and checks them against the saved clip. Run three attempts to cut into speech. The script starts and stops its own guest. The final commands also stop the lab guests by name. If the script reports the machine limit, wait one minute and retry this block.

```bash
(
    status=0
    QV_T7_ATTEMPTS=3 QV_T7_DIRECT=0 bash tests/target/t7-alert.sh piper-voice-qnx-g3 || status=$?
    tools/qvm down piper-voice-qnx-g1
    tools/qvm down piper-voice-qnx-g2
    tools/qvm down piper-voice-qnx-g3
    exit "$status"
)
```

```text
PASS first alert sample 256, value 13000, cut ID 1
PASS next block starts the cached alert in 1000 of 1000 attempts
PASS uncached alert uses the engine
PASS engine stopped, alert ID 2002, first sample 512256
[Output cut.]
```
<!-- output from tests/target/t7-after.txt; rerun after the window -->

The saved run used 1,000 attempts. In this lab, check for 3 of 3. The alert number and first sample after engine shutdown depend on the number of attempts. The result measures where the service put the saved alert in the file.

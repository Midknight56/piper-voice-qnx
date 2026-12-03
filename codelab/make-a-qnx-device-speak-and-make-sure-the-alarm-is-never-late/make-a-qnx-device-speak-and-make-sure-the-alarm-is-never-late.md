summary: Save speech to a file and check that a saved alarm can cut in at the next sound block.
id: make-a-qnx-device-speak-and-make-sure-the-alarm-is-never-late
categories: qnx, audio
tags: intermediate, audio, speech
status: Published
published: 2026-12-03
authors: Adrian Ferguson

# Make a QNX device speak, and check where a saved alarm cuts in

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
mkdir -p build/host
[Output cut.]
mkdir -p build/qnx-x86_64
[Output cut.]
mkdir -p build/qnx-aarch64
[Output cut.]
```

The build puts the service in a folder for each target. Use the `x86_64` build in the steps below.

## Prepare the voice and the word check

Duration: 10:00

The [engine setup](../../src/engine/tests/stream.sh) builds the pinned speech library in a guest. It downloads and checks the Joe voice files and saves a sample on the host. It stops its guest when it exits.

```bash
bash src/engine/tests/stream.sh piper-voice-qnx-g31 --native
```

Example output. The voice adds a little variation, so your block and sample counts can differ. Three runs gave 81, 83 and 84 blocks. Check for `DONE` and the saved WAV line.

```text
[Output cut.]
PASS request 701: 81 blocks, 20736 samples, DONE
PASS saved Hello to a mono WAV file with 20736 frames
```

Build the [word checker](../../tests/target/listen-handoff.md#set-up-the-local-recognizer) on the host. It reads the words from a sound file.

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

```text
[Output cut.]
[100%] Built target whisper-cli
build/listen/ggml-base.en.bin: OK
```

## Say a sentence and check the saved words

Duration: 04:00

The [speech script](../../scripts/codelab-say.sh) starts a clean guest and saves the sound to a WAV file. It waits for the speech device files and the voice engine. The client prints a request number, then waits for the service to finish speaking.

```bash
bash scripts/codelab-say.sh piper-voice-qnx-g32 "The quick brown fox jumps over the lazy dog."
```

```text
1
Readback matched 'The quick brown fox jumps over the lazy dog.'.
```

The script uses the same voice and sentence as the [speech file test](../../src/service/qnx/tests/file.sh). The word check ignores case and punctuation. Find the new file at `build/qvoice-file-test/piper-voice-qnx-g32/speech.wav`. The script stops its guest when it exits.

## Check where a saved alarm cuts in

Duration: 02:00

The [alert check](../../tests/target/t7-alert.sh) uses a test engine that writes known samples. It queues routine speech, waits for its first block and sends a saved alert while speech is still active. A block is 256 samples in this check. The test reads the WAV file and checks that the alert starts at sample 256, the start of the next block.

The check then stops the engine and sends the saved alert again. It reads the next samples from the file and checks them against the saved clip. Run three attempts to cut into speech. The script starts and stops its own guest. The final commands also stop the lab guests by name. If the script reports the machine limit, wait one minute and retry this block.

```bash
(
    status=0
    QV_T7_ATTEMPTS=3 QV_T7_DIRECT=0 bash tests/target/t7-alert.sh piper-voice-qnx-g33 || status=$?
    tools/qvm down piper-voice-qnx-g31
    tools/qvm down piper-voice-qnx-g32
    tools/qvm down piper-voice-qnx-g33
    exit "$status"
)
```

```text
PASS first alert sample 256, value 13000, cut ID 1
PASS next block starts the cached alert in 3 of 3 attempts
PASS uncached alert uses the engine
PASS engine stopped, alert ID 8, first sample 1792
PASS invalid replacement keeps the verified bank
PASS caller denied at open and on reload
```

Check for 3 of 3. The result shows where the service put the saved alert in the file.

## Start speech at boot

Duration: 03:00

Run the [boot check](../../tests/target/t9-boot.sh) from the project root in WSL. It stages the voice files from the earlier exercise and creates a small alert bank for the test. It installs the [startup script](../../conf/boot-qvoice.sh) under `/opt/qvoice` and adds a call to the stock `/system/etc/startup/post_startup.sh`. It then reboots the guest.

```bash
bash tests/target/t9-boot.sh after
```

The check reads the boot console before opening a remote shell. It then reads the saved speech events. Look for `Speech ready` with a request ID and a finished event with the same ID. The check also confirms that the saved alert plays while the voice engine is paused. Sound goes to a file. The check stops its guest when it exits. [See the saved result](../../tests/target/t9-boot-after.txt).

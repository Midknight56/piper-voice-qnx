# Piper Speech Service

A local text to speech service for QNX 8.0 that lets urgent alerts interrupt routine speech ([versions](evidence/sources.md)).

Watch the film: [38 seconds of a live run](evidence/10-film-final/piper-speech.mp4), with [captions](evidence/10-film-final/captions.srt), four stills and the [take record](evidence/10-film-final/take.txt) in the same folder.

## Judging criteria at a glance

**Technological Implementation**. In 10,000 test requests, all 2,100 accepted alerts logged an end event. The service kept responding through 100 speech engine restarts. [Check it](tests/target/t8-after.txt)

**Design**. Urgent alerts have their own queue. A saved alert cut into routine speech at the next sound block in 1,000 of 1,000 attempts. The test also played a saved alert with the speech engine stopped. [Check it](tests/target/t7-after.txt)

**Potential Impact**. The user is a machine operator at a control console who must hear an urgent alert while watching the machine, not the screen. US workplace rules ask that an alarm give warning for emergency action and be perceived above the noise ([29 CFR 1910.165](https://www.osha.gov/laws-regs/regulations/standardnumber/1910/1910.165), [quote](evidence/sources.md)). Our target is 100 ms from an urgent alert request to its first captured sample. On QEMU test machines with the shipped sound driver (commit `71e1f8b`), all 6,000 tested alerts cut into routine speech. Median times ranged from 35.800 to 36.607 ms and the 99th percentiles from 42.795 to 55.469 ms. The highest times were 49.718 ms with the mixer on and 65.582 ms with it off ([alert timing](evidence/10-T.md)). In the United States, power plant operators, distributors and dispatchers alone held about 43,700 jobs in 2025. Those in control rooms sit or stand at a control station and must take action if problems arise ([BLS](https://www.bls.gov/ooh/production/power-plant-operators-distributors-and-dispatchers.htm), [quote](evidence/sources.md)). The English word check read 46 of 50 recorded sentences word for word in the newest whole run. [Check it](evidence/gate-20261203-1655/T6b.txt)

**Innovation & AI Creativity**. The voice model makes speech on demand. The service keeps ready to play sound for urgent alerts. In three quiet runs, the lowest score for how closely the recorded sound matched the direct file was 0.995391. [Check it](tests/target/t6-pcm-status.txt)

## In short

People who monitor equipment can miss a message when their eyes are busy. Apps write text to the service on QNX 8.0 and get local speech ([versions](evidence/sources.md)). The service lets urgent alerts interrupt routine speech. All 1,000 tested alerts cut in at the next sound block ([T7](tests/target/t7-after.txt)).

## Try it

From the checkout in WSL, [prepare the demo files](BUILD.md#prepare-the-demo) and run:

```bash
bash scripts/demo.sh
```

The terminal shows each request ID and the events for speech start, routine speech cut, alert finish and queue empty. Open the saved WAV at the path printed on the last line. You will hear “Pressure check ready.” followed by routine speech cut short by “Stop. Check the pressure.” The script shuts down its guest and saves sound to the file.

## Why QNX 8.0

Making speech is the slow part, so the Piper engine runs in its own process, apart from the service that owns the
alerts. A slow or stopped engine does not hold an alert back.

- Apps write to plain device paths, `/dev/speech/say` and `/dev/speech/alert`, served by a resource manager ([qvoice.c](src/service/qnx/qvoice.c#L395)).
- The service and the engine talk with QNX messages and pulses, and pass sound blocks through shared memory ([service.c](src/service/qnx/service.c#L342), [engine.c](src/engine/engine.c#L245)).
- Known alerts are kept ready in the service, so they still play with the engine stopped ([T7](tests/target/t7-after.txt)). A saved alert never waits for the engine to make speech. One case can delay it. When the sound output thread hands a new speech job to the engine, it waits up to 500 ms for the engine to accept it. An alert that arrives during that wait starts after it. No saved test covers that case yet ([handoff case](evidence/10-alert-handoff.md)). In the six measured runs on QEMU test machines with the shipped driver, every alert stayed inside the 100 ms target ([target](evidence/sources.md), [alert timing](evidence/10-T.md)).
- The release build gives its five thread roles fixed round robin priorities: sound output 14, service requests and engine messages 12, engine requests and synthesis 8. We timed saved alerts from request to first sound on a QEMU test machine with 2 CPUs, both kept busy by our own spinning engine threads, one run of 100 alerts for each setting, on the same sound driver ([method](evidence/10-busy-timing/METHOD.md), [result](evidence/10-busy-timing/result.txt), [driver](evidence/10-busy-timing/driver.txt)). With the release priorities, 100 of 100 started within 100 ms: median 35.086 ms, 99th percentile 42.116 ms, slowest 49.889 ms, load 1.89 of 2 CPUs, 7 active test machines at boot and 5 at the end. With every role at priority 10, 0 of 100 did: median 166.744 ms, 99th percentile 208.383 ms, slowest 571.398 ms, load 1.94 of 2 CPUs, 4 active test machines at boot and 3 at the end. The equal run had fewer test machines on the PC, so the gap is not from a busier PC. One run each. This shows what our release priorities did for our service, and compares two settings of it and nothing else.

The result: all 1,000 tested alerts cut in at the next sound block ([T7](tests/target/t7-after.txt)), and all 2,100 accepted alerts in the load test ended ([T8](tests/target/t8-after.txt)).

## Run it

Use Bash in Ubuntu 24.04 on WSL ([versions](evidence/sources.md)). Install the QNX Software Development Platform 8.0 and the x86_64 QNX quick start image through QNX Software Center. Set `PIPER_REPO` to the path or URL of the repository you can access. Use a fresh clone of `main`.

```bash
set -eo pipefail
git clone --branch main "$PIPER_REPO" piper-voice-qnx
cd piper-voice-qnx
sudo apt install -y build-essential cmake curl git python3 sox qemu-system-x86 qemu-utils sshpass python3-pil
source "$HOME/qnx800/qnxsdp-env.sh"
export QVM_IMG="$HOME/qsti/qemu/output"
test -s "$QVM_IMG/ifs.bin"
test -s "$QVM_IMG/disk-qemu"
```

Set `QVM_IMG` to your quick start output folder if it differs. The tests use the repo copy of `tools/qvm` to start and stop test machines. See [BUILD.md](BUILD.md) for host and sound setup.

Fetch the Joe voice and check both files.

```bash
mkdir -p build/engine-test/piper build/listen
voice=en_US-joe-medium
voice_dir=build/engine-test/piper
voice_url=https://huggingface.co/rhasspy/piper-voices/resolve/670c4b326e8dfbdbbe6c14a9c5f56d4bb93dcd05/en/en_US/joe/medium
curl -fsSL --retry 2 "$voice_url/$voice.onnx" -o "$voice_dir/$voice.onnx"
curl -fsSL --retry 2 "$voice_url/$voice.onnx.json" -o "$voice_dir/$voice.onnx.json"
printf '%s  %s\n' \
    abf4b998e34045cbd00eaf050de2de620f81ded6eb8b85a24b022a1c2b3f08d2 "$voice_dir/$voice.onnx" \
    9b91a652090ffa8a49e36569afa9acc8ead2b3a22a950e8e6ca11914f3e85d56 "$voice_dir/$voice.onnx.json" | sha256sum -c
```

Build the word checker and fetch its two English models. The speech file check uses `base.en`. The recording word check uses `small.en`.

```bash
git clone --depth 1 --branch v1.8.3 https://github.com/ggml-org/whisper.cpp.git build/listen/whisper.cpp
test "$(git -C build/listen/whisper.cpp rev-parse HEAD)" = 2eeeba56e9edd762b4b38467bab96c2517163158
cmake -S build/listen/whisper.cpp -B build/listen/whisper.cpp/build \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF -DGGML_NATIVE=OFF
cmake --build build/listen/whisper.cpp/build --target whisper-cli --parallel 2
curl -fsSL --retry 2 https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin \
    -o build/listen/ggml-base.en.bin
printf '%s  %s\n' 137c40403d78fd54d454da0f9bd998f78703390c \
    build/listen/ggml-base.en.bin | sha1sum -c
curl -fsSL --retry 2 https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin \
    -o build/listen/ggml-small.en.bin
printf '%s  %s\n' c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d \
    build/listen/ggml-small.en.bin | sha256sum -c
```

Build the driver from the [companion Virtio Sound Driver entry](BUILD.md#run-the-full-test). Export `QV_SOUND_DIR` with the folder that holds `x86_64/sndrv-ctrl-virtio_snd.so` and `io_snd_virtio.conf`. Choose an unused machine name in `VM`, such as `speech-check`. Run the full test from a quiet host. It builds the service, runs the tests, writes sound to files and prints the results folder under `build/gate/`.

```bash
test -s "$QV_SOUND_DIR/x86_64/sndrv-ctrl-virtio_snd.so"
test -s "$QV_SOUND_DIR/io_snd_virtio.conf"
: "${VM:=speech-check}"
gate_status=0
bash scripts/gate.sh "$VM" || gate_status=$?
tools/qvm down "$VM"
test "$gate_status" -eq 0
```

## Check it

| Claim | Where to look |
| --- | --- |
| The newest whole release test passed every row, T0 to T9, on 3 Dec 2026 on main `9e63fa1` with 4 active test guests at the start. | [Release test](evidence/gate-20261203-1655.md) |
| The speech service starts at boot, loads its verified alert bank and finishes saying “Speech ready” before login. | [Boot test](tests/target/t9-boot-after.txt) |
| 10,000 attempts. All 2,100 accepted alerts ended. 100 engine restarts. No hang. | [T8 load test](tests/target/t8-after.txt) |
| 1,000 of 1,000 alerts cut in at the next block. A saved alert played with the engine stopped. | [T7 alert test](tests/target/t7-after.txt) |
| 46 of 50 sentences matched word for word in the newest whole run. The checker found 4 wrong words in 300, or 1.33 %. | [T6b word check](evidence/gate-20261203-1655/T6b.txt) |
| On a quiet host, with 2 active test guests at boot, 50 of 50 clips matched on 3 Dec 2026. The lowest match score was 0.995391. | [T6a quiet host run](evidence/t6a-quiet-20261203/run.txt) |
| On a busy host, 50 of 50 clips matched in each of four runs with 9 to 11 guests. Before the fix, 49 of 50 matched with 8. The lowest match score was 0.991229. | [T6a busy host runs](evidence/10-K/README.md) 
| The T6a checker changed on 3 Dec 2026 after clip 17 failed with its sound whole. Its offset search went from 2 ms to 50 ms because a quiet start moved the silence trim 118 samples off the true 463 sample offset. All six damaged copies are still rejected, and three older failing runs still fail at 48, 49 and 48 of 50. | [Checker change](evidence/10-S.md) |
| After a playback underrun the service sends the unplayed blocks again, in order. In three runs the driver counts agreed for all 150 clips, with 33 blocks sent again and zero errors. | [Driver counts](evidence/10-K/README.md) |
| The ARM build was checked by compiling it. | [ARM build record](evidence/build-after.txt) |
| T3 skipped 4 tests that need dictionaries without fixed versions. | [T3 test record](tests/target/listen-t3-after.txt) |

## Honest limits

- On a busy host the sound queue can run empty (an underrun). The service now keeps each block until the playback position confirms it, and sends the unplayed blocks again. T6a matched 50 of 50 clips in four busy runs. Earlier runs before this fix lost one or two clips in 50. [After the fix](evidence/10-K/README.md), [before the fix](evidence/playback-busy.txt).
- On a QEMU test machine, the longer saved alert now records in full: 13,312 of 13,312 frames with the mixer disabled on sound driver commit 71e1f8b5 ([measured](evidence/10-R.md)). On the earlier driver the end lost up to 916 frames, which is 20.8 ms of sound ([earlier](evidence/10-L.md)). The short alert cuts passed 1,000 of 1,000 in each run ([runs](evidence/10-R.md)). With the mixer on, each of three timing runs recorded 13,296 of 13,312 frames, because parts 5, 10, 16 and 22 each ran 508 frames instead of 512, and the saved alert span check failed ([alert timing](evidence/10-T.md)).
- On QEMU test machines with the 504 frame buffer, the time from an alert request to its first sound kept the same median after the fix (62.197 ms before, 62.163 ms after). The 99th percentile rose from 84.861 ms with 13 guests to 94.464 ms with 14 guests. The highest fell from 271.904 ms to 174.428 ms. [Alert timing](evidence/10-K/alerts.md).
- The word check uses the English model `small.en`. It found 4 wrong words in 300, or 1.33 %, in the newest whole run. [T6b word check](evidence/gate-20261203-1655/T6b.txt).
- The speech file check requires every word to match. In the fresh clone, both models read “quick” as “quit” on one take. A new take passed. [Fresh clone record](evidence/readme-checks.txt).
- The ARM build was checked by compiling it. The guest tests run on x86_64. [Build record](evidence/build-after.txt).
- T3 skips 4 Piper tests that need dictionaries without fixed versions. [T3 test record](tests/target/listen-t3-after.txt).
- The load test counts accepted alerts separately from rejected requests. Alerts can be rejected when the queue is full or speech is unavailable. [T8 load test](tests/target/t8-after.txt).

## Open source

The port's fixes are offered back to the projects they came from. Piper merged both of its fixes on 3 Dec 2026. eSpeak NG merged our byte order fix on 5 Dec 2026 ([state](evidence/upstream-state.txt)).

- eSpeak NG byte order fallback: https://github.com/espeak-ng/espeak-ng/pull/2728
- Piper uses the supplied language data path (merged): https://github.com/OHF-Voice/piper1-gpl/pull/401
- Piper writes the actual size in WAV files (merged): https://github.com/OHF-Voice/piper1-gpl/pull/402

## Licence

[GPL 3.0](LICENSE)

## Credits

- [Piper](https://github.com/OHF-Voice/piper1-gpl)
- [Joe voice model card](https://huggingface.co/rhasspy/piper-voices/blob/670c4b326e8dfbdbbe6c14a9c5f56d4bb93dcd05/en/en_US/joe/medium/MODEL_CARD)
- [espeak-ng](https://github.com/espeak-ng/espeak-ng)
- [whisper.cpp](https://github.com/ggml-org/whisper.cpp)
- [ONNX Runtime](https://www.nuget.org/packages/Microsoft.ML.OnnxRuntime/1.24.4/License)

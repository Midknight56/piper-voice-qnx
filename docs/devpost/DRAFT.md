# Piper Speech Service

Turn text into local speech and let urgent alerts cut in while routine messages are playing.
<!-- 92 characters -->

## Judging criteria at a glance

**Technological Implementation**. All 2,100 accepted alerts in the load test had an end record. [Check it](../../tests/target/t8-after.txt)

**Design**. Urgent alerts have their own queue. A saved alert cut in at the next sound block on all 1,000 attempts. The test also played a saved alert with the engine stopped. [Check it](../../tests/target/t7-after.txt)

**Potential Impact**. The user is a machine operator at a control console who must hear an urgent alert while watching the machine, not the screen. US workplace rules ask that an alarm give warning for emergency action and be perceived above the noise ([29 CFR 1910.165](https://www.osha.gov/laws-regs/regulations/standardnumber/1910/1910.165), [quote](../../evidence/sources.md)). Our target: an urgent alert starts sounding within 100 ms of the request. On QEMU test machines with the shipped sound driver, all 6,000 tested alerts cut into routine speech. Median times ranged from 35.800 to 36.607 ms and the 99th percentiles from 42.795 to 55.469 ms. The highest times were 49.718 ms with the mixer on and 65.582 ms with it off ([alert timing](../../evidence/10-T.md)). In the United States, power plant operators, distributors and dispatchers alone held about 43,700 jobs in 2025. Those in control rooms sit or stand at a control station and must take action if problems arise ([BLS](https://www.bls.gov/ooh/production/power-plant-operators-distributors-and-dispatchers.htm), [quote](../../evidence/sources.md)). An English word check matched 46 of 50 recorded sentences word for word in the newest whole run. [Check it](../../evidence/gate-20261203-1655/T6b.txt)

**Innovation & AI Creativity**. Piper makes speech on demand while the service keeps known alerts ready to play. In quiet runs, the lowest score for how closely the captured sound matched the direct file was 0.995391. [Check it](../../tests/target/t6-pcm-status.txt)

## In short

People who monitor equipment can miss messages when their eyes are busy. Apps send text to the service and hear it spoken locally. Urgent alerts can interrupt routine speech.

## What it does

Apps write routine text to `/dev/speech/say` and urgent text to `/dev/speech/alert` on QNX 8.0. [Project README](../../README.md)

The 38 second film is in the repository: [watch it](../../evidence/10-film-final/piper-speech.mp4), with its [captions](../../evidence/10-film-final/captions.srt).

A console operator's shift, as the demo runs it: the control app writes "Pressure check ready." to `/dev/speech/say`. Later, while a long routine inspection note is playing, the pressure alarm writes "Stop. Check the pressure." to `/dev/speech/alert`. The service stops the routine note, speaks the alert, and `/dev/speech/events` records routine stopped, alert started, alert finished and queue empty. The control app can read those events to log that the alarm was spoken in full. [Demo record](../../evidence/operator-demo/run.txt)

The service plays speech through a sound device or writes it to a file. Apps can read events to learn whether a request ended or was cut short. [Service code](../../src/service/qnx/qvoice.c) and [sound output](../../src/service/qnx/output.c)

## How it was built

The QNX resource manager makes the speech endpoints available as device files. The service uses QNX system logging in its log mode. [`src/service/qnx/qvoice.c`](../../src/service/qnx/qvoice.c)

The service and engine use QNX messages and pulses, which are short notifications. They pass sound blocks through memory both processes can read. [`src/service/qnx/service.c`](../../src/service/qnx/service.c) and [`src/engine/engine.c`](../../src/engine/engine.c)

The build uses qcc, the QNX C compiler driver. The sound test starts `io-snd`, the QNX sound service, with the Virtio driver for virtual machines. [`cmake/qnx-toolchain.cmake`](../../cmake/qnx-toolchain.cmake) and [`src/service/qnx/tests/sound.sh`](../../src/service/qnx/tests/sound.sh)

## Challenges

The eSpeak NG build needed a fallback to handle byte order. Piper also needed to shield its version fields from device macros, use the supplied language data path and write the actual length into WAV files. [Port record](../../PORTING.md)

Playback tests run in an x86_64 virtual machine. The ARM build was checked by compiling it. [ARM build record](../../evidence/build-after.txt)

On a busy shared host the playback queue can run empty. The service now keeps each block until playback confirms it and sends the unplayed blocks again, and 50 of 50 clips matched in four busy runs. Alerts can also be rejected when the queue is full or speech is unavailable. [Busy host runs](../../evidence/10-K/README.md) and [load test](../../tests/target/t8-after.txt)

## What we learned

Keeping known alerts ready to play lets them sound even when the engine stops. Load tests also need to count accepted alerts and rejected requests separately. [Alert test](../../tests/target/t7-after.txt) and [load test](../../tests/target/t8-after.txt)

## What is next

Piper merged our language data path and WAV size fixes on 3 Dec 2026. eSpeak NG merged our byte order fix on 5 Dec 2026 ([state](../../evidence/upstream-state.txt)). Make playback more reliable on a busy shared host. Run the service on ARM hardware and check speech there.

## Built with

- C
- C++
- QNX
- Piper
- eSpeak NG
- ONNX Runtime
- Virtio Sound

## Upstream project URL

https://github.com/OHF-Voice/piper1-gpl

## Pull request URL

https://github.com/espeak-ng/espeak-ng/pull/2728

https://github.com/OHF-Voice/piper1-gpl/pull/401

https://github.com/OHF-Voice/piper1-gpl/pull/402

## Codelab

[Make a QNX device speak](../../codelab/make-a-qnx-device-speak-and-make-sure-the-alarm-is-never-late/make-a-qnx-device-speak-and-make-sure-the-alarm-is-never-late.md)

Save speech to a file, check when an urgent alert cuts in, and play a saved alert with the speech engine stopped.

## Video guide

- 0 to 10 s. The service starts and says “Pressure check ready.”
- 10 to 22 s. An urgent alert interrupts routine speech.
- 22 to 31 s. A saved alert plays with the speech engine stopped.
- 31 to 38 s. An urgent alert goes first while routine speech waits in the queue.

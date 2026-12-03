# Piper Speech Service

The service accepts routine speech on `/dev/speech/say` and urgent speech on `/dev/speech/alert`. Applications use `/dev/speech/ctl` to set options or read state, and `/dev/speech/events` to follow requests. The service sends new text to the speech engine and keeps a verified bank of saved alerts ready to play.

## From text to sound

An application writes to a device file. The higher priority `qvoice` process owns those files, the two queues, the alert cache and the output. The lower priority `qvoice-engine` process runs Piper. It converts text to phonemes with eSpeak NG and produces speech with ONNX Runtime. Applications need no engine library.

| Device under `/dev/speech/` | Contract |
| --- | --- |
| `say` | One write accepts one normal sentence. Up to 32 sentences may wait. |
| `alert` | One write accepts an alert. Eight waiting places are reserved. Policy checks the caller at open. |
| `ctl` | Write one command per line. Read one state record from offset zero. |
| `events` | Open for reading before submitting. Each open gets its own stream of subsequent events. |

Send 1 to 512 bytes of UTF8 in a single write. A final LF is optional and does not count. Reject NUL, CR and embedded LF. Accept shell writes through a write only descriptor. An application that needs a receipt opens a separate read and write descriptor per sentence. Its first read returns the decimal request ID followed by LF. Further reads return end of file. IDs start at 1 and increase across both lanes. On overflow reject new work.

The control commands are `stop`, `voice NAME`, `rate N` and `volume N`. The service owner can also send `reload alerts`. Speed ranges from 50 to 200 percent. Volume ranges from 0 to 100 percent. Capture the settings at acceptance. Read the state as `idle=N say=N alert=N active=ID engine=N\n`. Counts exclude active speech. Zero means no active ID. Idle and engine availability are 0 or 1. Use a fresh read from offset zero to observe changes. Idle includes draining the last output block.

Each events reader keeps up to 64 records. Each read returns one complete ASCII line in the form `KIND ID REASON\n`, with decimal values from `qspeech.h`. Start, end, empty and engine down are the four kinds. An end records completion, interruption, cancellation or failure. Emit empty only on a transition to idle. On overflow drop the oldest record and report `EOVERFLOW` once before the next record. A short read buffer gives `EMSGSIZE` without consuming the record. Blocking reads wait for data. Nonblocking reads give `EAGAIN`.

The application interface in `include/qspeech.h` maps invalid input to `QS_INVALID`, a full queue to `QS_FULL`, denied access to `QS_DENIED`, and an absent service or engine to `QS_UNAVAILABLE`. A deadline gives `QS_TIMEOUT`, a lost event gives `QS_OVERFLOW`, and other device errors give `QS_IO`. The client never resubmits an ambiguous write.

## Engine connection

The engine opens the service name in `src/ipc/qvoice_msgs.h` and sends HELLO with its receive channel and voice rate. The service replies with a fresh session and a private shared memory name. Limit access to the service and engine identities. Reject a second live engine. Dispatch SYNTH to the engine from a worker so the device thread keeps serving alerts. The engine replies before synthesis. It publishes blocks as Piper returns samples. A lightweight notification called a pulse wakes the service.

The ring has eight slots of 256 signed 16 bit mono samples. The default rate is 22050 Hz. HELLO supplies the model rate. At a rate change, drain or cancel the old session, configure the output and establish a new ring. A block contains its request ID, sequence number and valid sample count. One process writes each index. Publish complete slots and release consumed slots using the memory ordering specified in the header. The numbers can wrap. A full ring makes the engine wait. Pulses can merge, so drain the ring by its indexes.

DONE or ERROR closes synthesis. DONE can arrive before the last block plays. The request ends after output drains. A separate heartbeat arrives every 500 ms. Disconnect or three missed heartbeats marks the engine down. Discard its session and emit the event. Fail active engine work once. Refuse uncached requests while the engine is absent. A launcher may restart it. A new session never reuses the old mapping.

## Thread priorities

All three levels use round robin scheduling (`SCHED_RR`). The sound output
thread has base priority 14 so it can select and write the next block first.
Service request threads have base priority 12 so they can accept alerts while
synthesis is busy. Engine request and synthesis threads have base priority 8.
Service receivers can inherit a sender's priority when a message arrives.
The engine request thread keeps priority 8 when the service sends work.
If a priority change is denied, the process logs the reason and keeps running.

## Alert output

Within a lane the oldest accepted sentence goes first. At each output block edge, pick an alert before a normal sentence. An active alert completes before another alert starts. Limit the output submitted ahead to the current block. When an alert interrupts normal speech, close the old ID as cut and discard its remaining blocks. Over the first 64 samples of the new block, mix a fading tail of the old speech with the alert, saturating to signed 16 bit range. Use silence for missing old samples. The alert begins in that block. A cache miss still needs the engine. Its first sound has no cached alert deadline.

Prepare known alert sentences at install or startup. One bank holds up to 32 entries for the configured alert voice and speed. The key is exact sentence text. The loader verifies SHA256 over each complete WAV file, checks its mono PCM format and sample rate, then keeps verified sound ready in service memory. Known alerts always use that bank, including when normal speech uses a different voice or speed. Apply the request volume at output. Keep the last verified bank if a replacement is incomplete. The core owns the index. The service owns the sound and the lifetime of each bank.

Start `qvoice --pcm DEVICE` for sound through the QNX audio interface or `qvoice --wav PATH` for a WAV file. The file contains mono samples and its header is updated as blocks are written. The engine can stop while the service continues to play verified alerts.

## Build choices

Build the engine on the guest first. eSpeak NG runs a native program to produce language data. The later cross build can reuse that data. Both build paths should use the packaged ONNX Runtime. Keep port changes general where the evidence permits. Keep queue, lane, cache and fade code in plain C so the host can test them with a fake engine. A boot image voice depends on a separate image check.

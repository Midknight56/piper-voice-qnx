# Speech service handoff

Build the service with the QNX kit from the project root in WSL.

```bash
source ~/qnx800/qnxsdp-env.sh
make build/qnx-x86_64/qvoice
```

Use `make build/qnx-aarch64/qvoice` for ARM.

Start `qvoice --wav /tmp/speech.wav` and then start the engine as the same user.
The file contains mono 16 bit samples at 22050 Hz. `--rate HZ` selects another
file rate if the engine uses that same rate. `--voice NAME` sets the default
voice. `--pcm DEVICE` selects a named audio device. Start `qvoice` with no
arguments for the T0 log check.

T5 uses the staged files in `build/engine-test/piper/`. It writes to `say`,
reads the receipt, checks `ctl` and `events`, and decodes the saved audio.

```bash
bash src/service/qnx/tests/file.sh "$VM"
bash src/service/qnx/tests/sound.sh "$VM"
```

T6 boots with the shared sound driver and records the guest audio to a file.
`QV_SOUND_DIR` sets the driver folder. The test records the file position
after each of its 50 speech requests reaches idle. It splits the recording
there and checks the spoken words in each clip. Exit 77 means the shared
driver files are missing.

The sound device chooses its minimum write period. The service joins samples
from engine blocks to fill that period. The device buffer controls when the
service can submit another period. On completion the service fills the last
partial period with silence and waits for the device to drain. On stop it
discards both the partial period and queued samples. The service normally
releases the device when the request ends. The direct mode on `hw:0,0` keeps
the device open between requests and uses 32 bit stereo samples. When a
saved alert cuts speech there, it can continue in the same period.

## Alerts

The service user can write to `/dev/speech/alert` and read a request ID with the
same rules as `say`. An alert can cut normal speech at the next output block.
An alert already playing runs before the next one starts. An exact match in
the bank plays from memory, even if the speech engine is down. Other alerts
need the engine. The saved sound keeps its original voice and speed. The
request sets its volume.

Set `QV_ALERT_BANK` to the bank file before starting `qvoice`. Each line has
the full WAV file SHA256 digest in hex, the WAV path, and the exact alert text.
Separate the three fields with tabs and end each line with LF. Relative WAV
paths start at the bank file's directory. The bank holds up to 32 entries and
8 MiB of WAV files. Use mono signed 16 bit PCM at 22050 Hz, or at the file
rate set by `--wav` and `--rate`. The service checks the entire bank before
using it. A configured bank requires the system `libcrypto.so.3`.

Write `reload alerts` and a final LF to `/dev/speech/ctl` as the service user.
Replace the manifest after its WAV files are ready. A bad replacement leaves
the current bank in use. Requests already accepted keep their saved sound.

```bash
bash tests/target/t7-alert.sh "$VM"
QV_T7_DIRECT=1 bash tests/target/t7-alert.sh "$VM"
```

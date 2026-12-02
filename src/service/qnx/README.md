# Speech service handoff

Build the service with the QNX kit from the project root in WSL.

```bash
source ~/qnx800/qnxsdp-env.sh
mkdir -p build/qnx-x86_64
qcc -Vgcc_ntox86_64 -D_QNX_SOURCE -std=c11 -Wall -Wextra -Werror \
    -Iinclude -Isrc/ipc -Isrc/service/core \
    src/service/qnx/{qvoice,service,output}.c src/service/core/*.c \
    -lslog2 -lasound -o build/qnx-x86_64/qvoice
```

The root build must add `service.c`, `output.c`, their headers, and `-lasound`.
Use `-Vgcc_ntoaarch64le` and `build/qnx-aarch64/qvoice` for ARM.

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
partial period with silence and waits for the device to drain. On stop or cut
it discards both the partial period and queued samples. The service releases
the device when the request ends.

## For 10 G

`playback` in `service.c` owns block selection. The call to `qv_lane_next` is
the boundary between engine blocks. Add cached alert selection there.
Keep the engine job alive after a cut so its later blocks can be discarded.
Use `qv_end_active_locked(QS_CUT)` for the cut and `qv_play_block_locked` for
the selected block. Save any samples needed for the fade before releasing its
ring slot.

`qv_admit_locked` currently requires an engine. Admit a verified cached alert
without the engine at that hook. `qv_emit_locked` delivers events to readers.
Use `speech.lock` for these calls. The end and block calls release it during
output and take it again before they return. Attach the protected alert
device alongside the other devices in `qvoice.c`.

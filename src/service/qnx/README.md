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
```

## For 10 G

`playback` in `service.c` owns block selection. The call to `qv_lane_next` is
the boundary after the last block drains. Add cached alert selection there.
Keep the engine job alive after a cut so its later blocks can be discarded.
Use `qv_end_active_locked(QS_CUT)` for the cut and `qv_play_block_locked` for
the selected block. Save any samples needed for the fade before releasing its
ring slot.

`qv_admit_locked` currently requires an engine. Admit a verified cached alert
without the engine at that hook. `qv_emit_locked` delivers events to readers.
Use `speech.lock` for these calls. `qv_play_block_locked` releases it during
output and takes it again before it returns. Attach the protected alert device
alongside the other devices in `qvoice.c`.

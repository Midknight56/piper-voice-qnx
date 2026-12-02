# Build and run

The foundation runs on the QNX 8.0 quick start image 0.5.0 for x86_64. It also builds the service for aarch64. Only x86_64 has a guest test.

## Build the service

Use Bash in Ubuntu 24.04 on WSL. Install QNX SDP 8.0 and the quick start image with QNX Software Center. The host needs Make and a C compiler. The QNX compiler variants are `gcc_ntox86_64` and `gcc_ntoaarch64le`. Run these commands from the checkout.

```bash
source ~/qnx800/qnxsdp-env.sh
./scripts/build.sh
make -C tests/host test
```

The service binaries go in `build/qnx-x86_64/` and `build/qnx-aarch64/`. The plain C test goes in `build/host/`. These files stay local.

## Run the full test

Follow [Run it](README.md#run-it) for the full test, the voice files and the word checker. The full test currently calls a separate Windows host check at `D:\Projects\qnx-hackathon\tools\is-gaming.ps1`. That check is supplied with the shared runner. The guest needs network access for packages and source files.

Set `QV_SOUND_DIR` to the shared sound folder on the host. Obtain `x86_64/sndrv-ctrl-virtio_snd.so` and `io_snd_virtio.conf` from the shared sound package. The test copies them into the guest and writes its playback capture to a file.

## Boot the judge image directly

Use QEMU with KVM access in WSL. The image folder must contain `ifs.bin` and the raw file `disk-qemu`. Ports 2222 and 8080 on the host must be free. The script uses a snapshot and opens no window.

```bash
./scripts/run-qemu.sh ~/qsti/qemu/output
```

In a second shell, copy the binary and start it. Use the stock image account when prompted. Leave the service running while checking it.

```bash
scp -P 2222 build/qnx-x86_64/qvoice qnxuser@127.0.0.1:/tmp/qvoice
ssh -t -p 2222 qnxuser@127.0.0.1 'chmod 755 /tmp/qvoice && sudo /tmp/qvoice'
```

In a third shell run `ssh -p 2222 qnxuser@127.0.0.1 'echo hello > /dev/speech/say'`. The service terminal should show `hello`. Press Ctrl+C in the service terminal. In the QEMU terminal press Ctrl+A then X to exit.

## Reproduce the port evidence

The fetch script checks out the original Piper tag `v1.8.0` in the ignored folder `upstream/piper1-gpl`. It prints the commit and accepts an existing clean checkout at that tag. The guest needs network access for packages and the eSpeak NG source pinned by Piper.

```bash
set -e
./scripts/fetch-upstream.sh
qvm up helper-lane2-1 >/dev/null
trap 'qvm down helper-lane2-1' EXIT
./scripts/build-native.sh helper-lane2-1 --unpatched || echo 'See evidence/before.txt'
./scripts/build-native.sh helper-lane2-1
```

Run this block in a child Bash shell so its exit closes the guest. Each build starts in a new guest folder. The script installs the build needs, transfers the source, runs CMake and copies the log back even when compilation stops. The patched run writes `evidence/native.txt`. The first error and the applied changes are recorded in `PORTING.md`. These commands build the library target. Speech output needs a voice and a later package.

## Test machines (qvm)

The tests start QNX test machines with `tools/qvm`, a script in this repo. It needs no root and no systemd: with
neither it runs QEMU in the background by itself, and it runs without KVM if KVM is missing. On Ubuntu 24.04 (or WSL)
install:

```bash
sudo apt install qemu-system-x86 qemu-utils sshpass python3-pil
```

Set `QVM_IMG` to the QNX quick start image's output folder (it holds `ifs.bin` and `disk-qemu`). The default is
`~/qsti/qemu/output`.

Allow `tools/qvm` to run after cloning. The command changes the local file permission and keeps the script bytes intact.

```bash
export QVM_IMG="$HOME/qsti/qemu/output"
chmod +x tools/qvm
tools/qvm up test-1
tools/qvm down test-1
```

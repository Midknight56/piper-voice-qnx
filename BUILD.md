# Build and run

The speech service runs on the QNX 8.0 quick start image 0.5.0 for x86_64. It also builds the service for aarch64. Only x86_64 has a guest test.

## Build the service

Use Bash in Ubuntu 24.04 on WSL. Install QNX SDP 8.0 and the quick start image with QNX Software Center. The host needs Make and a C compiler. The QNX compiler variants are `gcc_ntox86_64` and `gcc_ntoaarch64le`. Run these commands from the checkout.

```bash
source ~/qnx800/qnxsdp-env.sh
./scripts/build.sh
make -C tests/host test
```

The service binaries go in `build/qnx-x86_64/` and `build/qnx-aarch64/`. The plain C test goes in `build/host/`. These files stay local.

## Run the full test

Follow [Run it](README.md#run-it) for the full test, the voice files and the word checker. The guest needs network access for packages and source files.

Set `QV_SOUND_DIR` to the folder on the host that holds the built driver files. With the QNX kit sourced, one script builds them from the Virtio Sound Driver repository at the pinned commit `71e1f8b5d81c4798ebef5176dd166fb6fe9b2a12`, the driver the 3 Dec 2026 release test used. It stops if the files differ from the tested ones by checksum.

```bash
bash scripts/fetch-sound-driver.sh build/sound-driver
export QV_SOUND_DIR="$PWD/build/sound-driver"
```

Its check is `bash tests/host/test-fetch-sound-driver.sh`. Results in evidence/10-K were measured with the earlier commit `a42d7f78a230a43fbe0ce6e9efcf587e7c9cf096`. The test copies them into the guest and writes its playback capture to a file.

## Prepare the demo

Follow [Run it](README.md#run-it) through the image setup and the Joe voice download. [Build the service](#build-the-service). If you already ran the full test, use its files in `build/engine-test/piper`. Otherwise, fetch and build the Piper files in a separate Bash shell:

```bash
bash -e <<'SETUP'
vm=speech-demo-setup
bash scripts/fetch-upstream.sh
trap 'tools/qvm down "$vm"' EXIT
bash src/engine/tests/stream.sh "$vm" --native
SETUP
```

The guest needs network access for the speech runtime. Set `QV_TEST_SERVICE` and `QV_TEST_PIPER` if your built service or Piper folder is elsewhere. From the checkout run `bash scripts/demo.sh`.

### Run the same demo by hand

After setup, use an unused guest name. This stages the files, runs the same requests and reads their events in the guest, and copies the result back.

```bash
bash -e <<'MANUAL'
vm=speech-demo-manual
remote=/tmp/piper-demo
piper=${QV_TEST_PIPER:-build/engine-test/piper}
trap 'tools/qvm down "$vm"' EXIT
tools/qvm up "$vm"
tools/qvm ssh "$vm" "mkdir -p $remote/models"
tools/qvm put "$vm" "${QV_TEST_SERVICE:-build/qnx-x86_64/qvoice}" "$remote/qvoice"
tools/qvm put "$vm" "$piper/"{qvoice-engine,libpiper.so,espeak-ng-data.tgz} \
    film/guest.py src/service/qnx/tests/devices.py "$remote/"
tools/qvm put "$vm" "$piper/"en_US-joe-medium.onnx{,.json} "$remote/models/"
tools/qvm sudo "$vm" 'apk add onnxruntime=1.24.4-r0'
tools/qvm ssh "$vm" "cd $remote && chmod 755 qvoice qvoice-engine && tar xzf espeak-ng-data.tgz"
tools/qvm sudo "$vm" "cd $remote && python3 guest.py demo"
mkdir -p build/demo/manual
tools/qvm get "$vm" "$remote/speech.wav" build/demo/manual/
MANUAL
```

## Reproduce the port evidence

The fetch script checks out the original Piper tag `v1.8.0` in the ignored folder `upstream/piper1-gpl`. It prints the commit and accepts an existing clean checkout at that tag. The guest needs network access for packages and the eSpeak NG source pinned by Piper.

```bash
set -e
./scripts/fetch-upstream.sh
tools/qvm up piper-voice-qnx-g0-1 >/dev/null
trap 'tools/qvm down piper-voice-qnx-g0-1' EXIT
./scripts/build-native.sh piper-voice-qnx-g0-1 --unpatched || echo 'See evidence/before.txt'
./scripts/build-native.sh piper-voice-qnx-g0-1
```

Run this block in a child Bash shell so its exit closes the guest. Each build starts in a new guest folder. The script installs the build needs, transfers the source, runs CMake and copies the log back even when compilation stops. The patched run writes `evidence/native.txt`. The first error and the applied changes are recorded in `PORTING.md`. These commands build the library target. For speech output, follow [Prepare the demo](#prepare-the-demo).

## Test machines (qvm)

The tests start QNX test machines with `tools/qvm`, a script in this repo. It needs no root and no systemd: with
neither it runs QEMU in the background by itself, and it runs without KVM if KVM is missing. On Ubuntu 24.04 (or WSL)
install:

```bash
sudo apt install qemu-system-x86 qemu-utils sshpass python3-pil
```

Set `QVM_IMG` to the QNX quick start image's output folder (it holds `ifs.bin` and `disk-qemu`). The default is
`~/qsti/qemu/output`.

```bash
export QVM_IMG="$HOME/qsti/qemu/output"
tools/qvm up test-1
tools/qvm down test-1
```

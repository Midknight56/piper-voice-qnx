# Cross build Piper for QNX 8.0

Run from the project root in WSL Ubuntu 24.04. Use CMake 3.26 or newer, Ninja, and the QNX 8.0 development kit.

```bash
source ~/qnx800/qnxsdp-env.sh
./scripts/build-cross.sh
```

Each build starts in a fresh work directory. It fetches Piper `v1.8.0` using the project fetch script and applies the native fixes. Piper fetches its pinned eSpeak NG source. Both builds link eSpeak NG into the Piper library. Each target has its own `lib/libpiper.so` and `include/piper.h` in `build/cross/`. The `x86_64` folder also has `bin/piper_exe` for the Hello test.

## ONNX Runtime

The build downloads `onnxruntime` and `onnxruntime-dev` version `1.24.4-r0` for each target from the QNX 8.0.5 `extra` repository. It checks both SHA256 hashes and compiles Piper against the matching headers. The package files stay in the temporary work directory. [Package repository](https://repo.oss.qnx.com/8.0.5/extra/)

Piper opens `libonnxruntime.so.1` in its own library group. This keeps the package's C++ symbols separate from the kit's C++ symbols. Piper reaches ONNX Runtime through its C interface. [Library group reference](https://qnx.com/developers/docs/8.0/com.qnx.doc.neutrino.lib_ref/topic/d/dlopen.html)

| Target | Runtime installation |
| --- | --- |
| `x86_64` | Run `apk add onnxruntime=1.24.4-r0` on the guest. The package installs `/usr/lib/libonnxruntime.so.1` and pulls in its dependencies. The Hello test uses this route. |
| `aarch64` | Use the same command on a target configured for the `aarch64` packages from the QNX 8.0.5 repository. The build uses this architecture's package and checks the resulting Piper library type. |

## Hello test

Copy the `espeak-ng-data.tgz` and `hello.wav` files from the native build into one ignored fixture folder. Use the Joe voice and settings files named in the native port notes. The same language data archive can be extracted on either target and passed to Piper as its data directory. [Native port notes](../PORTING.md)

```bash
source ~/qnx800/qnxsdp-env.sh
bash cmake/test-cross.sh "$VM" \
    build/fixtures/voice/en_US-joe-medium.onnx build/fixtures/native
```

Set `VM` to your assigned guest name. The test builds both libraries and checks their file types. It starts a fresh `x86_64` guest and uses speaker 0, length scale 1, and zero for both noise settings. It compares every decoded sample with the native `hello.wav` and stops the guest. Use `bash cmake/test-cross.sh --build-only` for the library checks alone. Coverage for `aarch64` ends at the build and library check.

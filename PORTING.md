# Native port record

## Foundation library

The starting point was the original `OHF-Voice/piper1-gpl` tag `v1.8.0`, commit `639388b6317fc4731e91d53da42aea68fd4166ff`. Piper pins eSpeak NG at `212928b394a96e8fd2096616bfd54e17845c48f6`. The compiler messages below came from our own native x86_64 builds on the quick start image. Each row gives the line in the original source.

| Run and diagnostic | Source and line | Cause | Fix and result |
| --- | --- | --- | --- |
| Unchanged source. `platform not supported` in two compilation units | eSpeak NG `src/include/compat/endian.h:126`, included by `compiledata.c:44` and `compiledict.c:42` | The header selects byte conversion functions by platform. None of its existing branches matched. The compiler supplies byte order constants and swap functions. | `patches/espeak-01-byte-order.patch` adds a fallback using those compiler features. The next run built eSpeak NG and its language data. |
| After the first patch. `expected member name or ';' after declaration specifiers`, `expected ')'` and `a type specifier is required for all declarations` | Piper `libpiper/include/uni_algo.h:64287` and `:64320` | The compiler expanded the device number macro `major` inside two C++ version classes. Their accessors also use the name `minor`. | `patches/piper-02-version-macros.patch` saves both macros, hides them for the version section and restores them afterward. The library then linked. |

The build also printed an optional memory query diagnostic and a formatter warning. Configuration completed and generated the build files. The later Make errors propagated the compiler exit code.

| Saved log | Patches | Observed end |
| --- | ---: | --- |
| `evidence/before.txt` | 0 | First byte order diagnostic. Exit 2. |
| `evidence/after-byte-order.txt` | 1 | eSpeak NG built. First C++ member diagnostic. Exit 2. |
| `evidence/native.txt` | 2 | `Built target piper`. Exit 0. |

The foundation installed `onnxruntime-dev 1.24.4-r0` and built the shared library target. To replay just the middle result, use a checkout containing only the first patch in `patches/`.

## Native Hello check

The guest compiler is Clang 22.1.8 for x86_64. The package check confirmed that the guest ONNX Runtime package `1.24.4-r0` uses header API version 24. The voice review selected Joe. The test checks both voice file hashes before it runs. [Joe model card](https://huggingface.co/rhasspy/piper-voices/blob/670c4b326e8dfbdbbe6c14a9c5f56d4bb93dcd05/en/en_US/joe/medium/MODEL_CARD)

| Check | What the run showed | Change |
| --- | --- | --- |
| Foundation build and first smoke run | `piper_exe: No such file or directory`. Exit 127. [Saved output](patches/native-test/before.txt) | Build `piper_exe` along with its required library. |
| Upstream executable built on the same guest | Piper tried to resolve `/proc/self/exe` before using the explicit language data path. Exit 1. [Saved output](patches/native-test/before-cli.txt) | `patches/piper-03-executable-path.patch` fixes `libpiper/src/main/main.cpp:63`. Piper uses the supplied data path directly. For lookup beside the executable, it reads `/proc/self/exefile` on QNX. |
| Executable with the path fix | Piper wrote audio. The WAV size field was 2147479588 and the file held 84004 bytes after the first eight. Exit 1. [Saved output](patches/native-test/before-wav.txt) | `patches/piper-04-wav-file-length.patch` changes `libpiper/src/main/utils/wav_headers.cpp:11`, `wavfile.cpp:5`, and the file output calls in `process.cpp:63` and `:86`. The file writer records the actual sizes. It reports synthesis and write errors. Standard output retains the stream header. |

The clean build and smoke check both exited 0. The Joe voice produced 20,992 samples in a mono WAV at 22,050 samples per second. The check read the file sizes and sample data and found a peak of 0.447023. [Saved output](patches/native-test/after.txt)

Directory output with the exported language data beside Piper produced an identical file. Standard output produced identical samples with the stream header. Piper rejected an invalid output path.

The [speech readback check](tests/target/t6-after.txt) verifies the words in the audio. The [full test](BUILD.md#run-the-full-test) includes the native Hello check.

## Repeat the check

Run from the checkout in WSL. Set `VM` to a machine name assigned to you. The voice revision is fixed. The build log and WAV stay in local files.

```bash
(
    set -euo pipefail
    VM=piper-voice-qnx-g5-1
    source ~/qnx800/qnxsdp-env.sh
    work=$(mktemp -d)
    voice=en_US-joe-medium.onnx
    base=https://huggingface.co/rhasspy/piper-voices/resolve/670c4b326e8dfbdbbe6c14a9c5f56d4bb93dcd05/en/en_US/joe/medium
    curl -fsSL --retry 2 "$base/$voice" -o "$work/$voice"
    curl -fsSL --retry 2 "$base/$voice.json" -o "$work/$voice.json"
    trap 'qvm down "$VM"' EXIT
    qvm up "$VM" >/dev/null
    PIPER_NATIVE_LOG="$work/build.log" ./scripts/build-native.sh "$VM" | tee "$work/build-summary.txt"
    remote=$(sed -n 's/^Guest work directory: //p' "$work/build-summary.txt")
    bash patches/native-test/t2-smoke.sh "$VM" "$remote" "$work/$voice" "$work"
    printf 'Hello WAV: %s\n' "$work/hello.wav"
)
```

## Language data for Piper

The guest build places the data at `$remote/build/espeak_ng-install/share/espeak-ng-data`. The build script copies a compressed archive to `build/native/$VM/espeak-ng-data.tgz` before the guest shuts down. Extract it into the target share directory. Pass the resulting `espeak-ng-data` directory to Piper as its data path.

```bash
mkdir -p build/native/share
tar -xzf "build/native/$VM/espeak-ng-data.tgz" -C build/native/share
```

The archive has one root named `espeak-ng-data`. It contains `phontab`, `phonindex`, `phondata`, `en_dict` and `lang/gmw/en-US`. Keep the whole tree. The Hello fixture uses speaker 0, length scale 1 and both noise settings set to 0 so the native and cross builds can use the same input.

## Cross build

`scripts/build-cross.sh` builds `libpiper.so` for x86_64 and aarch64 with qcc (`cmake/qnx-toolchain.cmake`). One more
source patch, `cmake/onnxruntime-group.patch`, makes Piper load ONNX Runtime with `dlopen` and `RTLD_GROUP` and keep it
loaded while Piper holds its objects. On a fresh x86_64 guest the cross built Hello matched the native `hello.wav`
sample for sample (20,992 of 20,992). The aarch64 library passed the build and file type check. See `cmake/README.md`.

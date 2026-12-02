# Speech readback for 10 F

Run this command in WSL after you copy the captured WAV from the guest. Pass the exact phrase you sent to Piper.

```bash
bash tests/target/listen.sh path/to/captured.wav 'The weather is sunny today'
```

Exit `0` means the words match. Exit `1` means silence or a mismatch. Exit `2` means the check could not read the file or run the recognizer. The check ignores case, punctuation and spacing. Use words that the recognizer writes as expected. For example, it may write numbers as digits.

## Set up the local recognizer

Use Python 3 and SoX. The recognizer uses the English `base.en` model. Run from the project root. The download is about 142 MiB. All generated files stay under `build/`. For an existing installation, set `WHISPER_CLI` and `WHISPER_MODEL` to its executable and model paths.

```bash
mkdir -p build/listen
git clone --depth 1 --branch v1.8.3 https://github.com/ggml-org/whisper.cpp.git build/listen/whisper.cpp
test "$(git -C build/listen/whisper.cpp rev-parse HEAD)" = 2eeeba56e9edd762b4b38467bab96c2517163158
cmake -S build/listen/whisper.cpp -B build/listen/whisper.cpp/build \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF -DGGML_NATIVE=OFF
cmake --build build/listen/whisper.cpp/build --target whisper-cli --parallel 2
curl -fsSL https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin \
    -o build/listen/ggml-base.en.bin
printf '%s  %s\n' 137c40403d78fd54d454da0f9bd998f78703390c build/listen/ggml-base.en.bin | sha1sum -c
```

## Check the known files

| File | Source | Expected words |
| --- | --- | --- |
| `hello.wav` | Native Piper T2 with `en_US-joe-medium` | `Hello` |
| `unrelated.wav` | Native Piper with the same voice and settings | `The weather is sunny today.` |
| `silence.wav` | Created by `listen-test.sh` | None |

Use the T2 command in `PORTING.md` to make `hello.wav`. Repeat that Piper command in the same guest folder with `printf '%s\n' 'The weather is sunny today.'` as input and `--output_file unrelated.wav`. Copy both files into `build/listen/` and run the check below.

```bash
bash tests/target/listen-test.sh build/listen
```

## Upstream native tests for 10 I

Run `./scripts/run-upstream-tests.sh "$VM"` on a running guest. It builds native Piper with `PIPER_BUILD_TESTS=ON` for the test step. Pass the guest build directory as the second argument to reuse a native build from 10 A. If supplied, `PIPER_TEST_MODEL` points at a local copy of the pinned Joe voice. Keep its settings file beside it.

The test build uses the approved Joe voice in place of Lessac. A copy of Joe's settings uses the defaults expected by the upstream English case. The original Joe settings are used for the readback recordings. The Ukrainian and Mandarin voices come from the same fixed revision as Joe. Four cases need Mandarin dictionaries that Piper v1.8.0 fetches from a branch without a fixed revision. The runner lists each of these as skipped. [Lessac source data terms](https://www.cstr.ed.ac.uk/projects/blizzard/2013/lessac_blizzard2013/license.html)

The runner prints one result per case. It saves the build log and test report under `build/upstream-tests/`.

## Second model (lead, 2 Dec 2026)

`listen.sh` hears a clip again with `ggml-small.en.bin` only when base.en mishears. Both must miss for a mismatch.
Fetch it once (SHA-256 checked against the Hugging Face file list on 2 Dec 2026):

```bash
curl -fsSL https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin \
    -o build/listen/ggml-small.en.bin
printf '%s  %s\n' c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d build/listen/ggml-small.en.bin | sha256sum -c
```

Why: in the lead's T6 rerun base.en missed 2 of 50 clips. small.en fixed "landed coined the fence". Both whisper.cpp
models heard "jumps" as "jumped" in one fox clip that has no gap during the speech (gaps only at its ends, like the
passing clips). Checks run: wrong text fails, silence fails, no second model keeps the old result.

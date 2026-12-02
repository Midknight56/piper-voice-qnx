# Speech service handoff

The lane lead stages these files under `_shared/speech/` after the gate
passes. Keep all built files and voice data outside Git.

| Source | Destination under speech |
| --- | --- |
| `build/qnx-x86_64/qvoice`, `speechctl`, `libqspeech.a` | `x86_64/` |
| `build/qnx-x86_64/qvoice-engine` | `x86_64/` |
| `build/cross/x86_64/lib/libpiper.so` | `x86_64/` |
| `build/qnx-aarch64/qvoice`, `speechctl`, `libqspeech.a` | `aarch64/` |
| `build/qnx-aarch64/qvoice-engine` | `aarch64/` |
| `build/cross/aarch64/lib/libpiper.so` | `aarch64/` |
| `include/qspeech.h` | `include/qspeech.h` |
| `conf/run-qvoice.sh` and `conf/qvoice.conf` | `conf/` |
| `src/tools/qvoice-model` | `tools/qvoice-model` |
| `build/engine-test/piper/espeak-ng-data.tgz` | `data/espeak-ng-data.tgz` |
| `build/engine-test/piper/en_US-joe-medium.onnx`, its settings, and its model card | `models/` |
| `LICENSE` and both `*-COPYING` files in `build/speech-handoff/` | `licenses/` |
| Gate receipts and `build/speech-handoff/SHA256SUMS` | `checks/` |

Build the engine for each target with `src/engine/build.sh` and the matching
Piper library and runtime package. The engine build takes the library folder
and the folder that holds the installed ONNX Runtime library. The runtime
version is `1.24.4-r0`. Include the runtime version and the Joe voice
revision `670c4b326e8dfbdbbe6c14a9c5f56d4bb93dcd05` with the checksums.
See `PORTING.md` for the Piper and language data revisions.

Set up both word check models as described in `tests/target/listen-handoff.md`.
From the checkout in WSL, set `VM` to your test machine name and run
`bash scripts/gate.sh "$VM"`. The gate prints a command for each check and
stores the receipts under `build/gate/`. The T6 receipt includes the scores
for twenty clean audio pairs and twenty pairs with the wrong sentence.

On the target, install that runtime. Copy the matching executables and
library, unpack the language data, and keep the model and settings together
in `models/`. See `conf/README.md` for the launch command. First use file
output and run `speechctl say` and `speechctl wait`. Check that the output
file contains the spoken words. The guest gate exercises x86_64. Label the
ARM bundle as build checked until someone runs it on that target.

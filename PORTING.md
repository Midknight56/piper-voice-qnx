# Native port record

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

The guest installed `onnxruntime-dev 1.24.4-r0`. No runtime patch was needed for this library build. The command built the shared library target only. Loading a voice and writing Hello to a WAV file remains the acceptance test for 10-A. See `BUILD.md` to reproduce each build. To replay just the middle result, use a checkout containing only the first patch in `patches/`.

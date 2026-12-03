# Use the supplied language data path before looking up Piper

## Description

Piper resolves `/proc/self/exe` before using a path supplied by the caller. On QNX that lookup exits with an error even when `--espeak_data` points to valid data. Use the supplied path directly. If the caller leaves it out, read `/proc/self/exefile` on QNX to find the data beside the executable.

## Tests

The native Piper v1.8.0 check first reproduced the lookup error with `--espeak_data`. The patched build spoke “Hello” using the explicit path. It also produced the same file with the language data beside the executable. [Before](../../../patches/native-test/before-cli.txt), [after](../../../patches/native-test/after.txt), [port record](../../../PORTING.md#native-hello-check).

## Target

[Piper](https://github.com/OHF-Voice/piper1-gpl), branch [`main`](https://github.com/OHF-Voice/piper1-gpl/tree/main). The saved tests used the v1.8.0 tag.

# Write the actual size in WAV files

## Description

Piper writes the same header for both WAV files and streams. In a saved file, that header claims more data than the file holds. Count the sample bytes and update the header once the file is complete. Keep the open length header for standard output. Report synthesis and write errors to the caller.

## Tests

The native Piper v1.8.0 check found that the header size and file size disagreed before the patch. Afterward, the “Hello” file passed checks for the header lengths and sample data. Directory output produced the same file. Standard output produced the same samples with the stream header. Piper rejected an invalid output path. [Before](../../../patches/native-test/before-wav.txt), [after](../../../patches/native-test/after.txt), [port record](../../../PORTING.md#native-hello-check).

## Target

[Piper](https://github.com/OHF-Voice/piper1-gpl), branch [`main`](https://github.com/OHF-Voice/piper1-gpl/tree/main). The saved tests used the v1.8.0 tag.

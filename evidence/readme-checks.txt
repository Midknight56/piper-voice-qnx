README check

Before
AssertionError: README still has template placeholders
Exit 1.

After
PASS README title, criteria, proof links and required sections.
Exit 0.
All four Bash blocks passed the syntax check.

Fresh clone setup

The test used main at 66ea8e2 and Ubuntu 24.04 on WSL.
The package install command completed. All listed packages were present.
Both quick start image files were present.
Both Joe voice files matched the expected checksums.
The word checker source matched the expected commit. The build completed.
The base.en and small.en models matched the expected checksums.

The first full test reached the host checks and hit this error when it
tried to start a test machine:

tools/qvm: Permission denied

The file was checked out without execute permission. The retry used
chmod +x tools/qvm in the clone. The file contents stayed the same.

The speech file check then reported a missing ggml-base.en.bin.
Its readback uses base.en, while the recording word check uses small.en.
The run steps now fetch and check both files.

Full test after setting execute permission

T0 through T4, T6b and T7 through T9 passed. T5 stopped at the missing
base.en model. At 9 active guests, T6a matched 49 of 50 clips.
T6b found 2 wrong words in 300. It matched 48 of 50 sentences word for word.
T7 cut in 1000 times and played a saved alert with the engine stopped.
T8 counted 10000 attempts, 2100 accepted alerts with end records and
100 speech engine restarts. The test completed without a hang.

Speech file checks after fetching base.en

The device, control and event checks passed on both takes. In the first
take, both English models read quick as quit. The next take had a different
file checksum. The default word check matched the full expected sentence.
PASS T5 speech file through say, control and events.

Playback capture retry

The Ubuntu package run had 5 active guests at boot. T6a matched 49 of
50 clips. Both channels of clip 50 missed the match cutoff. The lowest
match score was 0.972337. The service trace check covered all 50 clips
and recorded 16 playback underrun snapshots.

The retry with local QEMU 10.1.2 had 6 guests at boot. T6a matched 48 of
50 clips. The lowest match score was 0.905122.

Ten of eleven test rows passed across the fresh clone runs. The playback
capture check still needs review. All test machines from these runs stopped.

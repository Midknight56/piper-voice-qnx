# Saved alerts with both CPUs full: method and limits

Written before the measurement. Results go in `result.txt` beside this file, and every run is counted.

## The question

The release build gives its thread roles fixed priorities: sound output 14, service requests and engine messages 12, engine requests and synthesis 8. Does a saved alert still start on the next sound block when busy engine threads fill both CPUs of the test machine? And what happens with the same load when every role runs at priority 10?

This compares two settings of this service on QNX, and nothing else.

## Why a new run

The earlier busy run kept 1 of the 2 CPUs busy. Both settings started all 1,000 saved alerts on the next block (`tests/target/t7-busy-before.txt`, `tests/target/t7-busy-after.txt`). So that run cannot show whether the priorities matter.

## Set-up

- The existing alert check, `tests/target/t7-alert.sh`, with the busy engine (`QV_T7_BUSY=1`).
- A new switch, `QV_T7_SPIN_CPUS=2`, starts a second spinning engine thread at the engine synthesis priority. Both CPUs of the test machine then stay busy. The switch is off by default, so the gate does not change.
- Sound goes to a file. A block is 256 samples.
- The pass rule is the one the check already uses: the alert's first sample is at the start of the next block after the request.

## Conditions, 100 saved alerts each, in this order

1. Release build, both CPUs busy.
2. Build with `QV_TEST_NO_PRIORITIES` (every role at priority 10), both CPUs busy.

## What is reported

For each condition: how many of the 100 alerts started on the next block, and the priorities the check read. The number of active test machines on the PC at the start and end goes beside the result. Whatever the result, it goes in the evidence and the film. If the equal setting also passes, we say so and claim no failure.

## Limits

- One QEMU test machine with 2 CPUs on a busy PC. It is not real hardware.
- The load is our own spinning engine threads, not real speech synthesis.
- The run holds the shared timing lock (`flock /tmp/qnx-timing.lock`) only for the measured step. It waits outside the lock until 10 or fewer machines are active, takes the lock, checks again at once, and lets the lock go if the count rose. A failed, empty or slow machine list counts as no room.
- Each condition runs once. A failed or partial run is recorded and counted, not hidden.

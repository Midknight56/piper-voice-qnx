# Saved alerts to the sound device with both CPUs busy: method and pass rule

Written before the code change and before any run. Results go in `result.txt` beside this file, and every run is counted.

## The question

The release build gives its thread roles fixed priorities: sound output 14, service requests and engine messages 12, engine requests and synthesis 8. With busy engine threads filling both CPUs of the test machine, how long does a saved alert take from the request to its first sound, under these priorities and with every role at priority 10?

This compares two settings of this service on QNX, and nothing else. The times are our service on a QEMU test machine. They are not a timing of QNX.

## Why this run and not the earlier busy check

The earlier busy check used 1 CPU and wrote sound to a file. A file has no clock, so it checks where an alert lands, not when it is heard (see `../10-film-priority/METHOD.md`, "Not run"). This run sends sound to the sound device and clocks each alert.

## Set-up

- The alert check `tests/target/t7-alert.sh` with sound device output and the existing clock (`QV_T7_DIRECT=1 QV_T7_MEASURE=1`). The host clock `tests/target/t7-measure.py` times each alert from its request to its first sample in the host capture, as in `../10-K/alerts.md`.
- The busy test engine (`QV_T7_BUSY=1`) with 4 extra spinning engine threads (`QV_T7_SPIN_THREADS=4`) at the engine synthesis priority. They never block. 2 of them fill both CPUs; the other 2 keep more threads waiting at that priority.
- The test machine has 2 CPUs (`QV_T7_CPUS=2`).
- The new switches are off by default. With them unset, the check builds and prints exactly what it does today.
- The engine measures the load itself: the CPU time of the spinning threads divided by the wall time since they started. 2.0 means both CPUs were busy the whole time.
- After the timed alerts the check stops. The other T7 checks (uncached alert, stopped engine, rate change, saved alert parts) belong to the gate and do not run here.

## Conditions, 100 saved alerts each, in this order

1. Release build (priorities set).
2. Build with `QV_TEST_NO_PRIORITIES` (every role at priority 10).

## Pass rule and what is reported

- An alert passes when its first sound comes within 100 ms of its request, the target in the README.
- For each condition: alerts within 100 ms out of 100, the median, the 99th percentile and the slowest time, the largest clock uncertainty, the load figure, and the priorities the check read.
- Load: we call both CPUs busy only if the load figure is 1.8 or more. If it is lower, we say so beside the result.
- The number of active test machines on the PC at the start and end goes beside each result.
- Whatever it shows is reported. If both settings pass, we say there is no difference.

## Limits

- One QEMU test machine with 2 CPUs on a busy PC. It is not real hardware.
- The load is our own spinning engine threads, not real speech synthesis.
- The clock includes the host sound capture, so a time is an upper bound on when the guest started the sound.
- Each timed run holds the shared timing lock (`flock /tmp/qnx-timing.lock`) once, for that run only. It waits outside the lock until 10 or fewer machines are active, takes the lock, checks again at once, and lets the lock go if the count rose. A failed, empty or slow machine list counts as no room. Building and booting happen outside the lock.
- Each condition runs once. A failed or partial run is recorded and counted, not hidden. Machine names are piper-voice-qnx-g7x only.

## Change before any run

The alert check builds its test engine and boots its machine inside the same script that times the alerts, so the lock cannot leave them out. Each timed run therefore holds the lock from the build to the end of its 100 alerts, one hold per run. The service binaries are built before the lock is taken. The release service gives its roles fixed priorities; the other is built from the same source with `-DQV_TEST_NO_PRIORITIES`.

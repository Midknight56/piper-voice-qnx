# Alert request to first captured sample

The time starts before the request write and ends when the first alert sample
is readable in the capture. The capture writer exposes each batch of samples
as it writes. Each request records a clock interval so the reader can bound
when the write began.

All three direct captures with the software mixer used sound source
a42d7f78a230a43fbe0ce6e9efcf587e7c9cf096.
All numbers on this page use that earlier driver. See the
[shipped driver timing](../10-T.md) for the current measurements.

| Build | Guests at boot | Alert cuts | Median ms | 99th percentile ms | Highest ms | Largest observation half range ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Baseline | 8 | 1000 of 1000 | 40.810 | 45.643 | 134.530 | 22.106 |
| Fixed | 8 | 1000 of 1000 | 40.893 | 45.603 | 80.535 | 10.060 |
| Explicit priorities | 10 | 1000 of 1000 | 41.087 | 53.875 | 67.733 | 13.357 |

The explicit priorities row is from the [saved run](priorities-mix.txt).
All three builds started the alert on the next speech block in all 1000
attempts. All produced audio after a rate change. All 24 saved alert parts
appeared in order in both channels with the engine stopped.

The busy engine check used file output on one guest CPU. All 1000 alerts
started on the next block with the priority calls enabled and disabled.
The disabled build used priority 10 for all five thread roles and failed
the priority check. See the [disabled run](../../tests/target/t7-busy-before.txt)
and the [enabled run](../../tests/target/t7-busy-after.txt).

## 504 frame speech buffer

This capture used a test copy of the sound settings with the software mixer
disabled. It used the same sound source as the mixed captures.

| Build | Guests at boot | Alert cuts | Median ms | 99th percentile ms | Highest ms | Largest observation half range ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Baseline | 13 | 1000 of 1000 | 62.197 | 84.861 | 271.904 | 48.321 |
| Fixed | 14 | 1000 of 1000 | 62.163 | 94.464 | 174.428 | 89.278 |

Both short alert cut and rate change checks passed. The saved alert
capture was short on both builds. Part 24 contained 112 of 512 expected
samples in the baseline capture and 118 of 512 in the fixed capture.
The fixed run had one more guest. The load difference and the observation
ranges limit comparison of the high timing percentiles.

A short probe on the fixed build used 14 guests. The 250 ms wait with the
service still open did not restore the tail. The saved alert had 6656
source frames. The service submitted 6678 frames including 22 frames of
padding. Its period was 126 frames and its buffer was 504 frames.

| Saved alert probe | Submitted periods | Returned periods | Completion errors |
| --- | ---: | ---: | ---: |
| Before request | 12 | 12 | 0 |
| After completion | 65 | 65 | 0 |
| Change | 53 | 53 | 0 |

The probe captured 105 of 512 expected samples in part 24. All 53 expected
periods had reached the driver and been returned. The remaining question
is where the tail went between the returned periods and the capture file.

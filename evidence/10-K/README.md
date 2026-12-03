# Speech recovery and alert capture

3 December 2026

The service keeps a copy of frames until the playback position confirms them.
After an underrun it sends the unplayed frames again in order. Free space
and delay can both report an empty queue while frames still wait to play.

The mixed direct alert stream reported 1762 after 1412 frames were written.
The discrepancy appeared at completion and during a longer alert. The direct
alert path accepts an advance of up to one period beyond its writes. Routine
speech still requires the position to be within its writes. Host tests cover
both alert cases.

| Speech capture | Guests at boot | Clips matched | Lowest correlation |
| --- | ---: | ---: | ---: |
| Baseline | 8 | 49 of 50 | 0.642588 |
| Fixed run 1 | 10 | 50 of 50 | 0.995391 |
| Fixed run 2 | 11 | 50 of 50 | 0.991229 |
| Fixed run 3 | 9 | 50 of 50 | 0.995391 |
| Fixed run 4 | 10 | 50 of 50 | 0.995391 |

The first fixed run checked playback counts for all 50 clips and captured
six underrun snapshots. Those snapshots needed no replay. Both target builds
passed.

The shared sound source changed to a42d7f78a230a43fbe0ce6e9efcf587e7c9cf096.
In run 2 the driver counts agreed for all 50 clips and reported zero
completion errors. For clip 3 the service wrote 362 periods, including 20
replays. The driver submitted 342 periods. This matched the rounded
reference length.

Run 3 also agreed for all 50 clips. Clip 20 included two periods of
silence to restart playback after recovery. Its 336 submitted periods
were 334 periods of rounded reference audio plus those two.

Runs 2 through 4 cover 150 clips with driver counters. All counts agree
and there are zero completion errors. The service resent 33 periods in
these three runs.

The direct alert checks passed with the software mixer. All 1000 alerts
started on the next speech block with eight guests in both builds.
T4, T5, T7 and T8 passed on the final build.

The 504 frame buffer also passed all 1000 short alert cuts on each build.
Its longer saved alert capture ended early on both builds. The fixed
build probe accounted for all 53 periods at the driver with zero
completion errors. The capture tail is still being traced in the sound driver.

[Baseline evidence](baseline.txt)

[First fixed capture positions](speech-positions-first.txt)

[Second fixed capture positions and driver counts](speech-run-2.txt)

[Third fixed capture positions and driver counts](speech-run-3.txt)

[Fourth fixed capture positions and driver counts](speech-run-4.txt)

[Alert timings and capture results](alerts.md)

[Final build and regression checks](checks.txt)

[Host evidence](host.txt)

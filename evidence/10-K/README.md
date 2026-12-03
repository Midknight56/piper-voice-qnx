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

The first fixed run checked playback counts for all 50 clips and captured
six underrun snapshots. Those snapshots needed no replay. Both target builds
passed.

The shared sound source changed to a42d7f78a230a43fbe0ce6e9efcf587e7c9cf096.
In run 2 the driver counts agreed for all 50 clips and reported zero
completion errors. For clip 3 the service wrote 362 periods, including 20
replays. The driver submitted 342 periods. This matched the rounded
reference length.

The remaining speech runs, the final direct alert comparison and the
final build checks are pending.

[Baseline evidence](baseline.txt)

[First fixed capture positions](speech-positions-first.txt)

[Second fixed capture positions and driver counts](speech-run-2.txt)

[Host evidence](host.txt)

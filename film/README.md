# Piper Speech Service film

The film runs for 38 seconds. All four scenes show one live terminal on a fresh QNX guest. The original device recording supplies the speech. There is no narrator.

| Scene | Film time | What is captured | Guest command | Caption |
| --- | --- | --- | --- | --- |
| Opening | 0 to 10 s | The real prompt and guest version. See `echo "Pressure check ready." > /dev/speech/say`, the request ID and timed event lines. | `uname -a` once, then `./show opening` | The speech service starts and speaks on the guest. |
| Interruption | 10 to 22 s | A routine request is followed by `echo "Stop. Check the pressure." > /dev/speech/alert`. The strip shows the captured sound around the cut. Lines mark the routine stop and the alert start. | `./show interrupt` | An urgent alert interrupts routine speech. |
| Saved alert | 22 to 31 s | See the engine stop event, then the command and receipt for the saved alert. Hear the alert with the engine stopped. The engine restarts once the alert has finished. | `./show saved` | The saved alert plays with the speech engine stopped. |
| Queue order | 31 to 38 s | A second routine request waits in the queue while the first speaks. The alert cuts in and plays before the waiting request. The events show the request IDs and their order. This is queue order between requests, not thread priorities or CPU time. | `./show priority` | The alert goes first while routine speech waits. |

The recorder stages the sound driver and uses the voice engine to make the saved alert before filming. It stops both speech processes after that step. The opening starts a new service and engine on the same fresh guest. The film prints the shell command before making the same write. It reads the receipt from that same open file. Each line from `/dev/speech/events` includes the time it was read in milliseconds from the start of the scene, the raw record and a short label.

The film is 1920 by 1080. The terminal sits on the left. The right side shows the last sentence sent, set large like a quote, and the request queue as a timeline in the order the requests began to speak. Both are read only from the scene's own terminal lines: the commands, the request IDs and the event lines. The colours live in one `THEME` table in `film/render.py`.

The recorder saves the terminal text with its original order and timing. It captures sound to a private WAV file with no window and no speaker output. The renderer takes the sound for each scene from the recorded WAV. It lines up the first audible samples with the recorded speech start. The strip uses that same sound. It places the marks using the elapsed time between the routine start and the two events at the cut. The interruption stays in one piece.

## Record after the quiet window

Use the WSL setup in [Build and run](../BUILD.md). Use the built service at `build/qnx-x86_64/qvoice` or set `QV_TEST_SERVICE` to a copy. Use the voice and engine files from the gate setup in [Run it](../README.md#run-it). They live in `build/engine-test/piper` by default. Set `QV_TEST_PIPER` to an existing folder if they live elsewhere. The folder needs `qvoice-engine`, `libpiper.so`, `espeak-ng-data.tgz` and both Joe voice files. Set `QV_SOUND_DIR` to the built sound driver folder if it is outside the shared setup. Set these paths in the shell used for recording.

The host needs Python with Pillow, DejaVu fonts, FFmpeg and FFprobe. Use a new take folder from the project directory in PowerShell. Wait for the lead to end the quiet window before running the record command.

```powershell
wsl.exe -d Ubuntu-24.04 -- bash -lc 'mkdir -p build/film && bash film/make.sh record build/film/take1'
wsl.exe -d Ubuntu-24.04 -- bash -lc 'bash film/make.sh render build/film/take1'
wsl.exe -d Ubuntu-24.04 -- bash -lc 'bash film/make.sh check build/film/take1'
```

The take folder holds the original terminal capture and device WAV. The `film` folder inside it holds the MP4, captions, edited WAV and four stills. Keep the take if you need to render again. The check reads the source and checks the events in each scene, the clip length, the sound, the waveform, the captions and the stills. Review the rendered opening and listen to the cut before sharing the film.

The local test uses a made up terminal and sound. It needs no guest.

```powershell
wsl.exe -d Ubuntu-24.04 -- bash -lc 'bash film/make.sh test'
```

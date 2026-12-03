# Piper Speech Service film

The film runs for 38 seconds. The first 31 seconds show one live terminal on a fresh QNX guest. The original device recording supplies the speech. The final seven seconds show saved test results. There is no narrator.

| Scene | Film time | What is captured | Guest command | Caption |
| --- | --- | --- | --- | --- |
| Opening | 0 to 10 s | The real prompt and guest version. The service starts and says “Pressure check ready.” | `uname -a` once, then `./show opening` | The speech service starts and speaks on the guest. |
| Interruption | 10 to 22 s | Routine speech starts. It stops before the end of the sentence. Hear “Stop. Check the pressure.” | `./show interrupt` | An urgent alert interrupts routine speech. |
| Saved alert | 22 to 31 s | The engine stops. The service plays the saved alert. | `./show saved` | The saved alert plays with the speech engine stopped. |
| Results | 31 to 38 s | The table uses the saved [alert test](../tests/target/t7-after.txt) and [load test](../tests/target/t8-after.txt). | `bash film/make.sh render TAKE` | Results from the saved speech service tests. |

The recorder stages the sound driver and uses the voice engine to make the saved alert before filming. It stops both speech processes after that step. The opening starts a new service and engine on the same fresh guest. The live commands check real speech events before printing each result.

The recorder saves the terminal text with its original order and timing. It captures sound to a private WAV file with no window and no speaker output. The renderer takes the sound for each scene from the recorded WAV. It lines up the first audible samples with the recorded speech start. The interruption stays in one piece. The saved test table is separate from the live demonstration.

## Record after the quiet window

Use the WSL setup in [Build and run](../BUILD.md). Use the built service at `build/qnx-x86_64/qvoice` or set `QV_TEST_SERVICE` to a copy. Use the voice and engine files from the gate setup in [Run it](../README.md#run-it). They live in `build/engine-test/piper` by default. Set `QV_TEST_PIPER` to an existing folder if they live elsewhere. The folder needs `qvoice-engine`, `libpiper.so`, `espeak-ng-data.tgz` and both Joe voice files. Set `QV_SOUND_DIR` to the built sound driver folder if it is outside the shared setup. Set these paths in the shell used for recording.

The host needs Python with Pillow, DejaVu fonts, FFmpeg and FFprobe. Use a new take folder from the project directory in PowerShell. Wait for the lead to end the quiet window before running the record command.

```powershell
wsl.exe -d Ubuntu-24.04 -- bash -lc 'mkdir -p build/film && bash film/make.sh record build/film/take1'
wsl.exe -d Ubuntu-24.04 -- bash -lc 'bash film/make.sh render build/film/take1'
wsl.exe -d Ubuntu-24.04 -- bash -lc 'bash film/make.sh check build/film/take1'
```

The take folder holds the original terminal capture and device WAV. The `film` folder inside it holds the MP4, captions, edited WAV and three stills. Keep the take if you need to render again. The check reads the source and checks the opening, the clip length, the sound, the captions and the stills. Review the rendered opening and listen to the cut before sharing the film.

The local test uses a made up terminal and sound. It needs no guest.

```powershell
wsl.exe -d Ubuntu-24.04 -- bash -lc 'bash film/make.sh test'
```

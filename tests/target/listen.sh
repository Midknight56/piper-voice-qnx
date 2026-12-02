#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu
if [[ $# != 2 ]]; then
    echo 'Usage: listen.sh WAV_FILE EXPECTED_TEXT' >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/../.." && pwd)
tool=${WHISPER_CLI:-$root/build/listen/whisper.cpp/build/bin/whisper-cli}
model=${WHISPER_MODEL:-$root/build/listen/ggml-base.en.bin}
# A second, larger model hears again only when the first one mishears. Missing file: no second try.
second=${WHISPER_SECOND_MODEL:-$root/build/listen/ggml-small.en.bin}
exec python3 - "$1" "$2" "$tool" "$model" "$second" <<'PY'
import re
import subprocess
import sys
import tempfile
import unicodedata
import wave
from pathlib import Path


def normalize(text):
    text = unicodedata.normalize("NFKC", text).casefold().replace("’", "'")
    return re.findall(r"[^\W_]+(?:'[^\W_]+)*", text)


def transcribe(tool, model, audio, output):
    run = subprocess.run(
        [tool, "-m", str(model), "-f", str(audio), "-of", str(output),
         "-otxt", "-nt", "-np", "-ng", "-t", "2", "-l", "en"],
        capture_output=True, check=False,
    )
    if run.returncode:
        raise ValueError(f"Whisper exited {run.returncode}.")
    return output.with_suffix(".txt").read_text(encoding="utf-8").strip()


def main(wav, expected, tool, model, second):
    if not normalize(expected):
        raise ValueError("Expected text must contain a word or number.")
    if not wav.is_file():
        raise ValueError(f"Missing audio file {wav}")
    with tempfile.TemporaryDirectory(prefix="listen.") as directory:
        audio = Path(directory) / "audio.wav"
        output = Path(directory) / "transcript"
        conversion = subprocess.run(
            ["sox", "-D", str(wav.resolve()), "-e", "signed-integer", "-b", "16",
             "-r", "16000", "-c", "1", str(audio)], capture_output=True, check=False,
        )
        if conversion.returncode:
            raise ValueError(f"Audio conversion exited {conversion.returncode}.")
        with wave.open(str(audio), "rb") as pcm:
            samples = pcm.readframes(pcm.getnframes())
        if not samples:
            raise ValueError("Audio file has no samples.")
        if not any(samples):
            print("Readback rejected silence.")
            return 1
        if not model.is_file():
            raise ValueError(f"Missing Whisper model {model}")
        actual = transcribe(tool, model, audio, output)
        if normalize(actual) == normalize(expected):
            print(f"Readback matched {actual!r}.")
            return 0
        if second.is_file():
            again = transcribe(tool, second, audio, output)
            if normalize(again) == normalize(expected):
                print(f"Readback matched {again!r} on the second model. First heard {actual!r}.")
                return 0
            actual = f"{actual}' and then '{again}"
    print(f"Readback mismatch. Expected {expected!r}. Heard {actual!r}.")
    return 1


try:
    raise SystemExit(main(Path(sys.argv[1]), sys.argv[2], sys.argv[3], Path(sys.argv[4]), Path(sys.argv[5])))
except (OSError, ValueError, wave.Error) as error:
    print(f"Readback error. {error}", file=sys.stderr)
    raise SystemExit(2)
PY

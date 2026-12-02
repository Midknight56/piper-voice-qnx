#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
set -eu
if [[ $# != 2 ]]; then
    echo 'Usage: listen.sh WAV_FILE EXPECTED_TEXT' >&2
    echo '       listen.sh --batch CAPTURE_DIRECTORY' >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/../.." && pwd)
tool=${WHISPER_CLI:-$root/build/listen/whisper.cpp/build/bin/whisper-cli}
default_model=ggml-base.en.bin
if [[ $1 == --batch ]]; then default_model=ggml-small.en.bin; fi
model=${WHISPER_MODEL:-$root/build/listen/$default_model}
exec python3 - "$1" "$2" "$tool" "$model" <<'PY'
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


def word_errors(expected, actual):
    previous = list(range(len(actual) + 1))
    for row, left in enumerate(expected, 1):
        current = [row]
        for column, right in enumerate(actual, 1):
            current.append(min(previous[column] + 1, current[-1] + 1,
                               previous[column - 1] + (left != right)))
        previous = current
    return previous[-1]


def convert(source, audio):
    if not source.is_file():
        raise ValueError(f"Missing audio file {source}")
    conversion = subprocess.run(
        ["sox", "-D", str(source.resolve()), "-e", "signed-integer", "-b", "16",
         "-r", "16000", "-c", "1", str(audio)], capture_output=True, timeout=30,
    )
    if conversion.returncode:
        raise ValueError(f"Audio conversion exited {conversion.returncode} for {source.name}.")
    with wave.open(str(audio), "rb") as pcm:
        samples = pcm.readframes(pcm.getnframes())
    if not samples:
        raise ValueError(f"Audio file {source.name} has no samples.")
    return any(samples)


def transcribe(tool, model, files):
    if not model.is_file():
        raise ValueError(f"Missing Whisper model {model}")
    run = subprocess.run(
        [tool, "-m", str(model), "-otxt", "-nt", "-np", "-ng", "-nf", "-t", "2", "-l", "en",
         *(str(audio) for audio in files)],
        capture_output=True, timeout=600,
    )
    if run.returncode:
        raise ValueError(f"Whisper exited {run.returncode}.")
    return [audio.with_suffix(".wav.txt").read_text(encoding="utf-8").strip() for audio in files]


def single(wav, expected, tool, model):
    if not normalize(expected):
        raise ValueError("Expected text must contain a word or number.")
    with tempfile.TemporaryDirectory(prefix="listen.") as directory:
        audio = Path(directory) / "audio.wav"
        if not convert(wav, audio):
            print("Readback rejected silence.")
            return 1
        actual, = transcribe(tool, model, [audio])
    if normalize(actual) == normalize(expected):
        print(f"Readback matched {actual!r}.")
        return 0
    print(f"Readback mismatch. Expected {expected!r}. Heard {actual!r}.")
    return 1


def batch(folder, tool, model):
    sentences = (folder / "sentences.txt").read_text(encoding="utf-8").splitlines()
    words = [normalize(sentence) for sentence in sentences]
    if len(words) != 50 or len({tuple(line) for line in words}) != 50 or not all(words):
        raise ValueError("T6b needs 50 distinct sentences with words.")
    with tempfile.TemporaryDirectory(prefix="listen.") as directory:
        files = [Path(directory) / f"{i}.wav" for i in range(1, len(words) + 1)]
        for audio in files:
            convert(folder / "captured" / audio.name, audio)
        heard = transcribe(tool, model, files)

    errors = [word_errors(expected, normalize(actual)) for expected, actual in zip(words, heard)]
    with (folder / "readback.txt").open("w", encoding="utf-8") as report:
        for i, (expected, actual, count) in enumerate(zip(sentences, heard, errors), 1):
            print(f"{i:02d} {count} word errors. Expected {expected!r}. Heard {actual!r}.", file=report)
    total_errors = sum(errors)
    total_words = sum(map(len, words))
    passed = 20 * total_errors < total_words
    print(f"{'PASS' if passed else 'FAIL'} T6b word error rate {100 * total_errors / total_words:.2f} % "
          f"({total_errors} of {total_words}). {errors.count(0)} of 50 sentences word perfect.")
    return 0 if passed else 1


try:
    first, argument, tool, model = sys.argv[1:]
    if first == "--batch":
        raise SystemExit(batch(Path(argument), tool, Path(model)))
    raise SystemExit(single(Path(first), argument, tool, Path(model)))
except (OSError, ValueError, subprocess.TimeoutExpired, wave.Error) as error:
    print(f"Readback error. {error}", file=sys.stderr)
    raise SystemExit(2)
PY

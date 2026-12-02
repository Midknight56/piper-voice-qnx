# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
from pathlib import Path
import struct
import sys
import wave


def data_offset(file):
    with file.open('rb') as source:
        head = source.read(12)
        assert head[:4] == b'RIFF' and head[8:] == b'WAVE', 'expected a WAV capture'
        while chunk := source.read(8):
            kind, size = struct.unpack('<4sI', chunk)
            if kind == b'data':
                return source.tell()
            source.seek(size + size % 2, 1)
    raise ValueError('capture has no audio data')


def split(folder, count):
    file = folder / 'capture.wav'
    offsets = [int(line) for line in (folder / 'offsets.txt').read_text().splitlines()]
    assert len(offsets) == count, f'expected {count} capture offsets, found {len(offsets)}'
    start = data_offset(file)
    with wave.open(str(file), 'rb') as src:
        width = src.getnchannels() * src.getsampwidth()
        boundaries = [0] + [(byte - start) // width for byte in offsets[:-1]]
        boundaries.append(src.getnframes())
        for i, (before, after) in enumerate(zip(boundaries, boundaries[1:]), 1):
            assert 0 <= before < after <= src.getnframes(), f'invalid capture bounds for clip {i}'
            with wave.open(str(folder / f'{i}.wav'), 'wb') as clip:
                clip.setparams(src.getparams())
                clip.writeframes(src.readframes(after - before))


if __name__ == '__main__':
    try:
        split(Path(sys.argv[1]), int(sys.argv[2]))
    except (AssertionError, OSError, ValueError, struct.error, wave.Error) as error:
        raise SystemExit(f'FAIL T6 capture split {error}') from None

# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
from array import array
from dataclasses import dataclass
import math
from pathlib import Path
import subprocess
import sys
import wave


@dataclass(frozen=True)
class Match:
    correlation: float
    level: float
    offset: int

    @property
    def passed(self):
        return self.correlation > 0.99 and 0.99 <= self.level <= 1.01


def energy(samples):
    return sum(value * value for value in samples)


def active(samples):
    # The capture can add silence before and after the utterance.
    first = next((i for i, value in enumerate(samples) if abs(value) > 8), len(samples))
    last = next((i for i, value in enumerate(reversed(samples)) if abs(value) > 8), 0)
    return first, samples[first:len(samples) - last]


def compare(reference, capture, rate):
    start, reference = active(reference)
    heard, capture = active(capture)
    if not reference or not capture:
        return Match(0, 0, heard - start)
    if reference == capture:
        return Match(1, 1, heard - start)

    # Find a single offset on the waveform. Keep the rest of the clip on that grid.
    span = min(rate // 50, len(reference))
    anchor = max(range(len(reference)), key=lambda i: abs(reference[i])) - span // 2
    anchor = max(0, min(anchor, len(reference) - span))
    signal = reference[anchor:anchor + span]
    # The silence trim can stop on a quiet onset well before or after the
    # words begin. Search 50 ms either way for the one offset of the clip.
    search = rate // 20

    def anchor_score(shift):
        start = anchor + shift
        if start < 0:
            return 0
        excerpt = capture[start:start + span]
        power = energy(excerpt)
        return sum(a * b for a, b in zip(signal, excerpt)) / math.sqrt(power) if power else 0

    shift = max(range(-search, search + 1), key=anchor_score)
    dot = sum(a * b for a, b in zip(reference[max(-shift, 0):], capture[max(shift, 0):]))
    reference_power = energy(reference)
    capture_power = energy(capture)
    return Match(dot / math.sqrt(reference_power * capture_power),
                 math.sqrt(capture_power / reference_power), heard - start + shift)


def samples(raw):
    result = array('h')
    result.frombytes(raw)
    if sys.byteorder != 'little':
        result.byteswap()
    return result


def read_wave(path):
    with wave.open(str(path), 'rb') as wav:
        count = wav.getnchannels()
        if wav.getsampwidth() != 2:
            raise ValueError(f'{path.name} needs 16 bit samples.')
        audio = samples(wav.readframes(wav.getnframes()))
        return wav.getframerate(), [audio[i::count] for i in range(count)]


def reference_at_rate(path, rate):
    original_rate, channels = read_wave(path)
    if len(channels) != 1:
        raise ValueError(f'{path.name} needs a mono reference.')
    if original_rate == rate:
        return channels[0]
    raw = subprocess.check_output(
        ['sox', '-D', str(path), '-e', 'signed-integer', '-b', '16', '-L', '-t', 'raw', '-',
         'rate', str(rate)], timeout=30,
    )
    return samples(raw)


def write_wave(path, audio, rate):
    if sys.byteorder != 'little':
        audio = audio[:]
        audio.byteswap()
    with wave.open(str(path), 'wb') as wav:
        wav.setparams((1, 2, rate, 0, 'NONE', 'not compressed'))
        wav.writeframes(audio.tobytes())


def check_damage(folder, reference, captured, rate):
    _, audio = active(captured)
    span = rate * 60 // 1000
    start = max(range(len(audio) // 4, 3 * len(audio) // 4, rate // 200),
                key=lambda i: energy(audio[i:i + span]))
    silence = array('h', [0]) * span
    cut = len(audio) * 35 // 100
    other_rate, other = read_wave(folder / 'captured/21.wav')
    if other_rate != rate:
        raise ValueError('Damaged examples need one capture rate.')
    damaged = {
        'cut speech': audio[:cut] + audio[cut + rate // 3:],
        'silenced speech': audio[:start] + silence + audio[start + span:],
        'inserted gap': audio[:start] + silence + audio[start:],
        'wrong sentence': other[0],
        'repeated block': audio[:start] + audio[start - 126:start] + audio[start:],
        'dropped block': audio[:start] + audio[start + 126:],
    }
    passed = True
    (folder / 'damaged').mkdir(exist_ok=True)
    for label, edit in damaged.items():
        write_wave(folder / 'damaged' / (label.replace(' ', '_') + '.wav'), edit, rate)
        result = compare(reference, edit, rate)
        if result.passed:
            print(f'FAIL T6a accepted {label}, correlation {result.correlation:.6f}.')
            passed = False
        else:
            print(f'PASS T6a rejected {label}, correlation {result.correlation:.6f}.')
    return passed


def main(folder):
    passed = 0
    scores = []
    with (folder / 'sound.txt').open('w', encoding='utf-8') as report:
        for i in range(1, 51):
            rate, captured = read_wave(folder / 'captured' / f'{i}.wav')
            if len(captured) != 2:
                raise ValueError(f'Clip {i} needs two captured channels.')
            reference = reference_at_rate(folder / 'reference' / f'{i}.wav', rate)
            matches = [compare(reference, channel, rate) for channel in captured]
            ok = all(result.passed for result in matches)
            passed += ok
            for channel, result in enumerate(matches, 1):
                scores.append(result.correlation)
                print(f'{i:02d} channel {channel} {"PASS" if result.passed else "FAIL"}. '
                      f'Correlation {result.correlation:.6f}, level {result.level:.6f}, '
                      f'offset {result.offset} samples.', file=report)

    if passed == 50:
        rate, captured = read_wave(folder / 'captured/1.wav')
        reference = reference_at_rate(folder / 'reference/1.wav', rate)
        damage_rejected = check_damage(folder, reference, captured[0], rate)
    else:
        damage_rejected = False
    ok = passed == 50 and damage_rejected
    print(f'{"PASS" if ok else "FAIL"} T6a {passed} of 50 clips matched. '
          f'Lowest correlation {min(scores):.6f}.')
    return 0 if ok else 1


if __name__ == '__main__':
    try:
        raise SystemExit(main(Path(sys.argv[1])))
    except (OSError, ValueError, subprocess.SubprocessError, wave.Error) as error:
        raise SystemExit(f'FAIL T6a sound check. {error}') from None

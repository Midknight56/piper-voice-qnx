# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
from pathlib import Path
import re
import sys
import wave


FINISH = re.compile(r'Speech output pcm trace finish frames=(\d+) period=(\d+) buffer=(\d+) status=(-?\d+)')
EVENT = re.compile(r'Speech output pcm trace (\w+) at_ns=(\d+) frame=(\d+) frames=(\d+) result=(-?\d+)')


def check_trace(folder):
    log = folder / 'captured/captured-service.log'
    clips = []
    events = []
    for line in log.read_text().splitlines():
        if match := FINISH.fullmatch(line):
            clips.append((tuple(map(int, match.groups())), events))
            events = []
        elif match := EVENT.fullmatch(line):
            name, *values = match.groups()
            events.append((name, *map(int, values)))
        elif line.startswith('Speech output pcm trace '):
            raise ValueError(f'Invalid service trace row: {line}')
    if len(clips) != 50 or events:
        raise ValueError(f'Expected 50 complete service trace rows, found {len(clips)}.')

    for clip, ((sent, period, buffer, status), events) in enumerate(clips, 1):
        with wave.open(str(folder / 'reference' / f'{clip}.wav'), 'rb') as reference:
            samples = reference.getnframes()
        if status or not 0 < period <= buffer:
            raise ValueError(f'Clip {clip} has invalid service totals: {sent}, {period}, {buffer}, {status}.')
        expected = ((samples + period - 1) // period) * period
        if sent != expected:
            raise ValueError(f'Clip {clip} sent {sent} frames. Expected {expected} with padding.')
        if sum(name == 'start' for name, *_ in events) != 1:
            raise ValueError(f'Clip {clip} needs one playback start event.')
        print(f'Clip {clip} sent {sent} frames for {samples} reference samples, period {period}, buffer {buffer}.')
        previous_time = 0
        for name, time, frame, frames, result in events:
            if time < previous_time or frame > sent:
                raise ValueError(f'Clip {clip} trace event is out of bounds.')
            previous_time = time
            print(f'  {name} at {time} ns, frame {frame}, requested {frames}, result {result}.')
    print('PASS T6 service trace covered 50 clips.')


if __name__ == '__main__':
    try:
        check_trace(Path(sys.argv[1]))
    except (OSError, ValueError, wave.Error) as error:
        raise SystemExit(f'FAIL T6 service trace. {error}') from None

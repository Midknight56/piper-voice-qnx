# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
from pathlib import Path
import re
import sys
import wave


FINISH = re.compile(r'Speech output pcm trace finish frames=(\d+) period=(\d+) buffer=(\d+) status=(-?\d+)')
EVENT = re.compile(r'Speech output pcm trace (\w+) at_ns=(\d+) frame=(\d+) frames=(\d+) result=(-?\d+)')


def check_xrun_snapshots(clip, events, sent, written):
    triggers = {'xrun_state', 'xrun_available', 'xrun_write', 'xrun_drain'}
    last_frame = 0
    position = 0
    probes = 0
    replay_index = -1
    replayed = 0
    while position < len(events):
        name, _, frame, _, result = events[position]
        written += frame - last_frame
        last_frame = frame
        if name == 'configured' or (name == 'prepare' and result == 0):
            written = 0
        if name == 'replay' and position != replay_index:
            raise ValueError(f'Clip {clip} has a replay without a playback snapshot at frame {frame}.')
        if name not in triggers:
            position += 1
            continue
        snapshot = events[position + 1:position + 9]
        fields = [entry[0] for entry in snapshot]
        expected = ['xrun_status', 'xrun_pcm_state', 'xrun_pcm_position', 'xrun_pcm_written',
                    'xrun_pcm_available', 'xrun_pcm_delay', 'xrun_delay_status']
        if fields[:7] != expected or snapshot[0][-1] != 0:
            raise ValueError(f'Clip {clip} needs a playback snapshot before recovery at frame {frame}.')
        size = 7
        if snapshot[6][-1] == 0:
            if fields[7:] != ['xrun_delay_frames']:
                raise ValueError(f'Clip {clip} is missing the delay reading at frame {frame}.')
            size = 8
        if any(entry[2] != frame for entry in snapshot[:size]):
            raise ValueError(f'Clip {clip} snapshot crossed a write at frame {frame}.')
        if snapshot[3][-1] != written:
            raise ValueError(f'Clip {clip} expected {written} frames written since prepare. '
                             f'The snapshot reports {snapshot[3][-1]}.')
        probes += 1
        position += size + 1
        if position + 1 < len(events) and events[position + 1][0] == 'replay':
            prepare, replay = events[position:position + 2]
            unplayed = written - snapshot[2][-1]
            if (prepare[0] != 'prepare' or prepare[-1] != 0 or prepare[2] != frame
                    or replay[2] != frame or replay[3] != unplayed or unplayed <= 0):
                raise ValueError(f'Clip {clip} has an invalid replay at frame {frame}.')
            replay_index = position + 1
            replayed += unplayed
    return probes, written + sent - last_frame, replayed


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

    probes = written = 0
    for clip, ((sent, period, buffer, status), events) in enumerate(clips, 1):
        with wave.open(str(folder / 'reference' / f'{clip}.wav'), 'rb') as reference:
            samples = reference.getnframes()
        if status or not 0 < period <= buffer:
            raise ValueError(f'Clip {clip} has invalid service totals: {sent}, {period}, {buffer}, {status}.')
        count, written, replayed = check_xrun_snapshots(clip, events, sent, written)
        probes += count
        padding = [frames for name, _, _, frames, _ in events if name == 'start_padding']
        if any(not 0 < frames <= period for frames in padding):
            raise ValueError(f'Clip {clip} has invalid start padding.')
        expected = ((samples + period - 1) // period) * period + sum(padding) + replayed
        if sent != expected:
            raise ValueError(f'Clip {clip} sent {sent} frames. Expected {expected} with padding and replay.')
        if sum(name == 'start' for name, *_ in events) != 1:
            raise ValueError(f'Clip {clip} needs one playback start event.')
        print(f'Clip {clip} sent {sent} frames for {samples} reference samples, period {period}, buffer {buffer}.')
        previous_time = 0
        for name, time, frame, frames, result in events:
            if time < previous_time or frame > sent:
                raise ValueError(f'Clip {clip} trace event is out of bounds.')
            previous_time = time
            print(f'  {name} at {time} ns, frame {frame}, requested {frames}, result {result}.')
    if not probes:
        raise ValueError('No playback underrun snapshot was captured.')
    print('PASS T6 service trace covered 50 clips.')
    print(f'PASS T6 service trace captured {probes} playback underrun snapshots.')


if __name__ == '__main__':
    try:
        check_trace(Path(sys.argv[1]))
    except (OSError, ValueError, wave.Error) as error:
        raise SystemExit(f'FAIL T6 service trace. {error}') from None

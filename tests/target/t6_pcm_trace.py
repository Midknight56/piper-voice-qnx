# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
from pathlib import Path
import re
import sys
import wave


FINISH = re.compile(r'Speech output pcm trace finish frames=(\d+) period=(\d+) buffer=(\d+) status=(-?\d+)')
EVENT = re.compile(r'Speech output pcm trace (\w+) at_ns=(\d+) frame=(\d+) frames=(\d+) result=(-?\d+)')
COUNTER_PREFIX = 'vsnd-info 0.1 counters '


def parse_counters(text):
    rows = [line.removeprefix(COUNTER_PREFIX) for line in text.splitlines()
            if line.startswith(COUNTER_PREFIX)]
    if len(rows) != 1:
        raise ValueError('Expected one driver counter line.')
    values = dict(field.split('=', 1) for field in rows[0].split())
    keys = ('submitted', 'returned_ok', 'returned_error', 'device_rate', 'period_frames')
    if any(not values.get(key, '').isdigit() for key in keys):
        raise ValueError('The driver counter line is incomplete.')
    return {key: int(values[key]) for key in keys}


def check_counters(clip, before, after, played, period, rate):
    def geometry(row):
        return row['device_rate'], row['period_frames']

    device_rate, device_frames = geometry(after)
    before_ready = all(geometry(before))
    if (not device_rate or not device_frames
            or (before_ready and geometry(before) != geometry(after))
            or (not before_ready and before['submitted'] != 0)):
        raise ValueError(f'Clip {clip} has an invalid driver period.')
    if device_frames * rate != period * device_rate or played % period:
        raise ValueError(f'Clip {clip} cannot match its playback frames to full driver periods.')
    expected = played // period
    submitted = after['submitted'] - before['submitted']
    returned = after['returned_ok'] - before['returned_ok']
    if submitted != expected:
        raise ValueError(f'Clip {clip} driver submitted {submitted} periods, expected {expected}.')
    if after['returned_error'] or before['returned_error'] or returned != expected:
        raise ValueError(f'Clip {clip} has an unaccounted driver completion or error.')
    return submitted


def check_xrun_snapshots(clip, events, sent, written):
    triggers = {'xrun_state', 'xrun_available', 'xrun_write', 'xrun_drain'}
    last_frame = 0
    position = 0
    probes = 0
    replay_index = -1
    replayed = 0
    played = 0
    last_position = None
    while position < len(events):
        name, _, frame, frames, result = events[position]
        written += frame - last_frame
        last_frame = frame
        if name == 'configured' or (name == 'prepare' and result == 0):
            written = 0
            last_position = None
        if name == 'pcm_position':
            if frames != written or result < 0:
                raise ValueError(f'Clip {clip} has an invalid playback position at frame {frame}.')
            last_position = (frame, result)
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
        snapshot_position = snapshot[2][-1]
        if not 0 <= snapshot_position <= written:
            raise ValueError(f'Clip {clip} has an invalid underrun position at frame {frame}.')
        last_position = (frame, snapshot_position)
        if position < len(events) and events[position][0] == 'prepare':
            prepare = events[position]
            if prepare[-1] != 0 or prepare[2] != frame:
                raise ValueError(f'Clip {clip} has an invalid recovery at frame {frame}.')
            played += snapshot_position
            unplayed = written - snapshot_position
            if unplayed:
                replay = events[position + 1:position + 2]
                if not replay or replay[0][0] != 'replay' or replay[0][2:4] != (frame, unplayed):
                    raise ValueError(f'Clip {clip} has an invalid replay at frame {frame}.')
                replay_index = position + 1
                replayed += unplayed
    written += sent - last_frame
    if last_position != (sent, written):
        raise ValueError(f'Clip {clip} final position was {last_position}. Expected {(sent, written)}.')
    return probes, written, replayed, played + last_position[1]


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
    counters = folder / 'counters'
    for clip, ((sent, period, buffer, status), events) in enumerate(clips, 1):
        with wave.open(str(folder / 'reference' / f'{clip}.wav'), 'rb') as reference:
            samples = reference.getnframes()
            rate = reference.getframerate()
        if status or not 0 < period <= buffer:
            raise ValueError(f'Clip {clip} has invalid service totals: {sent}, {period}, {buffer}, {status}.')
        count, written, replayed, played = check_xrun_snapshots(clip, events, sent, written)
        probes += count
        padding = [frames for name, _, _, frames, _ in events if name == 'start_padding']
        if any(not 0 < frames <= period for frames in padding):
            raise ValueError(f'Clip {clip} has invalid start padding.')
        expected = ((samples + period - 1) // period) * period + sum(padding)
        if sent != expected + replayed:
            raise ValueError(f'Clip {clip} sent {sent} frames. Expected {expected + replayed} with padding and replay.')
        if played != expected:
            raise ValueError(f'Clip {clip} played {played} frames. Expected {expected} with padding.')
        if sum(name == 'start' for name, *_ in events) != 1:
            raise ValueError(f'Clip {clip} needs one playback start event.')
        receipt = (f'Clip {clip:02d} sent {sent}, replayed {replayed}, played {played}, expected {expected}, '
                   f'reference {samples}, start padding {sum(padding)}, underruns {count}')
        if counters.is_dir():
            before = parse_counters((counters / f'{clip:02d}-before.txt').read_text())
            after = parse_counters((counters / f'{clip:02d}-after.txt').read_text())
            submitted = check_counters(clip, before, after, played, period, rate)
            receipt += (f', wrote {sent / period:g} periods, resent {replayed / period:g} periods, '
                        f'driver submitted {submitted} periods, completion errors {after["returned_error"]}')
        print(receipt + '.')
        previous_time = 0
        for name, time, frame, frames, result in events:
            if time < previous_time or frame > sent:
                raise ValueError(f'Clip {clip} trace event is out of bounds.')
            previous_time = time
    print('PASS T6 service trace covered 50 clips.')
    print(f'PASS T6 service trace captured {probes} playback underrun snapshots.')
    if counters.is_dir():
        print('PASS T6 driver counts matched playback for all 50 clips.')


if __name__ == '__main__':
    try:
        check_trace(Path(sys.argv[1]))
    except (OSError, ValueError, wave.Error) as error:
        raise SystemExit(f'FAIL T6 service trace. {error}') from None

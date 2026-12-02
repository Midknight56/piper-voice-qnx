# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
import os
from pathlib import Path
import select
import sys

from devices import EVENTS, state, submit, wait_state


def play(index):
    wait_state(idle=1, engine=1)
    fd = os.open(EVENTS, os.O_RDONLY | os.O_NONBLOCK)
    poll = select.poll()
    poll.register(fd, select.POLLIN)

    def event(kind):
        if poll.poll(30000):
            return os.read(fd, 64)
        try:
            queued = os.read(fd, 64)
        except BlockingIOError:
            queued = None
        raise AssertionError(f'request {index}, waiting for {kind}, queued={queued!r}, {state()}')

    try:
        sentence = Path('sentences.txt').read_text().splitlines()[index - 1]
        request = submit(sentence)
        events = [event('start'), event('end')]
        assert events == [f'1 {request} 0\n'.encode(), f'2 {request} 1\n'.encode()], events
        assert event('idle') == b'3 0 0\n'
        wait_state(idle=1, engine=1)
    finally:
        os.close(fd)


if __name__ == '__main__':
    try:
        play(int(sys.argv[1]))
    except (AssertionError, OSError) as error:
        raise SystemExit(f'FAIL T6 playback {error}') from None

# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
import errno
import os
from pathlib import Path
import select
import signal
import sys
import threading

from devices import EVENTS, SAY, command, must_error, state, submit, wait_state


def next_event(poll, fd):
    ready = poll.poll(3000)
    assert any(handle == fd and flags & select.POLLIN for handle, flags in ready), ready
    return os.read(fd, 64)


def queued_stop(pid, poll, fd):
    os.kill(pid, signal.SIGSTOP)
    try:
        active = submit('Pause while this request waits for synthesis.')
        wait_state(active=active, engine=1)
        queued = [submit('Cancel this queued request.') for _ in range(32)]
        assert state()['say'] == 32
        with open(SAY, 'wb', buffering=0) as say:
            must_error(errno.ENOSPC, say.write, b'The queue is full.\n')
        command(b'stop\n')
        assert state()['say'] == 0 and state()['engine'] == 1
    finally:
        os.kill(pid, signal.SIGCONT)
    expected = [f'2 {request} 3\n'.encode() for request in queued + [active]]
    expected.append(b'3 0 0\n')
    assert [next_event(poll, fd) for _ in expected] == expected
    wait_state(idle=1, engine=1)
    return expected


def run(pid):
    fd = os.open(EVENTS, os.O_RDONLY | os.O_NONBLOCK)
    lagging = os.open(EVENTS, os.O_RDONLY | os.O_NONBLOCK)
    blocking = os.open(EVENTS, os.O_RDONLY)
    poll = select.poll()
    poll.register(fd, select.POLLIN)
    direct = []
    reading = threading.Event()

    def read_blocking():
        reading.set()
        direct.append(os.read(blocking, 64))

    reader = threading.Thread(target=read_blocking, daemon=True)
    try:
        assert poll.poll(0) == []
        reader.start()
        assert reading.wait(1)
        first = queued_stop(pid, poll, fd)
        reader.join(3)
        assert direct == first[:1], direct
        probe = submit('Hello.')
        between = [f'1 {probe} 0\n'.encode(), f'2 {probe} 1\n'.encode(), b'3 0 0\n']
        assert [next_event(poll, fd) for _ in between] == between
        second = queued_stop(pid, poll, fd)
        must_error(errno.EOVERFLOW, os.read, lagging, 64)
        assert [os.read(lagging, 64) for _ in range(64)] == (first + between + second)[-64:]
        must_error(errno.EAGAIN, os.read, lagging, 64)
        print('PASS full queue, stop, blocking read and event overflow during paused synthesis')

        os.kill(pid, signal.SIGSTOP)
        try:
            wait_state(engine=0, idle=1)
            assert next_event(poll, fd) == b'4 0 0\n'
            with open(SAY, 'wb', buffering=0) as say:
                must_error(errno.ENODEV, say.write, b'The engine is absent.\n')
        finally:
            os.kill(pid, signal.SIGCONT)
        wait_state(engine=1, idle=1)
        print('PASS heartbeat loss, refused admission and engine reconnect')
    finally:
        if not reader.is_alive():
            os.close(blocking)
        os.close(lagging)
        os.close(fd)


if __name__ == '__main__':
    try:
        run(int(Path(sys.argv[1]).read_text()))
    except (AssertionError, OSError) as error:
        raise SystemExit(f'FAIL T5 paused synthesis {error}') from None

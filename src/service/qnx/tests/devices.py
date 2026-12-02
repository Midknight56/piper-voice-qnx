# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
import errno
import os
import sys
import time

SAY = '/dev/speech/say'
CTL = '/dev/speech/ctl'
EVENTS = '/dev/speech/events'


def state():
    with open(CTL, 'rb', buffering=0) as control:
        record = control.read(128).decode('ascii')
        assert record.endswith('\n'), record
        assert control.read(128) == b''
        assert control.seek(0) == 0
        assert control.read(128).endswith(b'\n')
    return {key: int(value) for key, value in
            (word.split('=') for word in record.split())}


def wait_state(**expected):
    deadline = time.monotonic() + 25
    current = None
    while time.monotonic() < deadline:
        try:
            current = state()
        except FileNotFoundError:
            pass
        else:
            if all(current[key] == value for key, value in expected.items()):
                return
        time.sleep(0.02)
    if current is None:
        raise AssertionError(f'missing device {CTL}')
    raise AssertionError((expected, current))


def must_error(expected, operation, *args):
    try:
        operation(*args)
    except OSError as error:
        assert error.errno == expected, error
    else:
        raise AssertionError(f'expected error {expected}')


def command(line):
    with open(CTL, 'wb', buffering=0) as control:
        assert control.write(line) == len(line)


def submit(text):
    with open(SAY, 'r+b', buffering=0) as say:
        line = text.encode('utf-8') + b'\n'
        assert say.write(line) == len(line)
        receipt = say.read(32)
        assert receipt.endswith(b'\n') and int(receipt) > 0, receipt
        assert say.read(32) == b''
        return int(receipt)


def run(sentence):
    wait_state(idle=1, engine=1)
    with open(SAY, 'wb', buffering=0) as say:
        for invalid in (b'\n', b'a\x00b', b'a\nb', b'a\rb', b'\xff'):
            must_error(errno.EINVAL, say.write, invalid)
        must_error(errno.EMSGSIZE, say.write, b'a' * 514)
    for invalid in (b'volume 101\n', b'rate 49\n', b'voice ../bad\n', b'stop'):
        must_error(errno.EINVAL, command, invalid)
    command(b'rate 100\n')
    command(b'volume 100\n')
    command(b'voice en_US-joe-medium\n')
    first = os.open(EVENTS, os.O_RDONLY | os.O_NONBLOCK)
    second = os.open(EVENTS, os.O_RDONLY | os.O_NONBLOCK)
    try:
        must_error(errno.EAGAIN, os.read, first, 64)
        request = submit(sentence)
        wait_state(idle=1, say=0, alert=0, active=0)
        expected = [f'1 {request} 0\n'.encode(), f'2 {request} 1\n'.encode(), b'3 0 0\n']
        must_error(errno.EMSGSIZE, os.read, first, 1)
        for reader in (first, second):
            assert [os.read(reader, 64) for _ in expected] == expected
            must_error(errno.EAGAIN, os.read, reader, 64)
    finally:
        os.close(second)
        os.close(first)
    print('PASS device receipts, control and independent event readers')


if __name__ == '__main__':
    try:
        run(sys.argv[1])
    except (AssertionError, OSError) as error:
        raise SystemExit(f'FAIL T5 {error}') from None

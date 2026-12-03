# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
"""Measure the time from an alert request to its first sample in the host capture."""

from array import array
from concurrent.futures import ThreadPoolExecutor
import math
import os
from pathlib import Path
import socket
import statistics
import struct
import sys
from threading import Event
import time


def request_bounds(guest_before, guest_after, requested, host_reply):
    if not guest_before <= guest_after <= requested:
        raise ValueError("Alert clock readings are out of order.")
    return (requested - guest_after + host_reply, requested - guest_before + host_reply)


def capture_bounds(reads):
    position = run = 0
    for before, after, samples in reads:
        for sample in samples:
            if 11700 <= sample <= 13100:
                if run == 0:
                    onset = (position, before, after)
                run += 1
                if run == 8:
                    yield onset
            else:
                run = 0
            position += 1


def capture_reads(path, stop):
    while not stop.is_set() and (not path.exists() or path.stat().st_size < 44):
        stop.wait(0.0005)
    if not path.exists():
        raise ValueError("No alert capture was written.")
    with path.open("rb", buffering=0) as capture:
        header = capture.read(44)
        if (header[:4], header[8:16], header[36:40]) != (b"RIFF", b"WAVEfmt ", b"data"):
            raise ValueError("Expected a PCM WAV capture with a 44 byte header.")
        fmt, channels = struct.unpack_from("<HH", header, 20)
        if (fmt, channels, struct.unpack_from("<H", header, 34)[0]) != (1, 2, 16):
            raise ValueError("Expected stereo capture with 16 bit samples.")
        before = time.monotonic_ns()
        remainder = b""
        while True:
            raw = remainder + capture.read()
            after = time.monotonic_ns()
            length = len(raw) // 4 * 4
            remainder = raw[length:]
            if length:
                samples = array("h")
                samples.frombytes(raw[:length])
                if sys.byteorder != "little":
                    samples.byteswap()
                yield before, after, samples[::2]
            if stop.wait(0.0005):
                break
            before = after


def summary(requests, onsets, count):
    if len(requests) != count or len(onsets) != count:
        raise ValueError(f"Expected {count} timed alerts. Saw {len(requests)} requests and {len(onsets)} onsets.")
    values = []
    worst = 0
    for (first, last), (_, before, after) in zip(requests, onsets):
        low = max(0, before - last)
        high = after - first
        if high < low:
            raise ValueError("An alert sample was captured before its request.")
        values.append((low + high) / 2e6)
        worst = max(worst, (high - low) / 2e6)
    return values, worst


def record(listener, count):
    connection, _ = listener.accept()
    with connection, connection.makefile("rb") as lines:
        connection.settimeout(15)
        connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        requests = []
        for _ in range(count):
            if lines.readline() != b"sync\n":
                raise ValueError("Missing alert clock sync request.")
            host_reply = time.monotonic_ns()
            connection.sendall(b"ok\n")
            before, after, requested = map(int, lines.readline().split())
            requests.append(request_bounds(before, after, requested, host_reply))
        return requests


def run(path, ready, count):
    stop = Event()
    with ThreadPoolExecutor(max_workers=1) as workers, socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        listener.settimeout(90)
        observed = workers.submit(lambda: list(capture_bounds(capture_reads(path, stop))))
        ready.write_text(str(listener.getsockname()[1]) + "\n")
        try:
            requests = record(listener, count)
            # The last alert transfers its samples after the request returns.
            time.sleep(0.25)
        finally:
            stop.set()
        values, bound = summary(requests, observed.result(), count)
    # Optional list of every time, one per line, for a pass rule on each alert.
    if os.environ.get("QV_T7_VALUES"):
        Path(os.environ["QV_T7_VALUES"]).write_text("".join(f"{v:.3f}\n" for v in values))
    ordered = sorted(values)
    p99 = ordered[math.ceil(0.99 * len(ordered)) - 1]
    print(f"T7 alert request to capture, {count} samples. Median {statistics.median(values):.3f} ms, "
          f"99th {p99:.3f} ms, highest {max(values):.3f} ms. Largest observation half range {bound:.3f} ms.")


if __name__ == "__main__":
    try:
        run(Path(sys.argv[1]), Path(sys.argv[2]), int(sys.argv[3]))
    except (OSError, ValueError) as error:
        raise SystemExit(f"FAIL T7 alert measurement. {error}") from None

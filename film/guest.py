#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
"""Run the three speech scenes on the guest."""

import hashlib
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import time

from devices import EVENTS, SAY, state, submit, wait_state


VOICE = "en_US-joe-medium"
OPENING = "Pressure check ready."
ALERT = "Stop. Check the pressure."
ALERT_DEVICE = "/dev/speech/alert"
ROUTINE = ("The next routine inspection is at the south station. "
           "Read the pressure gauge and write the result on the inspection sheet.")


def start(name, label, args, env):
    with open(label + ".log", "wb") as log:
        child = subprocess.Popen(["./" + name, *args], stdin=subprocess.DEVNULL,
                                 stdout=log, stderr=log, env=env, start_new_session=True)
    Path(label + ".pid").write_text(str(child.pid))
    return child


def start_speech(wav=None):
    env = dict(os.environ, LD_LIBRARY_PATH=str(Path.cwd()))
    if wav:
        flags = ["--wav", wav, "--rate", "22050"]
    else:
        env["QV_ALERT_BANK"] = str(Path("bank.tsv").resolve())
        flags = ["--pcm", "hw:0,0"]
    service = start("qvoice", "service", [*flags, "--voice", VOICE], env)
    engine = None
    try:
        wait_state(idle=1)
        engine = start("qvoice-engine", "engine",
                       [VOICE, "models", "espeak-ng-data", "22050"], env)
        wait_state(engine=1, idle=1)
    except BaseException:
        for process in (engine, service):
            if process is not None and process.poll() is None:
                process.terminate()
                process.wait(timeout=5)
        raise
    return service, engine


class Events:
    def __init__(self, started=None):
        self.started = started

    def __enter__(self):
        self.fd = os.open(EVENTS, os.O_RDONLY | os.O_NONBLOCK)
        self.poll = select.poll()
        self.poll.register(self.fd, select.POLLIN)
        return self

    def __exit__(self, *_):
        os.close(self.fd)

    def expect(self, kind, request, reason=0, label=""):
        expected = f"{kind} {request} {reason}\n".encode()
        actual = os.read(self.fd, 64) if self.poll.poll(8000) else b""
        if actual != expected:
            raise ValueError(f"Expected speech event {expected!r}. Read {actual!r}.")
        if self.started is not None:
            elapsed = round((time.monotonic() - self.started) * 1000)
            print(f"+{elapsed} ms  {actual.decode('ascii').rstrip()}  {label}", flush=True)


def request_speech(path, text):
    print(f'echo "{text}" > {path}', flush=True)
    line = (text + "\n").encode()
    with open(path, "r+b", buffering=0) as device:
        if device.write(line) != len(line):
            raise ValueError(f"Short speech write to {path}")
        receipt = device.read(32)
    if not receipt.endswith(b"\n") or not receipt[:-1].isdigit() or int(receipt) < 1:
        raise ValueError(f"Invalid speech receipt {receipt!r}")
    print(f"Request ID: {receipt.decode('ascii').rstrip()}", flush=True)
    return int(receipt)


def prepare():
    clip = Path("alert.wav")
    service, engine = start_speech(str(clip))
    try:
        with Events() as events:
            request = submit(ALERT)
            events.expect(1, request)
            events.expect(2, request, 1)
            events.expect(3, 0)
    finally:
        for process in (engine, service):
            process.terminate()
            process.wait(timeout=5)
    digest = hashlib.sha256(clip.read_bytes()).hexdigest()
    Path("bank.tsv").write_text(f"{digest}\t{clip}\t{ALERT}\n", encoding="ascii")


def opening():
    started = time.monotonic()
    start_speech()
    with Events(started) as events:
        request = request_speech(SAY, OPENING)
        events.expect(1, request, label="speech started")
        events.expect(2, request, 1, "speech finished")
        events.expect(3, 0, label="queue empty")


def interrupt():
    started = time.monotonic()
    wait_state(engine=1, idle=1)
    with Events(started) as events:
        routine = request_speech(SAY, ROUTINE)
        events.expect(1, routine, label="routine started")
        time.sleep(1.2)
        if state()["active"] != routine:
            raise ValueError("Routine speech ended before the alert request")
        urgent = request_speech(ALERT_DEVICE, ALERT)
        events.expect(2, routine, 2, "routine stopped")
        events.expect(1, urgent, label="alert started")
        events.expect(2, urgent, 1, "alert finished")
        events.expect(3, 0, label="queue empty")


def saved():
    with Events(time.monotonic()) as events:
        os.kill(int(Path("engine.pid").read_text()), signal.SIGTERM)
        events.expect(4, 0, label="engine stopped")
        wait_state(engine=0, idle=1)
        request = request_speech(ALERT_DEVICE, ALERT)
        events.expect(1, request, label="saved alert started")
        events.expect(2, request, 1, "saved alert finished")
        events.expect(3, 0, label="queue empty")


if __name__ == "__main__":
    {"prepare": prepare, "opening": opening, "interrupt": interrupt, "saved": saved}[sys.argv[1]]()

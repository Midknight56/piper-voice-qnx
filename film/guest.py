#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
"""Run the speech scenes on the guest."""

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
QUEUED = "Inspect the gauge."


def start(name, label, args, env):
    with open(label + ".log", "wb") as log:
        child = subprocess.Popen(["./" + name, *args], stdin=subprocess.DEVNULL,
                                 stdout=log, stderr=log, env=env, start_new_session=True)
    Path(label + ".pid").write_text(str(child.pid))
    return child


def start_engine():
    env = dict(os.environ, LD_LIBRARY_PATH=str(Path.cwd()))
    return start("qvoice-engine", "engine", [VOICE, "models", "espeak-ng-data", "22050"], env)


def start_speech(wav=None):
    env = os.environ.copy()
    if Path("bank.tsv").is_file():
        env["QV_ALERT_BANK"] = str(Path("bank.tsv").resolve())
    if wav:
        flags = ["--wav", wav, "--rate", "22050"]
    else:
        flags = ["--pcm", "hw:0,0"]
    service = start("qvoice", "service", [*flags, "--voice", VOICE], env)
    engine = None
    try:
        wait_state(idle=1)
        engine = start_engine()
        wait_state(engine=1, idle=1)
    except BaseException:
        for process in (engine, service):
            if process is not None and process.poll() is None:
                process.terminate()
                process.wait(timeout=5)
        raise
    return service, engine


def stop_speech(service, engine):
    for process in (engine, service):
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=5)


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
        stop_speech(service, engine)
    digest = hashlib.sha256(clip.read_bytes()).hexdigest()
    Path("bank.tsv").write_text(f"{digest}\t{clip}\t{ALERT}\n", encoding="ascii")


def say_opening(started):
    with Events(started) as events:
        request = request_speech(SAY, OPENING)
        events.expect(1, request, label="speech started")
        events.expect(2, request, 1, "speech finished")
        events.expect(3, 0, label="queue empty")


def opening():
    started = time.monotonic()
    start_speech()
    say_opening(started)


def interrupt(wav=None):
    started = time.monotonic()
    wait_state(engine=1, idle=1)
    before = wav.stat().st_size if wav is not None else 0
    with Events(started) as events:
        routine = request_speech(SAY, ROUTINE)
        events.expect(1, routine, label="routine started")
        if wav is None:
            time.sleep(1.2)
        else:
            # The file sink writes as fast as synthesis. Wait for samples, not playback time.
            deadline = time.monotonic() + 2
            while wav.stat().st_size < before + 22050 * 2 // 2:
                if time.monotonic() >= deadline:
                    raise ValueError("Routine speech did not reach the WAV file")
                time.sleep(0.001)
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
    # Warm the engine after the saved alert finishes, before the short priority scene.
    start_engine()
    wait_state(engine=1, idle=1)


def priority():
    started = time.monotonic()
    wait_state(engine=1, idle=1)
    with Events(started) as events:
        routine = request_speech(SAY, ROUTINE)
        events.expect(1, routine, label="routine started")
        queued = request_speech(SAY, QUEUED)
        time.sleep(0.45)
        current = state()
        if current["active"] != routine or current["say"] != 1:
            raise ValueError("Expected one routine request waiting behind active speech")
        print("Queue: routine speech waiting", flush=True)
        urgent = request_speech(ALERT_DEVICE, ALERT)
        events.expect(2, routine, 2, "routine stopped")
        events.expect(1, urgent, label="alert started")
        events.expect(2, urgent, 1, "alert finished")
        events.expect(1, queued, label="queued speech started")
        events.expect(2, queued, 1, "queued speech finished")
        events.expect(3, 0, label="queue empty")


def demo():
    prepare()
    service, engine = start_speech("speech.wav")
    try:
        say_opening(time.monotonic())
        interrupt(wav=Path("speech.wav"))
    finally:
        stop_speech(service, engine)


if __name__ == "__main__":
    {"prepare": prepare, "demo": demo, "opening": opening, "interrupt": interrupt,
     "saved": saved, "priority": priority}[sys.argv[1]]()

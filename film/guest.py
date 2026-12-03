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

from devices import EVENTS, state, submit, wait_state


VOICE = "en_US-joe-medium"
ALERT = "Stop. Check the pressure."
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
    def __enter__(self):
        self.fd = os.open(EVENTS, os.O_RDONLY | os.O_NONBLOCK)
        self.poll = select.poll()
        self.poll.register(self.fd, select.POLLIN)
        return self

    def __exit__(self, *_):
        os.close(self.fd)

    def expect(self, kind, request, reason=0):
        expected = f"{kind} {request} {reason}\n".encode()
        actual = os.read(self.fd, 64) if self.poll.poll(8000) else b""
        if actual != expected:
            raise ValueError(f"Expected speech event {expected!r}. Read {actual!r}.")


def alert():
    with open("/dev/speech/alert", "r+b", buffering=0) as device:
        device.write((ALERT + "\n").encode())
        return int(device.read(32))


def show(line):
    print(line, flush=True)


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
    start_speech()
    show("Speech service started")
    with Events() as events:
        request = submit("Pressure check ready.")
        events.expect(1, request)
        show("Speech started")
        events.expect(2, request, 1)
        events.expect(3, 0)
        show("Speech finished")


def interrupt():
    wait_state(engine=1, idle=1)
    with Events() as events:
        routine = submit(ROUTINE)
        events.expect(1, routine)
        show("Routine speech started")
        time.sleep(1.2)
        if state()["active"] != routine:
            raise ValueError("Routine speech ended before the alert request")
        urgent = alert()
        events.expect(2, routine, 2)
        show("Routine speech interrupted")
        events.expect(1, urgent)
        show("Urgent alert started")
        events.expect(2, urgent, 1)
        events.expect(3, 0)
        show("Urgent alert finished")


def saved():
    os.kill(int(Path("engine.pid").read_text()), signal.SIGTERM)
    wait_state(engine=0, idle=1)
    show("Speech engine stopped")
    with Events() as events:
        request = alert()
        events.expect(1, request)
        show("Saved alert started")
        events.expect(2, request, 1)
        events.expect(3, 0)
        show("Saved alert finished")


if __name__ == "__main__":
    {"prepare": prepare, "opening": opening, "interrupt": interrupt, "saved": saved}[sys.argv[1]]()

# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
"""Capture the real guest shell and mark byte positions in the device WAV."""

import fcntl
import json
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import sys
import termios
import time
import tty

from render import COLUMNS, PROMPT, ROWS, SCENES


SIGN_IN = b"Guest sign in: "


class Session:
    def __init__(self, port, take):
        self.take = take
        self.sound = take / "device.wav"
        self.events = []
        self.origin = None
        self.offsets = []
        self.pending = b""
        remote = ("sudo -S -p 'Guest sign in: ' env ENV=/dev/null "
                  "TERM=dumb PS1='QNX# ' ksh -i")
        self.command = [
            "sshpass", "-p", "qnxuser", "ssh", "-tt", "-o", "ConnectTimeout=8",
            "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
            "-o", "LogLevel=ERROR", "-p", port, "qnxuser@127.0.0.1", remote,
        ]

    def send(self, line):
        os.write(self.terminal, line + b"\n")

    def receive(self, deadline):
        prompt = PROMPT.encode()
        while time.monotonic() < deadline:
            delay = max(0, deadline - time.monotonic())
            if not select.select([self.terminal], [], [], delay)[0]:
                break
            data = os.read(self.terminal, 65536)
            if not data:
                break
            moment = time.monotonic()
            self.pending += data
            while b"\n" in self.pending:
                line, self.pending = self.pending.split(b"\n", 1)
                if self.origin is not None:
                    self.events.append([moment - self.origin, (line + b"\n").decode()])
            if self.pending.endswith(SIGN_IN):
                self.send(b"qnxuser")
                self.pending = b""
            if self.pending == prompt:
                if self.origin is not None:
                    self.events.append([moment - self.origin, PROMPT])
                self.pending = b""
                return
        raise ValueError("Guest terminal did not return to its prompt before the scene ended")

    def audio_position(self):
        return self.sound.stat().st_size if self.sound.exists() else 0

    def record(self, start):
        self.receive(time.monotonic() + 30)
        # The terminal under sudo has output processing off (-opost), so lines end in bare line feeds.
        self.send(b"stty +opost +onlcr; cd /tmp/piper-film")
        self.receive(time.monotonic() + 5)
        self.origin = time.monotonic()
        self.events.append([0, PROMPT])
        self.offsets.append(self.audio_position())
        elapsed = 0
        for name, seconds, _, _, _ in SCENES:
            deadline = self.origin + elapsed + seconds
            if name == "opening":
                self.send(b"uname -a")
                self.receive(deadline)
            self.send(f"./show {name}".encode())
            self.receive(deadline - 0.5)
            time.sleep(max(0, deadline - time.monotonic()))
            self.offsets.append(self.audio_position())
            elapsed += seconds
        self.send(b"exit")
        if start.wait(timeout=5):
            raise ValueError("Recorded shell exited with an error")

    def run(self):
        self.terminal, slave = pty.openpty()
        try:
            tty.setraw(slave)
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLUMNS, 0, 0))
            with subprocess.Popen(self.command, stdin=slave, stdout=slave, stderr=slave) as ssh:
                try:
                    self.record(ssh)
                finally:
                    if ssh.poll() is None:
                        ssh.terminate()
                        try:
                            ssh.wait(timeout=3)
                        except subprocess.TimeoutExpired:
                            ssh.kill()
        finally:
            os.close(slave)
            os.close(self.terminal)
            (self.take / "terminal.jsonl").write_text(
                "".join(json.dumps(event) + "\n" for event in self.events), encoding="utf-8")
            (self.take / "audio-offsets.json").write_text(
                json.dumps(self.offsets) + "\n", encoding="utf-8")


if __name__ == "__main__":
    try:
        Session(sys.argv[1], Path(sys.argv[2])).run()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"Capture stopped. {error}")

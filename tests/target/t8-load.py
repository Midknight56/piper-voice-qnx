# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
from collections import Counter
from contextlib import contextmanager
import errno
import hashlib
import os
from pathlib import Path
import struct
import subprocess
import sys
import time
import wave


ROOT = Path("/dev/speech")
CACHE = Path("cache")
ALERT = "The backup pump is on."
MISS = "This alert uses the engine."
BLOCK = 256
ROUNDS = 100


def state():
    try:
        return dict(word.split("=") for word in (ROOT / "ctl").read_text().split())
    except FileNotFoundError:
        return {}


def wait_for(check, label):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if result := check():
            return result
        time.sleep(0.001)
    raise AssertionError(f"no {label}; state {state()}")


@contextmanager
def process(command, **kwargs):
    child = subprocess.Popen(command, **kwargs)
    try:
        yield child
    finally:
        if child.poll() is None:
            child.kill()
            child.wait(timeout=5)


def submit(device, text):
    fd = os.open(ROOT / device, os.O_RDWR)
    try:
        data = (text + "\n").encode()
        assert os.write(fd, data) == len(data)
        receipt = os.read(fd, 32)
        assert receipt.endswith(b"\n") and int(receipt) > 0, receipt
        return int(receipt)
    finally:
        os.close(fd)


def create_bank():
    clip = CACHE / "pump.wav"
    with wave.open(str(clip), "wb") as audio:
        audio.setparams((1, 2, 22050, 0, "NONE", "not compressed"))
        audio.writeframes(struct.pack("<h", 12000) * BLOCK)
    digest = hashlib.sha256(clip.read_bytes()).hexdigest()
    (CACHE / "bank.tsv").write_text(f"{digest}\t{clip.name}\t{ALERT}\n")


def fill_cache():
    assert os.stat(CACHE).st_dev != os.stat(".").st_dev, "cache is not a separate volume"
    info = os.statvfs(CACHE)
    assert info.f_blocks * info.f_frsize <= 24 * 1024 * 1024, "unexpected cache size"
    try:
        with (CACHE / "fill").open("wb", buffering=0) as target:
            chunk = bytes(65536)
            for _ in range(info.f_blocks * info.f_frsize // len(chunk) + 2):
                target.write(chunk)
            os.fsync(target.fileno())
            page = bytes(info.f_frsize)
            for _ in range(len(chunk) // len(page) + 1):
                target.write(page)
                os.fsync(target.fileno())
    except OSError as error:
        assert error.errno == errno.ENOSPC, error
    else:
        raise AssertionError("cache accepted writes past its capacity")
    # Force reload to read a missing source. The old verified sound must stay usable.
    (CACHE / "pump.wav").unlink()
    try:
        with (ROOT / "ctl").open("wb", buffering=0) as control:
            control.write(b"reload alerts\n")
    except OSError as error:
        assert error.errno == errno.ENOENT, error
    else:
        raise AssertionError("missing sound was accepted on reload")
    print("PASS T8 cache reached ENOSPC and incomplete reload was refused")


class Ledger:
    def __init__(self, events):
        self.events = events
        self.accepted = {}
        self.started = set()
        self.ended = {}
        self.rejected = Counter()
        self.engine_down = 0

    def attempt(self, device, text):
        try:
            request = submit(device, text)
        except OSError as error:
            assert error.errno in (errno.ENOSPC, errno.ENODEV), (device, error)
            self.rejected[device, error.errno] += 1
            return None
        assert request not in self.accepted, f"duplicate receipt {request}"
        self.accepted[request] = device, text
        return request

    def drain(self):
        while True:
            try:
                kind, request, reason = map(int, os.read(self.events, 64).split())
            except BlockingIOError:
                return True
            if kind == 4:
                assert request == reason == 0
                self.engine_down += 1
            elif kind == 3:
                assert request == reason == 0
            elif kind == 1:
                assert request in self.accepted and request not in self.started
                assert request not in self.ended and reason == 0
                self.started.add(request)
            else:
                assert kind == 2 and request in self.accepted and request not in self.ended
                assert reason in (1, 2, 4), (request, reason)
                self.ended[request] = reason

    def idle(self):
        wait_for(lambda: self.drain() and state().get("idle") == "1", "idle")
        self.drain()
        assert self.accepted.keys() == self.ended.keys(), sorted(set(self.accepted) - set(self.ended))


def run_load(ledger):
    for index in range(ROUNDS):
        with process(["./t7-engine"], stdin=subprocess.PIPE):
            wait_for(lambda: state().get("engine") == "1", "engine restart")
            normal = ledger.attempt("say", "Hold the engine while the line fills.")
            assert normal
            wait_for(lambda: ledger.drain() and normal in ledger.started, "first speech block")
            for _ in range(40):
                ledger.attempt("say", "The line is busy.")
                ledger.drain()
            for _ in range(20):
                ledger.attempt("alert", MISS)
                ledger.drain()
        wait_for(lambda: ledger.drain() and ledger.engine_down == index + 1, "engine stop")
        if index == 0:
            fill_cache()
        for _ in range(13):
            assert ledger.attempt("alert", ALERT)
            ledger.idle()
        for _ in range(13):
            assert ledger.attempt("say", "The engine is off.") is None
            assert ledger.attempt("alert", MISS) is None
        ledger.idle()


def main():
    create_bank()
    env = dict(os.environ, QV_ALERT_BANK=str((CACHE / "bank.tsv").resolve()))
    with open("service.log", "wb") as log, process(
        ["./qvoice", "--wav", "speech.wav"], env=env, stderr=log
    ):
        wait_for(lambda: state().get("engine") == "0" and
                 Path("/dev/name/local/qvoice.engine").exists(), "speech service")
        fd = os.open(ROOT / "events", os.O_RDONLY | os.O_NONBLOCK)
        try:
            ledger = Ledger(fd)
            run_load(ledger)
        finally:
            os.close(fd)

    assert len(ledger.accepted) + ledger.rejected.total() == 10000
    assert ledger.engine_down == ROUNDS
    cached = {request for request, value in ledger.accepted.items() if value == ("alert", ALERT)}
    assert len(cached) == ROUNDS * 13
    assert all(ledger.ended[request] == 1 and request in ledger.started for request in cached)
    with wave.open("speech.wav", "rb") as audio:
        assert audio.readframes(audio.getnframes()).count(struct.pack("<h", 12000) * BLOCK) == len(cached)
    assert ledger.rejected["alert", errno.ENOSPC] and ledger.rejected["say", errno.ENOSPC]
    alerts = [request for request, (device, _) in ledger.accepted.items() if device == "alert"]
    endings = Counter(ledger.ended[request] for request in alerts)
    for (device, code), count in sorted(ledger.rejected.items()):
        print(f"T8 rejected {device}, {errno.errorcode[code]}: {count}")
    print(f"T8 alert ends: {endings[1]} complete, {endings[4]} engine unavailable")
    print(f"PASS T8 10000 attempts, {len(alerts)} accepted alert IDs accounted for, "
          f"{ROUNDS} restarts, no hang")


if __name__ == "__main__":
    if sys.flags.optimize:
        raise SystemExit("T8 needs assertions enabled.")
    main()

# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
import hashlib
import os
from pathlib import Path
import signal
import struct
import subprocess
import sys
import time
import wave


HOME = Path("/opt/qvoice")
RUN = Path("/dev/shmem")
DEV = Path("/dev/speech")
ALERT = "The backup pump is on."


def require(condition, message):
    if not condition:
        raise SystemExit(f"FAIL T9 boot: {message}")


def wait_for(check, message, seconds=20):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if result := check():
            return result
        time.sleep(0.1)
    require(False, message)


def fixture(folder):
    clip = folder / "alert.wav"
    with wave.open(str(clip), "wb") as audio:
        audio.setparams((1, 2, 22050, 0, "NONE", "not compressed"))
        audio.writeframes(struct.pack("<h", 16000) * 2048)
    digest = hashlib.sha256(clip.read_bytes()).hexdigest()
    (folder / "bank.tsv").write_text(f"{digest}\t{clip.name}\t{ALERT}\n")


def read_event(events):
    try:
        return os.read(events, 64).decode().strip()
    except BlockingIOError:
        return None


def probe():
    require(not (RUN / "qvoice-before-reboot").exists(), "reboot marker is still present")
    print("PASS guest rebooted")
    wait_for((DEV / "say").exists, "speech device missing after reboot")
    receipt = RUN / "qvoice-ready"
    wait_for(receipt.exists, "ready line did not finish")
    heading, request, started, ended = receipt.read_text().splitlines()
    require(heading == "Speech ready" and request.isdecimal() and int(request) > 0,
            "bad ready request")
    require(started == f"1 {request} 0" and ended == f"2 {request} 1", "bad ready events")
    print("PASS speech service started at boot without a login")
    with wave.open(str(HOME / "speech.wav"), "rb") as audio:
        require(audio.getnframes() > 0 and any(audio.readframes(audio.getnframes())),
                "ready line has no sound samples")
    print(f'PASS "{heading}", request ID {request}, started {started}, finished {ended}')

    engine = int(subprocess.check_output(["pidin", "-p", "qvoice-engine", "-F", "%a"]).split()[-1])
    events = os.open(DEV / "events", os.O_RDONLY | os.O_NONBLOCK)
    try:
        os.kill(engine, signal.SIGSTOP)
        alert = subprocess.check_output([str(HOME / "speechctl"), "alert", ALERT], text=True).strip()
        for expected in (f"1 {alert} 0", f"2 {alert} 1"):
            require(wait_for(lambda: read_event(events), "no saved alert event", 5) == expected,
                    "wrong saved alert event")
        print(f"PASS verified alert bank loaded, alert ID {alert} finished with engine paused")
    finally:
        os.kill(engine, signal.SIGCONT)
        os.close(events)


if __name__ == "__main__":
    if len(sys.argv) == 2:
        fixture(Path(sys.argv[1]))
    else:
        probe()

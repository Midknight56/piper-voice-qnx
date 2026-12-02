# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
import errno
import hashlib
import os
from pathlib import Path
import pwd
import struct
import subprocess
import sys
import time
import wave

ROOT = "/dev/speech"
ALERT = "The backup pump is on."
MISS = "This alert uses the engine."
NORMAL = "This is a long sentence and it is still playing when the alert arrives."
BLOCK = 256
RATE = 22050
BANK = Path("bank.tsv")
OUTPUT = Path("speech.wav")


def until(check, name):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if result := check():
            return result
        time.sleep(0.001)
    raise AssertionError(f"no {name}")


def state():
    try:
        record = Path(f"{ROOT}/ctl").read_text()
    except FileNotFoundError:
        return {}
    return dict(word.split("=") for word in record.split())


def submit(device, sentence):
    fd = os.open(f"{ROOT}/{device}", os.O_RDWR)
    try:
        line = (sentence + "\n").encode()
        assert os.write(fd, line) == len(line)
        receipt = os.read(fd, 32)
        assert receipt.endswith(b"\n") and int(receipt) > 0, receipt
        assert os.read(fd, 32) == b""
        return int(receipt)
    finally:
        os.close(fd)


def event(fd, kind, request, reason):
    def next_record():
        try:
            return os.read(fd, 64)
        except BlockingIOError:
            return None

    expected = f"{kind} {request} {reason}\n".encode()
    actual = until(next_record, expected.decode().strip())
    assert actual == expected, (expected, actual)


def frames():
    return (OUTPUT.stat().st_size - 44) // 2


def samples(start):
    with wave.open(str(OUTPUT), "rb") as wav:
        assert (wav.getnchannels(), wav.getsampwidth(), wav.getframerate()) == (1, 2, RATE)
        wav.setpos(start)
        return struct.unpack("<256h", wav.readframes(BLOCK))


def must_error(expected, action):
    try:
        action()
    except OSError as error:
        assert error.errno == expected, error
    else:
        raise AssertionError(f"expected error {expected}")


def bank(sample, corrupt=False):
    audio = Path(f"entry{sample}.wav")
    with wave.open(str(audio), "wb") as wav:
        wav.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        wav.writeframes(struct.pack("<h", sample) * BLOCK)
    digest = "0" * 64 if corrupt else hashlib.sha256(audio.read_bytes()).hexdigest()
    stage = BANK.with_suffix(".new")
    stage.write_text(f"{digest}\t{audio}\t{ALERT}\n", encoding="utf-8")
    stage.replace(BANK)


def reload_alerts():
    line = b"reload alerts\n"
    with open(f"{ROOT}/ctl", "wb", buffering=0) as control:
        assert control.write(line) == len(line)


def denied():
    user = pwd.getpwnam("qnxuser")
    assert user.pw_uid != os.geteuid()
    pid = os.fork()
    if not pid:
        try:
            os.setgroups([])
            os.setgid(user.pw_gid)
            os.setuid(user.pw_uid)
            with open(f"{ROOT}/say", "wb", buffering=0):
                pass
            must_error(errno.EACCES, lambda: os.open(f"{ROOT}/alert", os.O_RDWR))
            must_error(errno.EACCES, reload_alerts)
        except (AssertionError, OSError) as error:
            print(f"Denied caller check: {error}", file=sys.stderr, flush=True)
            os._exit(1)
        os._exit(0)
    assert os.waitpid(pid, 0)[1] == 0, "denied caller"


def check_alert(fd, start, value):
    alert = submit("alert", ALERT)
    event(fd, 1, alert, 0)
    event(fd, 2, alert, 1)
    event(fd, 3, 0, 0)
    assert frames() == start + BLOCK
    assert samples(start) == (value,) * BLOCK
    return alert


def check_cut(engine, fd, count):
    for attempt in range(count):
        before = frames()
        interrupted = submit("say", NORMAL)
        event(fd, 1, interrupted, 0)
        edge = before + BLOCK
        until(lambda: frames() == edge, "first speech block")
        assert state().get("active") == str(interrupted), "speech ended before the alert"
        try:
            alert = submit("alert", ALERT)
        except OSError as error:
            raise AssertionError(
                f"attempt {attempt + 1}, active speech ID {interrupted}, "
                f"alert write unavailable (errno {error.errno})"
            ) from None
        event(fd, 2, interrupted, 2)
        event(fd, 1, alert, 0)
        event(fd, 2, alert, 1)
        event(fd, 3, 0, 0)
        assert frames() == edge + BLOCK
        block = samples(edge)
        assert 12000 <= block[0] <= 13000 and block[64:] == (12000,) * (BLOCK - 64), block[:64]
        if not attempt:
            print(f"PASS first alert sample {edge}, value {block[0]}, cut ID {interrupted}", flush=True)
        engine.stdin.write(b"x")
        engine.stdin.flush()
    print(f"PASS next block starts the cached alert in {count} of {count} attempts", flush=True)


def run(count):
    bank(12000)
    env = dict(os.environ, QV_ALERT_BANK=str(BANK.resolve()))
    with open("service.log", "wb") as log:
        service = subprocess.Popen(["./qvoice", "--wav", str(OUTPUT)], env=env, stderr=log)
        engine = None
        try:
            until(lambda: state().get("engine") == "0", "speech control")
            until(lambda: os.path.exists("/dev/name/local/qvoice.engine"), "speech engine endpoint")
            engine = subprocess.Popen(["./t7-engine"], stdin=subprocess.PIPE)
            until(lambda: state().get("engine") == "1", "running speech engine")
            fd = os.open(f"{ROOT}/events", os.O_RDONLY | os.O_NONBLOCK)
            try:
                check_cut(engine, fd, count)
                start = frames()
                miss = submit("alert", MISS)
                event(fd, 1, miss, 0)
                event(fd, 2, miss, 1)
                event(fd, 3, 0, 0)
                assert frames() == start + BLOCK and samples(start) == (3000,) * BLOCK
                print("PASS uncached alert uses the engine", flush=True)
                engine.terminate()
                engine.wait()
                event(fd, 4, 0, 0)
                must_error(errno.ENODEV, lambda: submit("alert", MISS))
                start = frames()
                alert = check_alert(fd, start, 12000)
                print(f"PASS engine stopped, alert ID {alert}, first sample {start}", flush=True)
                bank(14000)
                reload_alerts()
                check_alert(fd, frames(), 14000)
                bank(16000, corrupt=True)
                must_error(errno.EINVAL, reload_alerts)
                check_alert(fd, frames(), 14000)
                print("PASS invalid replacement keeps the verified bank", flush=True)
                denied()
                print("PASS caller denied at open and on reload", flush=True)
            finally:
                os.close(fd)
        finally:
            for process in (engine, service):
                if process is not None and process.poll() is None:
                    process.terminate()
                    process.wait(timeout=3)


if __name__ == "__main__":
    assert sys.flags.optimize == 0, "T7 needs assertions enabled"
    try:
        run(int(sys.argv[1]))
    except (AssertionError, OSError) as error:
        raise SystemExit(f"FAIL T7 {error}") from None

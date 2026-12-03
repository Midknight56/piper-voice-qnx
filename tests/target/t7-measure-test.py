# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
from pathlib import Path
from runpy import run_path
from array import array
import os
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
from unittest import TestCase, main


measure = run_path(str(Path(__file__).with_name("t7-measure.py")))
request_bounds = measure["request_bounds"]
capture_bounds = measure["capture_bounds"]
summary = measure["summary"]


class MeasureTest(TestCase):
    def test_converted_saved_alert_keeps_all_parts(self):
        alert = run_path(str(Path(__file__).with_name("t7-alert.py")))
        markers = alert["SAVED_WAVE_LEVELS"]
        raw = bytes(2048) + b"".join(struct.pack("<h", level) * 256 for level in markers) + bytes(2048)
        converted = subprocess.check_output(
            ["sox", "-D", "-t", "raw", "-L", "-b", "16", "-e", "signed-integer",
             "-c", "1", "-r", "22050", "-", "-t", "raw", "-", "rate", "44100"],
            input=raw,
        )
        audio = array("h")
        audio.frombytes(converted)
        if sys.byteorder != "little":
            audio.byteswap()
        parts, span = alert["check_saved_alert"](audio, 512)
        self.assertEqual(parts, 24)
        self.assertLessEqual(abs(span - len(markers) * 512), 12)

    def test_saved_alert_rejects_missing_and_repeated_parts(self):
        alert = run_path(str(Path(__file__).with_name("t7-alert.py")))
        levels = alert["SAVED_LEVELS"]
        check = alert["check_saved_alert"]
        width = 512
        # The whole saved alert: lead part, numbered parts, guard part.
        parts = [[value] * width for value in alert["SAVED_WAVE_LEVELS"]]
        clip = [sample for part in parts for sample in part]
        self.assertEqual(check(clip, width), (len(levels), len(parts) * width))
        # Drop numbered part 9, or play part 8 twice.
        for altered in (parts[:9] + parts[10:], parts[:9] + parts[8:]):
            audio = [sample for part in altered for sample in part]
            with self.assertRaisesRegex(AssertionError, "saved alert"):
                check(audio, width)

    def test_capture_bytes_are_visible_while_the_writer_is_open(self):
        with TemporaryDirectory() as name:
            directory = Path(name)
            library = directory / "capture.so"
            subprocess.run(
                ["cc", "-Wall", "-Wextra", "-Werror", "-fPIC", "-shared",
                 str(Path(__file__).with_name("t7-capture.c")), "-ldl", "-o", str(library)],
                check=True,
            )
            code = """
import ctypes
import os

lib = ctypes.CDLL(None)
lib.fopen64.restype = ctypes.c_void_p
lib.fputc.argtypes = (ctypes.c_int, ctypes.c_void_p)
lib.fclose.argtypes = (ctypes.c_void_p,)
for name, size in ((b"capture.wav", 1), (b"other.wav", 0)):
    stream = lib.fopen64(name, b"wb")
    assert stream
    assert lib.fputc(42, stream) == 42
    assert os.stat(name).st_size == size, name
    assert lib.fclose(stream) == 0
"""
            env = dict(os.environ, LD_PRELOAD=str(library), QV_T7_CAPTURE="capture.wav")
            subprocess.run([sys.executable, "-c", code], cwd=directory, env=env, check=True)

    def test_clock_round_trip_bounds_request(self):
        self.assertEqual(request_bounds(110, 118, 121, 100), (103, 111))

    def test_onset_may_cross_capture_reads(self):
        rows = [(100, 120, [1000, 1000, 13000]),
                (120, 140, [12000] * 7 + [0] + [12000] * 4),
                (140, 150, [12000] * 4 + [0, 18000])]
        self.assertEqual(list(capture_bounds(rows)), [(2, 100, 120), (11, 120, 140)])

    def test_request_and_capture_counts_must_match(self):
        with self.assertRaisesRegex(ValueError, "timed alerts"):
            summary([(0, 100)], [], 1)

    def test_latency_uses_the_observed_sample(self):
        self.assertEqual(summary([(0, 1000000)], [(18, 4000000, 5000000)], 1),
                         ([4.0], 1.0))


if __name__ == "__main__":
    main()

# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
import json
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch
import wave

from render import SCENES, check, media, render, validate_take
from session import Session


class FilmTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.take = Path(work.name)
        self.events = [
            [0, "QNX# "],
            [0.1, "uname -a\r\nQNX piper 8.0 x86_64\r\nQNX# "],
            [0.7, "./show opening\r\nSpeech service started\r\n"],
            [2, "Speech started\r\n"],
            [4, "Speech finished\r\nQNX# "],
            [10.2, "./show interrupt\r\nRoutine speech started\r\n"],
            [11.5, "Routine speech interrupted\r\nUrgent alert started\r\n"],
            [13, "Urgent alert finished\r\nQNX# "],
            [22.2, "./show saved\r\nSpeech engine stopped\r\n"],
            [23, "Saved alert started\r\n"],
            [25, "Saved alert finished\r\nQNX# "],
        ]
        self.save_events()
        rate = 8000
        self.limits = [44 + n * rate * 2 for n in (0, 1, 4, 5)]
        (self.take / "audio-offsets.json").write_text(json.dumps(self.limits))
        with wave.open(str(self.take / "device.wav"), "wb") as sink:
            sink.setparams((1, 2, rate, 0, "NONE", "not compressed"))
            sink.writeframes(struct.pack("<hh", 2000, -2000) * (5 * rate // 2))

    def save_events(self):
        (self.take / "terminal.jsonl").write_text(
            "".join(json.dumps(event) + "\n" for event in self.events)
        )

    def test_opening_requires_live_speech_in_first_ten_seconds(self):
        self.events[3][1] = "Still waiting\r\n"
        self.save_events()
        with self.assertRaisesRegex(ValueError, "opening"):
            validate_take(self.take)

    def test_rejects_missing_sound_in_one_scene(self):
        self.limits[2] = self.limits[1]
        (self.take / "audio-offsets.json").write_text(json.dumps(self.limits))
        with self.assertRaisesRegex(ValueError, "interrupt.*audio"):
            validate_take(self.take)

    def test_rejects_out_of_order_terminal_events(self):
        self.events[3][0] = 0.05
        self.save_events()
        with self.assertRaisesRegex(ValueError, "order"):
            validate_take(self.take)

    def test_rejects_blocked_caption_words(self):
        self.events[4][1] += "helper\r\n"
        self.save_events()
        with self.assertRaisesRegex(ValueError, "Blocked"):
            validate_take(self.take)

    def test_render_and_check_with_host_fixture(self):
        render(self.take)
        check(self.take)
        self.assertEqual(len(list((self.take / "film").glob("*.png"))), 3)
        captions = self.take / "film" / "captions.srt"
        original = captions.read_text()
        captions.write_text(original.replace("00:00:10,000", "00:00:11,000", 1))
        with self.assertRaisesRegex(ValueError, "Captions"):
            check(self.take)
        captions.write_text(original)
        movie = self.take / "film" / "piper-speech.mp4"
        source = movie.rename(movie.with_name("original.mp4"))
        media("ffmpeg", "-i", source, "-vf", "drawbox=color=black:t=fill",
              "-threads", 2, "-c:a", "copy", movie)
        with self.assertRaisesRegex(ValueError, "Video frame"):
            check(self.take)

    def test_recorder_keeps_timed_shell_lines_and_skips_sign_in(self):
        local = self.take / "shell.py"
        local.write_text(
            "import sys, time\n"
            "print('Guest sign in: ', end='', flush=True)\n"
            "assert input() == 'qnxuser'\n"
            "while True:\n"
            "    line = input('QNX# ')\n"
            "    if line == 'exit': break\n"
            "    print(line + '\\r\\n', end='', flush=True)\n"
            "    print('Captured ', end='', flush=True)\n"
            "    time.sleep(0.02)\n"
            "    print('text\\r\\n', end='', flush=True)\n"
        )
        recorder = Session("unused", self.take)
        recorder.command = ["python3", "-u", str(local)]
        with patch("session.SCENES", [("opening", 1, *SCENES[0][2:])]):
            recorder.run()
        saved = recorder.events
        self.assertEqual(saved[0], [0, "QNX# "])
        self.assertIn("./show opening\r\n", [line for _, line in saved])
        self.assertEqual([line for _, line in saved].count("Captured text\r\n"), 2)
        self.assertNotIn("qnxuser", str(saved))


if __name__ == "__main__":
    unittest.main()

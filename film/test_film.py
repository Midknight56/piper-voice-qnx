# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
import json
from io import StringIO
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch
import wave

from PIL import Image, ImageColor

from render import COLUMNS, SCENES, STRIP, THEME, Terminal, check, media, render, validate_take
from session import Session

with patch.object(sys, "path", [str(Path(__file__).resolve().parents[1] /
                                    "src/service/qnx/tests"), *sys.path]):
    import guest


class TerminalTest(unittest.TestCase):
    def test_long_line_wraps_between_words(self):
        terminal = Terminal()
        words = " ".join(["pressure"] * 20)
        terminal.feed(words + "\r\n")
        rows = ["".join(cells).rstrip() for cells in terminal.lines if "".join(cells).strip()]
        self.assertGreater(len(rows), 1)
        self.assertTrue(all(len(row) <= COLUMNS for row in rows))
        self.assertTrue(all(word == "pressure" for row in rows for word in row.split()))


class GuestTest(unittest.TestCase):
    def test_interruption_prints_commands_receipts_and_raw_events(self):
        output = StringIO()
        with (patch("sys.stdout", output), patch("guest.wait_state"),
              patch("guest.state", return_value={"active": 7}),
              patch("guest.time.sleep"),
              patch("guest.time.monotonic", side_effect=(10, 10.1, 11.3, 11.31, 12.3, 12.31)),
              patch("guest.os.open", return_value=8), patch("guest.os.close"),
              patch("guest.select.poll") as poll,
              patch("guest.os.read", side_effect=(b"1 7 0\n", b"2 7 2\n", b"1 8 0\n",
                                                  b"2 8 1\n", b"3 0 0\n")),
              patch("guest.open", create=True) as device_open):
            poll.return_value.poll.return_value = [(8, 1)]
            device = device_open.return_value.__enter__.return_value
            device.write.side_effect = len
            device.read.side_effect = (b"7\n", b"8\n")
            guest.interrupt()
        self.assertEqual(output.getvalue().splitlines(), [
            f'echo "{guest.ROUTINE}" > /dev/speech/say',
            "Request ID: 7",
            "+100 ms  1 7 0  routine started",
            f'echo "{guest.ALERT}" > /dev/speech/alert',
            "Request ID: 8",
            "+1300 ms  2 7 2  routine stopped",
            "+1310 ms  1 8 0  alert started",
            "+2300 ms  2 8 1  alert finished",
            "+2310 ms  3 0 0  queue empty",
        ])
        self.assertEqual([call.args for call in device_open.call_args_list],
                         [("/dev/speech/say", "r+b"), ("/dev/speech/alert", "r+b")])
        self.assertEqual([call.args[0] for call in device.write.call_args_list],
                         [(guest.ROUTINE + "\n").encode(), (guest.ALERT + "\n").encode()])


class FilmTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.take = Path(work.name)
        self.events = [
            [0, "QNX# "],
            [0.1, "uname -a\r\nQNX piper 8.0 x86_64\r\nQNX# "],
            [0.7, './show opening\r\necho "Pressure check ready." > /dev/speech/say\r\n'],
            [1, "Request ID: 5\r\n"],
            [2, "+1300 ms  1 5 0  speech started\r\n"],
            [4, "+3300 ms  2 5 1  speech finished\r\n+3300 ms  3 0 0  queue empty\r\nQNX# "],
            [10.2, f'./show interrupt\r\necho "{guest.ROUTINE}" > /dev/speech/say\r\n'
                   'Request ID: 7\r\n+40 ms  1 7 0  routine started\r\n'],
            [11.4, f'echo "{guest.ALERT}" > /dev/speech/alert\r\nRequest ID: 8\r\n'],
            [11.9, "+1330 ms  2 7 2  routine stopped\r\n+1340 ms  1 8 0  alert started\r\n"],
            [13, "+2800 ms  2 8 1  alert finished\r\n+2800 ms  3 0 0  queue empty\r\nQNX# "],
            [22.2, "./show saved\r\n+10 ms  4 0 0  engine stopped\r\n"
                   f'echo "{guest.ALERT}" > /dev/speech/alert\r\nRequest ID: 9\r\n'],
            [23, "+800 ms  1 9 0  saved alert started\r\n"],
            [25, "+2800 ms  2 9 1  saved alert finished\r\n+2800 ms  3 0 0  queue empty\r\nQNX# "],
            [31.2, f'./show priority\r\necho "{guest.ROUTINE}" > /dev/speech/say\r\n'
                   'Request ID: 10\r\n+40 ms  1 10 0  routine started\r\n'],
            [31.3, f'echo "{guest.QUEUED}" > /dev/speech/say\r\nRequest ID: 11\r\n'
                   "Queue: routine speech waiting\r\n"],
            [31.4, f'echo "{guest.ALERT}" > /dev/speech/alert\r\nRequest ID: 12\r\n'
                   '+240 ms  2 10 2  routine stopped\r\n+250 ms  1 12 0  alert started\r\n'],
            [33, "+1800 ms  2 12 1  alert finished\r\n+1810 ms  1 11 0  queued speech started\r\n"],
            [34, "+2800 ms  2 11 1  queued speech finished\r\n+2800 ms  3 0 0  queue empty\r\nQNX# "],
        ]
        self.save_events()
        rate = 8000
        self.limits = [44 + n * rate * 2 for n in (0, 1, 4, 5, 7)]
        (self.take / "audio-offsets.json").write_text(json.dumps(self.limits))
        with wave.open(str(self.take / "device.wav"), "wb") as sink:
            sink.setparams((1, 2, rate, 0, "NONE", "not compressed"))
            for level, frames in ((2000, rate), (3000, rate), (0, rate // 4),
                                  (12000, 7 * rate // 4), (2000, rate), (3000, 2 * rate)):
                sink.writeframes(struct.pack("<h", level) * frames)

    def save_events(self):
        (self.take / "terminal.jsonl").write_text(
            "".join(json.dumps(event) + "\n" for event in self.events)
        )

    def test_last_seven_seconds_require_live_priority_proof(self):
        self.assertEqual(SCENES[-1][:2], ("priority", 7))
        original = self.events
        for line in ("Queue: routine speech waiting\r\n",
                     "+240 ms  2 10 2  routine stopped\r\n",
                     "+1810 ms  1 11 0  queued speech started\r\n"):
            with self.subTest(line=line):
                self.events = [[moment, chunk.replace(line, "")] for moment, chunk in original]
                self.save_events()
                with self.assertRaisesRegex(ValueError, "priority"):
                    validate_take(self.take)

    def test_last_scene_requires_its_own_sound(self):
        self.limits[-1] = self.limits[-2]
        (self.take / "audio-offsets.json").write_text(json.dumps(self.limits))
        with self.assertRaisesRegex(ValueError, "priority.*audio"):
            validate_take(self.take)

    def test_opening_requires_live_speech_in_first_ten_seconds(self):
        for line in ('echo "Pressure check ready." > /dev/speech/say\r\n',
                     "Request ID: 5\r\n", "+1300 ms  1 5 0  speech started\r\n"):
            with self.subTest(line=line):
                original = [entry.copy() for entry in self.events]
                self.events = [[moment, text.replace(line, "")] for moment, text in original]
                self.save_events()
                with self.assertRaisesRegex(ValueError, "opening"):
                    validate_take(self.take)
                self.events = original

    def test_cut_requires_the_returned_routine_id_and_forward_times(self):
        for replacement in ("+1330 ms  2 6 2", "+1350 ms  2 7 2"):
            with self.subTest(stop=replacement):
                original = self.events[8][1]
                self.events[8][1] = original.replace("+1330 ms  2 7 2", replacement)
                self.save_events()
                with self.assertRaisesRegex(ValueError, "interrupt"):
                    validate_take(self.take)
                self.events[8][1] = original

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
        self.events[4][1] += "ffmpeg\r\n"
        self.save_events()
        with self.assertRaisesRegex(ValueError, "Blocked"):
            validate_take(self.take)

    def test_render_and_check_with_host_fixture(self):
        render(self.take)
        check(self.take)
        self.assertEqual({path.stem for path in (self.take / "film").glob("*.png")},
                         {"opening", "interrupt", "saved", "priority"})
        with Image.open(self.take / "film" / "interrupt.png") as picture:
            strip = picture.crop(STRIP)
            cut = ImageColor.getrgb(THEME["accent"])
            waveform = ImageColor.getrgb(THEME["second"])
            markers = [x for x in range(strip.width) if strip.getpixel((x, 60)) == cut]
            self.assertTrue(markers)
            self.assertAlmostEqual(markers[-1] / strip.width, 0.5, places=2)
            heights = [sum(strip.getpixel((x, y)) == waveform for y in range(strip.height))
                       for x in (100, 540, 900)]
            self.assertGreater(heights[0], heights[1])
            self.assertGreater(heights[2], heights[0])
        with Image.open(self.take / "film" / "opening.png") as picture:
            self.assertNotIn(cut, picture.crop(STRIP).getdata())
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

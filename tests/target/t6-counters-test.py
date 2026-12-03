# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
from pathlib import Path
from runpy import run_path
from unittest import TestCase, main

trace = run_path(str(Path(__file__).with_name("t6_pcm_trace.py")))


class CounterTest(TestCase):
    def counter(self, submitted, returned, errors=0):
        return trace["parse_counters"](
            "vsnd-info 0.1 example\n"
            f"vsnd-info 0.1 counters submitted={submitted} returned_ok={returned} returned_error={errors} "
            "dma_interrupts=50 prepares=2 bytes_submitted=8000 device_rate=44100 period_bytes=2016 "
            "period_frames=252 buffer_frames=1008\n"
        )

    def test_submitted_and_returned_periods_match_played_frames(self):
        self.assertEqual(trace["check_counters"](1, self.counter(4, 4), self.counter(8, 8),
                                                 504, 126, 22050), 4)

    def test_first_clip_can_set_up_the_device_period(self):
        before = self.counter(0, 0)
        before["period_frames"] = 0
        self.assertEqual(trace["check_counters"](1, before, self.counter(4, 4),
                                                 504, 126, 22050), 4)

    def test_rejects_missing_and_extra_periods(self):
        for submitted in (7, 9):
            with self.assertRaisesRegex(ValueError, "expected 4"):
                trace["check_counters"](1, self.counter(4, 4), self.counter(submitted, submitted),
                                        504, 126, 22050)

    def test_rejects_errors_and_unreturned_periods(self):
        for after in (self.counter(8, 7), self.counter(8, 8, 1)):
            with self.assertRaisesRegex(ValueError, "completion"):
                trace["check_counters"](1, self.counter(4, 4), after, 504, 126, 22050)

    def test_rejects_a_missing_counter_line(self):
        with self.assertRaisesRegex(ValueError, "counter line"):
            trace["parse_counters"]("vsnd-info 0.1 example\n")


if __name__ == "__main__":
    main()

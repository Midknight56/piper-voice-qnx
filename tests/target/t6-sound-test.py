# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright 2026 Adrian Ferguson
from array import array
import random
import unittest

from t6_sound import compare


class SoundPathTest(unittest.TestCase):
    def setUp(self):
        rng = random.Random(6)
        self.audio = array('h', (rng.randrange(-12000, 12000) for _ in range(22050)))
        self.silence = array('h', [0]) * 1400

    def test_matches_after_leading_and_trailing_silence(self):
        result = compare(self.audio, self.silence + self.audio + self.silence, 22050)
        self.assertTrue(result.passed)
        self.assertEqual(result.correlation, 1)
        self.assertEqual(result.level, 1)

    def test_rejects_volume_change(self):
        quieter = array('h', (value // 2 for value in self.audio))
        result = compare(self.audio, quieter, 22050)
        self.assertGreater(result.correlation, 0.99)
        self.assertFalse(result.passed)

    def test_rejects_an_inserted_gap(self):
        with_gap = self.audio[:9000] + self.silence + self.audio[9000:]
        self.assertFalse(compare(self.audio, with_gap, 22050).passed)


if __name__ == '__main__':
    unittest.main(verbosity=2)

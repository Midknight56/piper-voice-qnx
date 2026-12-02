from pathlib import Path
import re
import unittest

EVIDENCE = Path(__file__).resolve().parent
REPORT = EVIDENCE.with_suffix(".md")


class VoiceEvidence(unittest.TestCase):
    def test_inventory_and_selection(self):
        self.assertTrue(REPORT.is_file(), "Voice evidence report is missing")
        report = REPORT.read_text(encoding="utf-8")
        voice_rows = re.findall(
            r"^\| (en_(?:US|GB)-[\w-]+-(?:medium|low)) \|.*"
            r"\| [\d,]+ \| (?:FREE FOR ANY USE|NOT FOR COMMERCIAL USE|"
            r"RESEARCH ONLY|UNCLEAR) \|$", report, re.MULTILINE
        )
        expected = (EVIDENCE / "voice-ids.txt").read_text().splitlines()
        self.assertTrue(expected)
        self.assertCountEqual(voice_rows, expected)
        for role in ("Default", "Backup"):
            voice = re.search(rf"^{role} voice is `([^\x60]+)`\.", report, re.MULTILINE)
            self.assertIsNotNone(voice, role)
            self.assertRegex(report, rf"(?m)^\| {re.escape(voice[1])} \|.*FREE FOR ANY USE \|$")
            for filename in (voice[1] + ".onnx", voice[1] + ".onnx.json"):
                self.assertRegex(report, rf"https://\S+/{re.escape(filename)}\) \| [\d,]+ \| `[a-f0-9]{{64}}`")
        self.assertRegex(report, r"`audio.sample_rate`")
        self.assertRegex(report, r"`espeak.voice`")


if __name__ == "__main__":
    unittest.main()

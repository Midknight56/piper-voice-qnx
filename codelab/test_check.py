import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


CODELAB = Path(__file__).resolve().parent
CHECK = CODELAB / "check.py"
SAMPLE = """summary: Test speech.
id: example
categories: qnx, audio
tags: beginner, audio
status: Published
published: 2026-12-02
authors: Adrian Ferguson

# Example

## Try speech

Duration: 01:00

Read the [build guide](../../../BUILD.md#build-the-service).
Open [the source][source].

[source]: https://example.com/docs

```bash
bash tools/qvm down piper-voice-qnx-g1
```
"""


class CodelabCheckTest(unittest.TestCase):
    def check(self, content):
        with tempfile.TemporaryDirectory(dir=CODELAB) as folder:
            path = Path(folder) / "example" / "example.md"
            path.parent.mkdir()
            path.write_text(content, encoding="utf-8")
            return subprocess.run(
                [sys.executable, str(CHECK), str(path)],
                capture_output=True,
                text=True,
            )

    def test_accepts_complete_lab(self):
        run = self.check(SAMPLE)
        self.assertEqual(run.returncode, 0, run.stderr)

    def test_rejects_invalid_lab(self):
        cases = (
            ("", "missing metadata"),
            (SAMPLE.replace("authors: Adrian Ferguson\n", ""), "authors"),
            (SAMPLE.replace("id: example", "id: other"), "id"),
            (SAMPLE.replace("beginner, audio", "beginner, advanced"), "difficulty"),
            (SAMPLE.replace("Duration: 01:00", "A missing duration."), "Duration"),
            (SAMPLE + "\n## Another step\n\nNo duration here.\n", "Duration"),
            (SAMPLE.replace("../../../BUILD.md", "../../../missing.md"), "missing.md"),
            (SAMPLE.replace("https://example.com/docs", "../../../missing.md"), "missing.md"),
            (SAMPLE + "\nA ready-to-play file.\n", "dash between words"),
            (SAMPLE + "\nWritten by Clau" + "de.\n", "forbidden name"),
            (SAMPLE + "\nWritten by l2-" + "sol-b.\n", "forbidden name"),
            (SAMPLE + "\nWritten by lane 2.\n", "forbidden name"),
            (SAMPLE + "\nWritten by `l2-" + "sol-b`.\n", "forbidden name"),
            (SAMPLE.replace("Duration: 01:00", "Duration: 01:60"), "Duration"),
            (SAMPLE.replace("Duration: 01:00", "<!--\nDuration: 01:00\n-->"), "Duration"),
        )
        for content, diagnostic in cases:
            with self.subTest(diagnostic=diagnostic):
                run = self.check(content)
                self.assertEqual(run.returncode, 1, run.stderr)
                self.assertIn(diagnostic, run.stderr)


if __name__ == "__main__":
    unittest.main()

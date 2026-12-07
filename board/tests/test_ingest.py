"""Tests for the ingest write path."""

import sys
import tempfile
import unittest
from pathlib import Path

BOARD = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BOARD))

import ingest  # noqa: E402
from test_witness import capture  # noqa: E402


class Ingest(unittest.TestCase):
    def test_rewrites_the_record_and_copies_the_capture(self):
        with tempfile.TemporaryDirectory() as tmp:
            topic = Path(tmp) / "labs" / "lab" / "topic"
            (topic / "record").mkdir(parents=True)
            (topic / "README.md").write_text(
                "# topic\n\n"
                "target:    t\n"
                "commit:    old\n"
                "expected:  e\n"
                "observed:  old\n"
                "adapter:   witness\n"
                "artifact:  record/capture.bin\n",
                encoding="utf-8",
            )
            built = Path(tmp) / "capture.bin"
            built.write_bytes(capture([(10, 1, 0x4D, 0)], total=1))

            observed = ingest.ingest(topic, built, "abc123")

            text = (topic / "README.md").read_text(encoding="utf-8")
            self.assertIn("commit:    abc123", text)
            self.assertIn("observed:  " + observed, text)
            self.assertTrue(observed.startswith("PASS cycles="))
            self.assertEqual((topic / "record" / "capture.bin").read_bytes(), built.read_bytes())


if __name__ == "__main__":
    unittest.main()

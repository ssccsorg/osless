"""Tests for the ingest write path."""

import sys
import tempfile
import unittest
from pathlib import Path

BOARD = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BOARD))

import ingest  # noqa: E402
from test_witness import capture  # noqa: E402


def topic_with(tmp, text):
    topic = Path(tmp) / "labs" / "lab" / "topic"
    (topic / "record").mkdir(parents=True)
    (topic / "README.md").write_text(text, encoding="utf-8")
    return topic


class Ingest(unittest.TestCase):
    def test_rewrites_the_record_and_copies_the_capture(self):
        with tempfile.TemporaryDirectory() as tmp:
            topic = topic_with(
                tmp,
                "# topic\n\n"
                "target:    t\n"
                "commit:    old\n"
                "expected:  e\n"
                "observed:  old\n"
                "adapter:   witness\n"
                "artifact:  record/capture.bin\n",
            )
            built = Path(tmp) / "capture.bin"
            built.write_bytes(capture([(10, 1, 0x4D, 0)], total=1))

            observed = ingest.ingest(topic, built, "abc123")

            text = (topic / "README.md").read_text(encoding="utf-8")
            self.assertIn("commit:    abc123", text)
            self.assertIn("observed:  " + observed, text)
            self.assertTrue(observed.startswith("PASS cycles="))
            self.assertEqual((topic / "record" / "capture.bin").read_bytes(), built.read_bytes())

    def test_ingest_leaves_the_other_view_alone(self):
        with tempfile.TemporaryDirectory() as tmp:
            topic = topic_with(
                tmp,
                "# topic\n\n"
                "commit:    first\n"
                "expected:  e1\n"
                "observed:  o1\n"
                "adapter:   witness\n"
                "artifact:  record/first.bin\n"
                "\n"
                "The same contract, on a board:\n"
                "\n"
                "commit:    second\n"
                "expected:  e2\n"
                "observed:  o2\n"
                "adapter:   witness\n"
                "artifact:  record/second.bin\n",
            )
            built = Path(tmp) / "second.bin"
            built.write_bytes(capture([(10, 1, 0x4D, 0)], total=1))

            observed = ingest.ingest(topic, built, "abc123")

            text = (topic / "README.md").read_text(encoding="utf-8")
            self.assertIn("commit:    first\n", text)
            self.assertIn("observed:  o1\n", text)
            self.assertIn("commit:    abc123\n", text)
            self.assertIn("observed:  " + observed, text)
            self.assertEqual((topic / "record" / "second.bin").read_bytes(), built.read_bytes())
            self.assertFalse((topic / "record" / "first.bin").exists())

    def test_ingest_leaves_a_claim_alone(self):
        with tempfile.TemporaryDirectory() as tmp:
            topic = topic_with(
                tmp,
                "# topic\n\n"
                "view:      question\n"
                "expected:  the answer is 4\n"
                "\n"
                "One run answers it:\n"
                "\n"
                "commit:    old\n"
                "expected:  the answer is 4\n"
                "observed:  old\n"
                "adapter:   witness\n"
                "artifact:  record/capture.bin\n",
            )
            built = Path(tmp) / "capture.bin"
            built.write_bytes(capture([(10, 1, 0x4D, 0)], total=1))

            observed = ingest.ingest(topic, built, "abc123")

            text = (topic / "README.md").read_text(encoding="utf-8")
            self.assertIn("expected:  the answer is 4\n", text)
            self.assertIn("observed:  " + observed, text)
            self.assertIn("view:      question\n", text)

    def test_a_capture_that_names_no_view_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            topic = topic_with(
                tmp,
                "# topic\n\n"
                "commit:    old\n"
                "expected:  e\n"
                "observed:  o\n"
                "adapter:   witness\n"
                "artifact:  record/capture.bin\n",
            )
            built = Path(tmp) / "other.bin"
            built.write_bytes(capture([(10, 1, 0x4D, 0)], total=1))
            with self.assertRaises(ValueError):
                ingest.ingest(topic, built, "abc123")


if __name__ == "__main__":
    unittest.main()

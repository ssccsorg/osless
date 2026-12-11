"""Tests for the lab space projection index."""

import sys
import tempfile
import unittest
from pathlib import Path

BOARD = Path(__file__).resolve().parents[1]
REPO = BOARD.parent
FIXTURES = BOARD / "tests" / "fixtures"
sys.path.insert(0, str(BOARD))

import project  # noqa: E402


class Blocks(unittest.TestCase):
    def test_reads_the_block(self):
        fields = project.records(
            "# One\n\n"
            "target:    qemu-riscv64-virt\n"
            'expected:  prints "ok" on uart0\n'
            "observed:  hangs before uart init\n"
        )[0]
        self.assertEqual(fields["target"], "qemu-riscv64-virt")
        self.assertEqual(fields["observed"], "hangs before uart init")

    def test_reads_the_view_name(self):
        fields = project.records(
            "view:      silicon\n"
            "target:    LFE5U-25F-6BG256C\n"
            "expected:  the chain replays\n"
            "observed:  the chain replays\n"
        )[0]
        self.assertEqual(fields["view"], "silicon")

    def test_needs_observed(self):
        self.assertEqual(project.records("expected: only this\n"), [])

    def test_ignores_prose(self):
        self.assertEqual(project.records("The expected value is unknown.\n"), [])

    def test_two_runs_are_two_blocks(self):
        held = project.records(
            "target:    one\n"
            "expected:  e1\n"
            "observed:  o1\n"
            "\n"
            "A second run:\n"
            "\n"
            "target:    two\n"
            "expected:  e2\n"
            "observed:  o2\n"
        )
        self.assertEqual([fields["observed"] for fields in held], ["o1", "o2"])

    def test_a_later_block_does_not_fill_a_missing_key(self):
        held = project.records(
            "target:    one\n"
            "expected:  e1\n"
            "observed:  o1\n"
            "\n"
            "A second run:\n"
            "\n"
            "target:    two\n"
            "expected:  e2\n"
            "observed:  o2\n"
            "adapter:   witness\n"
        )
        self.assertEqual(len(held), 2)
        self.assertNotIn("adapter", held[0])

    def test_a_blank_line_ends_a_block(self):
        held = project.records(
            "target:    one\n"
            "expected:  e1\n"
            "observed:  o1\n"
            "\n"
            "verdict:   pass\n"
        )
        self.assertEqual(len(held), 1)
        self.assertNotIn("verdict", held[0])

    def test_an_observation_without_an_expectation_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp) / "labs" / "a" / "b"
            directory.mkdir(parents=True)
            (directory / "README.md").write_text("observed:  o\n", encoding="utf-8")
            with self.assertRaises(ValueError):
                project.scan(tmp)

    def test_a_block_keeps_the_lines_it_spans(self):
        text = "# One\n\ntarget:    t\nexpected:  e\nobserved:  o\n"
        block = project.blocks(text)[0]
        self.assertEqual(block["start"], 2)
        self.assertEqual(block["end"], 5)


class Scan(unittest.TestCase):
    def setUp(self):
        self.entries = project.scan(FIXTURES)

    def test_record_flag(self):
        by_id = {item["id"]: item for item in self.entries}
        self.assertEqual(
            sorted(by_id),
            [
                "alpha/one",
                "alpha/two",
                "beta/pair",
                "beta/pair#2",
                "delta/ask",
                "epsilon/answered",
                "epsilon/answered#2",
                "gamma/open",
            ],
        )
        self.assertTrue(by_id["alpha/one"]["record"])
        self.assertFalse(by_id["alpha/two"]["record"])

    def test_a_claim_is_a_view_with_no_run(self):
        ask = next(item for item in self.entries if item["id"] == "delta/ask")
        self.assertTrue(ask["claim"])
        self.assertFalse(ask["record"])
        self.assertEqual(ask["expected"], "the oscillator starts within 2 ms of reset")

    def test_a_run_is_not_a_claim(self):
        one = next(item for item in self.entries if item["id"] == "alpha/one")
        self.assertFalse(one["claim"])

    def test_a_run_names_the_claim_it_answers(self):
        bench = next(item for item in self.entries if item["id"] == "epsilon/answered")
        self.assertTrue(bench["record"])
        self.assertEqual(bench["answers"], "question")
        question = next(item for item in self.entries if item["id"] == "epsilon/answered#2")
        self.assertTrue(question["claim"])
        self.assertEqual(question["view"], "question")

    def test_a_topic_is_one_perspective_with_its_views(self):
        views = [item for item in self.entries if item["topic_id"] == "beta/pair"]
        self.assertEqual([item["projection"] for item in views], [1, 2])
        self.assertEqual({item["projections"] for item in views}, {2})
        self.assertEqual([item["target"] for item in views], ["qemu-riscv64-virt", "LFE5U-25F-6BG256C"])

    def test_a_topic_without_a_record_is_one_view(self):
        two = next(item for item in self.entries if item["id"] == "alpha/two")
        self.assertEqual(two["projection"], 1)
        self.assertEqual(two["projections"], 1)

    def test_deterministic(self):
        self.assertEqual(project.build(FIXTURES, "c"), project.build(FIXTURES, "c"))

    def test_real_labs_keep_every_topic(self):
        ids = [item["id"] for item in project.scan(REPO)]
        self.assertIn("metasmile/execution-witness", ids)


if __name__ == "__main__":
    unittest.main()

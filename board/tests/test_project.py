"""Tests for the board projection index."""

import sys
import unittest
from pathlib import Path

BOARD = Path(__file__).resolve().parents[1]
REPO = BOARD.parent
FIXTURES = BOARD / "tests" / "fixtures"
sys.path.insert(0, str(BOARD))

import project  # noqa: E402


class ParseRecord(unittest.TestCase):
    def test_reads_the_block(self):
        fields = project.parse_record(
            "# One\n\n"
            "target:    qemu-riscv64-virt\n"
            'expected:  prints "ok" on uart0\n'
            "observed:  hangs before uart init\n"
        )
        self.assertEqual(fields["target"], "qemu-riscv64-virt")
        self.assertEqual(fields["observed"], "hangs before uart init")

    def test_needs_observed(self):
        self.assertIsNone(project.parse_record("expected: only this\n"))

    def test_ignores_prose(self):
        self.assertIsNone(project.parse_record("The expected value is unknown.\n"))


class Scan(unittest.TestCase):
    def test_record_flag(self):
        by_id = {item["id"]: item for item in project.scan(FIXTURES)}
        self.assertEqual(sorted(by_id), ["alpha/one", "alpha/two"])
        self.assertTrue(by_id["alpha/one"]["record"])
        self.assertFalse(by_id["alpha/two"]["record"])

    def test_deterministic(self):
        self.assertEqual(project.build(FIXTURES, "c"), project.build(FIXTURES, "c"))

    def test_real_labs_keep_every_topic(self):
        ids = [item["id"] for item in project.scan(REPO)]
        self.assertIn("metasmile/execution-witness", ids)


if __name__ == "__main__":
    unittest.main()

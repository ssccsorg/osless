"""Tests for the witness capture adapter."""

import struct
import sys
import tempfile
import unittest
from pathlib import Path

BOARD = Path(__file__).resolve().parents[1]
REPO = BOARD.parent
sys.path.insert(0, str(BOARD))

from adapters import witness  # noqa: E402
import project  # noqa: E402
import render  # noqa: E402


def capture(events, total=0, order=0, balance=0, mask=0, deadline=0, phases=((16, 16, 0, 0),) * 4):
    report = bytearray(160)
    report[0:4] = b"W1TN"
    report[8:16] = total.to_bytes(8, "little")
    report[40:42] = order.to_bytes(2, "little")
    report[42:44] = balance.to_bytes(2, "little")
    report[44:46] = mask.to_bytes(2, "little")
    report[48:52] = deadline.to_bytes(4, "little")
    for index, phase in enumerate(phases):
        begin = 96 + index * 8
        report[begin:begin + 8] = struct.pack("<HHHH", *phase)
    dump = bytearray(b"D\x01" + len(events).to_bytes(2, "big"))
    for cycle, number, tag, flags in events:
        dump += cycle.to_bytes(8, "little")
        dump.append((flags << 4) | number)
        dump.append(tag)
    dump += b"\x00\x00\x00\x00"
    return bytes(report) + bytes(dump)


class Parse(unittest.TestCase):
    def test_reads_the_report_and_the_dump(self):
        parsed = witness.parse(capture([(10, 1, 0x4D, 0), (20, 2, 0x4E, 0)], total=1100))
        self.assertEqual(parsed["total"], 1100)
        self.assertEqual(parsed["events"], [(10, 1, 0x4D, 0), (20, 2, 0x4E, 0)])
        self.assertEqual(parsed["phases"][0], (16, 16, 0, 0))

    def test_refuses_a_capture_without_a_dump(self):
        with self.assertRaises(ValueError):
            witness.parse(b"\x00" * 200)


class Run(unittest.TestCase):
    def test_lines_carry_the_events_and_the_gate(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "capture.bin"
            path.write_bytes(capture([(10, 1, 0x4D, 0), (20, 2, 0x4E, 0)], total=2))
            lines = witness.run_lines({}, path, "lab__topic")
        self.assertIn("fact e10 10 lab__topic/event", lines)
        self.assertIn("measured events 2 events lab__topic/report", lines)
        self.assertIn("intent verify e20 check-gate", lines)
        self.assertIn("conclude verify pass", lines)

    def test_real_capture(self):
        entry = next(one for one in project.scan(REPO) if one["id"] == "metasmile/execution-witness")
        text = render.run_text(entry, REPO)
        self.assertIn("measured events 1100 events metasmile__execution-witness/report", text)
        self.assertIn("fact e", text)
        self.assertIn("conclude verify pass", text)


if __name__ == "__main__":
    unittest.main()

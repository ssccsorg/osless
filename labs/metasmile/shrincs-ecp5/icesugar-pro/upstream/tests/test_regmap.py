"""
The signer's page and records have one definition, `host/regmap.py`:
the headers the RTL includes and the document must be what it writes,
the page's words must not overlap, and the record code must agree with
it.
"""
import os
import unittest

from host import records, regmap

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class Regmap(unittest.TestCase):
    def test_the_generated_files_are_the_generator_s(self):
        for path, make in regmap.FILES:
            with open(os.path.join(ROOT, path)) as fh:
                self.assertEqual(fh.read(), make(), path)

    def test_the_page_s_words_do_not_overlap_and_fit(self):
        taken = {}
        for name, offset, words, *_ in regmap.REGS:
            self.assertEqual(offset % 4, 0, name)
            for at in range(offset, offset + 4 * words, 4):
                self.assertNotIn(at, taken, f"{name} and {taken.get(at)}")
                self.assertLess(at, 256, name)
                taken[at] = name

    def test_records(self):
        self.assertEqual(records.crc8(b"123456789", 0), 0xF4)          # the published check value of this CRC-8
        self.assertEqual(regmap.REQUEST_BYTES, 40)
        message = bytes(range(32))
        r = records.request(message, 0xBEEF, stateless=True)
        self.assertEqual((len(r), r[:32], r[32], r[33], r[34:36], r[36:39]), (40, message, 1, 0, b"\xef\xbe", bytes(3)))
        self.assertEqual(records.crc8(r[:-1], regmap.CRC_REQUEST), r[-1])
        self.assertNotEqual(regmap.CRC_REQUEST, regmap.CRC_RESPONSE)   # a request can never pass for a response
        # A response: made here as the device makes it, and taken apart again.
        body = (7).to_bytes(2, "little") + bytes([regmap.SIGNED | regmap.STATELESS, 0]) + bytes(4) + (3).to_bytes(2, "little") + b"abc"
        whole = body + bytes([records.crc8(body, regmap.CRC_RESPONSE)])
        got = records.response(whole)
        self.assertEqual((got.tag, got.signed, got.refused, got.stateless, got.counter, got.signature),
                         (7, True, False, True, 0, b"abc"))
        self.assertEqual(records.response_length(whole[:10]), len(whole))
        # Refused: one that is short, one bit wrong anywhere, neither or both of signed and refused.
        self.assertIsNone(records.response(whole[:-1]))
        for at in range(len(whole)):
            bad = bytearray(whole)
            bad[at] ^= 0x04
            self.assertIsNone(records.response(bytes(bad)), at)
        for result in (0, regmap.SIGNED | regmap.REFUSED):
            body = bytes(2) + bytes([result, 0]) + bytes(6)
            self.assertIsNone(records.response(body + bytes([records.crc8(body, regmap.CRC_RESPONSE)])))
        refusal = bytes(2) + bytes([regmap.REFUSED | regmap.NO_LEAF, 0]) + bytes(6)
        got = records.response(refusal + bytes([records.crc8(refusal, regmap.CRC_RESPONSE)]))
        self.assertEqual((got.refused, got.causes, got.signature), (True, {regmap.NO_LEAF}, b""))


if __name__ == "__main__":
    unittest.main()

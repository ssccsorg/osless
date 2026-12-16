"""
Checks a key's backup as text and what recovers a key from it
(`host/recover.py`). Recovery against a device is in
`tests/test_owner.py`: a key made by the card image, its seed shown,
and the recovered key's stateless signature the device's own.
"""
import unittest

from host import recover


class Backup(unittest.TestCase):
    def test_the_backup_as_text(self):
        seed = bytes(range(100, 148))
        text = recover.backup_string(seed, 0, 255)
        self.assertEqual(len(text.replace(" ", "")), 108)
        self.assertEqual(recover.parse_backup(text), (seed, 0, 255))
        self.assertEqual(recover.parse_backup("  " + text.upper().replace(" ", "") + "\n"), (seed, 0, 255))
        digits = text.replace(" ", "")
        for at in (0, 50, 97, 99, 107):                  # the seed, the tree, the checksum itself
            wrong = digits[:at] + ("0" if digits[at] != "0" else "1") + digits[at + 1:]
            with self.assertRaisesRegex(recover.BadBackup, "checksum"):
                recover.parse_backup(wrong)
        for bad in ("", digits[:-2], digits + "00", "x" * 108):
            with self.assertRaises(recover.BadBackup):
                recover.parse_backup(bad)
        with self.assertRaises(recover.BadBackup):       # a tree the reference does not make a key for
            recover.recover_key(seed, 7, 3)

    def test_nothing_here_signs_with_a_counter(self):
        # A key outside the device signs stateless only. The module offers nothing that takes a counter.
        own = [n for n, v in vars(recover).items() if callable(v) and getattr(v, "__module__", "") == recover.__name__]
        self.assertEqual([n for n in own if "sign" in n], ["sign_stateless"])
        self.assertNotIn("counter", recover.sign_stateless.__code__.co_varnames)


if __name__ == "__main__":
    unittest.main()

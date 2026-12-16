"""
The table of message words (`rtl/sf_words.v`) is a generated file: it
must be what `rtl/gen_words.py` writes, and the step numbers the
generator uses must be the circuit's. (That the words are the right
ones is checked where it counts: tests/test_rtl.py compares every block
the hardware compresses with the model's.)
"""
import importlib.util
import os
import re
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location("gen_words", os.path.join(ROOT, "rtl", "gen_words.py"))
gen_words = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen_words)


class Words(unittest.TestCase):
    def test_the_files_are_the_generator_s(self):
        for name, steps in gen_words.FILES:
            with open(os.path.join(ROOT, "rtl", name + ".v")) as fh:
                self.assertEqual(fh.read(), gen_words.generate(name, steps)[0], name)

    def test_step_numbers_are_the_circuit_s(self):
        with open(os.path.join(ROOT, "rtl", "msg_hash.v")) as fh:
            text = fh.read()
        for name, code in gen_words.STEPS.items():
            found = re.findall(r"\b%s = 5'd(\d+)" % name, text)
            self.assertEqual(found, [str(code)], name)

    def test_the_key_memory_s_layout_is_the_circuit_s(self):
        # Where each field sits in the key memory: the roots and the message by the
        # circuit's constants, and the others by a key's bytes going in in order.
        text = ""
        for name in ("msg_hash.v", "key_port.v", "key_mem.v"):
            with open(os.path.join(ROOT, "rtl", name)) as fh:
                text += fh.read()
        for name, field in (("KM_SL_ROOT", "sl_root"), ("KM_SF_ROOT", "sf_root"), ("KM_MSG", "msg"), ("KM_DG", "dg"), ("KM_RND", "rnd")):
            found = re.findall(r"\b%s = \d'd(\d+)" % name, text)
            self.assertEqual(found, [str(gen_words.MEMORY[field][0])], name)
        self.assertEqual((gen_words.MEMORY["sk_prf"][0], gen_words.MEMORY["pk_seed"][0]), (16 // 4, 32 // 4))
        self.assertEqual(gen_words.MEMORY["sl_root"][0], 48 // 4)
        self.assertEqual(gen_words.MEMORY["sf_root"][0], (66 + 2) // 4)      # two bytes skipped before it

    def test_no_hash_here_reads_the_secret_seed(self):
        # The message's hashes have nothing of the secret seed in them, and the table must not
        # send them to its words either (0 to 3) when a message word needs nothing from the
        # memory: what is read sits in a register for a clock. (The table used to say word 0.)
        with open(os.path.join(ROOT, "rtl", "sf_words.v")) as fh:
            read = set(int(n) for n in re.findall(r"\bma = 6'd(\d+)", fh.read()))
        self.assertTrue(read)
        self.assertEqual(read & {0, 1, 2, 3}, set())

    def test_block_counts_and_lengths(self):
        # How many blocks each hash is, and the length each ends with: the
        # circuit's `last_blk` and the model's count of compressions rest on these.
        _, blocks = gen_words.generate()
        self.assertEqual(blocks, {"T_HI": 3, "T_HO": 2, "T_DI": 2, "T_DO": 2, "T_GRIND_H": 1,
                                  "T_SHI": 3, "T_SHO": 2, "T_SDI": 2, "T_SDO": 2})
        for step, bits in (("T_HI", 139 * 8), ("T_HO", 96 * 8), ("T_DI", 107 * 8), ("T_DO", 73 * 8),
                           ("T_GRIND_H", (64 + 52) * 8),
                           ("T_SHI", 130 * 8), ("T_SHO", 96 * 8), ("T_SDI", 98 * 8), ("T_SDO", 68 * 8)):
            tail = gen_words.padded(step)[-64:]
            self.assertEqual(int("".join(str(b[1]) for b in tail), 2), bits, step)


if __name__ == "__main__":
    unittest.main()

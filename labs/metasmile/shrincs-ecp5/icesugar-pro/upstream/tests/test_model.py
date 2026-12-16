"""
Checks the signing model (`model/sf_sign.py`) against the draft's
reference implementation (`ref/shrincs-bip/impl/shrincs.py`).

Stateful signing is deterministic, so the model's signature must equal
the reference signer's byte for byte, for every state counter of small
keys and for chosen counters of the largest. Deterministic: every key
and message comes from a fixed seed.
"""
import dataclasses
import hashlib
import os
import random
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "ref", "shrincs-bip"))

from impl import shrincs as ref                  # noqa: E402
from model import sf_sign, sha256c               # noqa: E402

LEAF = 32 + 32 * 15 + 9          # compressions to make one leaf: secrets, chain steps, compressing the tips


def make_key(rng, depth, shape=sf_sign.UNBALANCED):
    """(secret key, public key) in the reference's form. The stateless
    root is random: the stateful path only binds it into the message, and
    making a real one costs 300 thousand hashes."""
    sk_seed, sk_prf, pk_seed, sl_root = (rng.randbytes(16) for _ in range(4))
    sf_root = ref.fxmss_node(sk_seed, 0, ref.FXMSS_HEIGHT, pk_seed, shape == sf_sign.BALANCED, depth)
    return sk_seed + sk_prf + pk_seed + sl_root + bytes([shape, depth]) + sf_root, pk_seed + sl_root + sf_root


class Sha256(unittest.TestCase):
    def test_against_hashlib(self):
        rng = random.Random(1)
        for n in list(range(0, 130)) + [511, 512, 513, 1000]:
            data = rng.randbytes(n)
            digest, count = sha256c.digest_from(sha256c.IV, 0, data)
            self.assertEqual(digest, hashlib.sha256(data).digest())
            self.assertEqual(count, (n + 9 + 63) // 64)


class Signing(unittest.TestCase):
    def check(self, seckey, pubkey, prepared, message, counter, trace=False):
        want = ref.shrincs_sign(message, b"", seckey, counter, None)
        self.assertNotIsInstance(want, ref.Err)
        lines = [] if trace else None
        got = sf_sign.sign(seckey, message, counter, prepared, lines)
        self.assertEqual(got.status, sf_sign.SIGNED)
        self.assertEqual(got.signature, want, (seckey[65], counter))
        self.assertNotEqual(want[0], ref.FXMSS_HEIGHT)                 # the stateful path, not the fallback
        self.assertTrue(ref.shrincs_verify(message, got.signature, b"", pubkey))
        if trace:
            self.assertEqual(len(lines), got.compressions)            # the per-key midstate is prepare's
        # The randomizer and digest, the grinding, every chain to its top, the tips, and the fold to the root.
        depth = seckey[65]
        leaf_depth = depth if counter == depth else counter + 1
        self.assertEqual(got.compressions, 9 + got.grind_tries + 32 + 480 + 9 + leaf_depth)
        return got

    def test_every_signature_of_small_keys(self):
        rng = random.Random(0x5349474E)
        for depth in (1, 2, 3, 6, 31):
            seckey, pubkey = make_key(rng, depth)
            prepared = sf_sign.prepare(seckey)
            self.assertTrue(prepared.ok)
            for counter in range(depth + 1):
                self.check(seckey, pubkey, prepared, rng.randbytes(32), counter, trace=depth <= 3)

    def test_the_largest_key(self):
        rng = random.Random(0x323535)
        seckey, pubkey = make_key(rng, 255)
        prepared = sf_sign.prepare(seckey)
        self.assertTrue(prepared.ok)
        # 256 leaves, 255 spine nodes and the per-key midstate. The draft's
        # table has 133,326 for a signer that keeps nothing.
        self.assertEqual(prepared.compressions, 256 * LEAF + 255 + 1)
        costs = []
        for counter in (0, 1, 2, 7, 63, 64, 128, 200, 253, 254, 255):
            costs.append(self.check(seckey, pubkey, prepared, rng.randbytes(32), counter).compressions)
        self.assertTrue(530 < min(costs) and max(costs) < 1300, costs)

    def test_a_key_from_the_reference_key_generator(self):
        seed = hashlib.sha256(b"signer model key").digest() + hashlib.sha256(b"signer model key 2").digest()[:16]
        seckey, pubkey = ref.shrincs_keygen(seed, bytes([ref.FXMSS_SHAPE_UNBALANCED, 6]))
        prepared = sf_sign.prepare(seckey)
        for counter in (0, 3, 6):
            self.check(seckey, pubkey, prepared, bytes([counter]) * 32, counter)

    def test_traced_and_fast_paths_agree(self):
        rng = random.Random(7)
        seckey, _ = make_key(rng, 4)
        message = rng.randbytes(32)
        prepared = sf_sign.prepare(seckey)
        self.assertEqual(prepared, sf_sign.prepare(seckey, []))
        for counter in range(5):
            fast = sf_sign.sign(seckey, message, counter, prepared)
            self.assertEqual(fast, sf_sign.sign(seckey, message, counter, prepared, []))
            self.assertEqual(fast, sf_sign.sign(seckey, message, counter))        # prepared there: the same

    def test_same_message_same_counter_same_signature(self):
        # No randomness enters: signing the same message twice in the same
        # state gives the same bytes, which is what makes a repeat harmless.
        rng = random.Random(8)
        seckey, _ = make_key(rng, 3)
        message = rng.randbytes(32)
        self.assertEqual(sf_sign.sign(seckey, message, 1).signature, sf_sign.sign(seckey, message, 1).signature)
        self.assertNotEqual(sf_sign.sign(seckey, message, 1).signature, sf_sign.sign(seckey, message, 2).signature)


class Prepare(unittest.TestCase):
    def test_every_node_is_the_reference_s(self):
        rng = random.Random(0x524F4F54)
        for depth in (1, 2, 5, 31):
            seckey, _ = make_key(rng, depth)
            sk_seed, pk_seed = seckey[0:16], seckey[32:48]
            lines = []
            made = sf_sign.prepare(seckey, lines)
            self.assertTrue(made.ok)
            self.assertEqual(made.compressions, (depth + 1) * LEAF + depth + 1)
            self.assertEqual(len(lines), made.compressions)
            self.assertEqual((sorted(made.leaves), sorted(made.spine)), (list(range(1, depth + 1)),) * 2)
            for k in range(1, depth + 1):
                height = ref.FXMSS_HEIGHT - k
                self.assertEqual(made.leaves[k], ref.fxmss_node(sk_seed, 1, height, pk_seed, False, depth), (depth, k))
                self.assertEqual(made.spine[k], ref.fxmss_node(sk_seed, 0, height, pk_seed, False, depth), (depth, k))

    def test_a_key_whose_root_is_not_its_tree_s(self):
        rng = random.Random(0x57524F4E)
        seckey, _ = make_key(rng, 4)
        for bit in (0, 77, 127):
            wrong = bytearray(seckey)
            wrong[66 + bit // 8] ^= 0x80 >> (bit % 8)
            made = sf_sign.prepare(bytes(wrong))
            self.assertFalse(made.ok, bit)
            for prepared in (made, None):
                got = sf_sign.sign(bytes(wrong), bytes(32), 1, prepared)
                self.assertEqual((got.status, got.signature), (sf_sign.FAILED, b""))

    def test_keys_it_has_no_tree_for(self):
        rng = random.Random(0x4E4F4E45)
        seckey, _ = make_key(rng, 3)
        self.assertIsNone(sf_sign.prepare(seckey[:64] + bytes([0, 0]) + seckey[66:]))
        self.assertIsNone(sf_sign.prepare(seckey[:64] + bytes([sf_sign.BALANCED, 3]) + seckey[66:]))


class CheckedBeforeRelease(unittest.TestCase):
    """A node of the prepared tree that has gone wrong must not get into
    a signature: every node of the path given out is folded up to the
    root first. Each node is damaged in turn, and each signature either
    does not have it in its path, and is the reference's, or is not made."""

    def test_every_node_every_signature(self):
        rng = random.Random(0x44414D)
        depth = 6
        seckey, _ = make_key(rng, depth)
        good = sf_sign.prepare(seckey)
        message = rng.randbytes(32)
        made = refused = 0
        for which in ("leaves", "spine"):
            for k in range(1, depth + 1):
                nodes = dict(getattr(good, which))
                nodes[k] = bytes([nodes[k][0] ^ 0x10]) + nodes[k][1:]
                bad = dataclasses.replace(good, **{which: nodes})
                for counter in range(depth + 1):
                    index, leaf_depth = sf_sign.leaf_for(depth, counter)
                    # A signature's path: the leaves above its own, and, unless
                    # it is the bottom leaf's, the spine node beside it. The
                    # bottom leaf's also has the leaf beside it.
                    if which == "spine":
                        in_path = index == 1 and k == leaf_depth
                    else:
                        in_path = k < leaf_depth or (index == 0 and k == leaf_depth)
                    got = sf_sign.sign(seckey, message, counter, bad)
                    if in_path:
                        self.assertEqual((got.status, got.signature), (sf_sign.FAILED, b""), (which, k, counter))
                        refused += 1
                    else:
                        self.assertEqual(got.signature, ref.shrincs_sign(message, b"", seckey, counter, None))
                        made += 1
        self.assertTrue(refused > 20 and made > 40, (refused, made))


class Refusals(unittest.TestCase):
    def test_a_used_up_key_is_refused(self):
        rng = random.Random(9)
        for depth in (1, 5):
            seckey, _ = make_key(rng, depth)
            for counter in (depth + 1, depth + 2, 2 ** 40):
                got = sf_sign.sign(seckey, bytes(32), counter)
                self.assertEqual((got.status, got.signature), (sf_sign.EXHAUSTED, b""))
                # The reference falls back to the stateless path there.
                self.assertIsNone(ref.shrincs_sf_leaf_select(seckey[64:66], counter))
            self.assertIsNotNone(ref.shrincs_sf_leaf_select(seckey[64:66], depth))

    def test_a_key_with_no_stateful_tree(self):
        rng = random.Random(10)
        seckey = rng.randbytes(64) + bytes([0, 0]) + rng.randbytes(16)
        self.assertEqual(sf_sign.sign(seckey, bytes(32), 0).status, sf_sign.EXHAUSTED)
        self.assertIsNone(ref.shrincs_sf_leaf_select(bytes([0, 0]), 0))

    def test_what_is_not_done_is_said(self):
        rng = random.Random(11)
        seckey, _ = make_key(rng, 3)
        self.assertEqual(sf_sign.sign(seckey, bytes(31), 0).status, sf_sign.UNSUPPORTED)
        balanced = seckey[:64] + bytes([sf_sign.BALANCED, 3]) + seckey[66:]
        self.assertEqual(sf_sign.sign(balanced, bytes(32), 0).status, sf_sign.UNSUPPORTED)


class RedProof(unittest.TestCase):
    """The comparison must be able to fail: a signer wrong in one small
    way must not pass `Signing.check`."""

    def test_wrong_signers_are_noticed(self):
        rng = random.Random(12)
        seckey, pubkey = make_key(rng, 3)
        message = rng.randbytes(32)
        want = ref.shrincs_sign(message, b"", seckey, 1, None)
        saved = (sf_sign.CONSTANT_SUM, sf_sign.CHAIN_TOP, sf_sign.SF_WOTS_C_PRF)
        try:
            for name, value in (("CONSTANT_SUM", 239), ("CHAIN_TOP", 14), ("SF_WOTS_C_PRF", 20)):
                setattr(sf_sign, name, value)
                self.assertNotEqual(sf_sign.sign(seckey, message, 1).signature, want, name)
                sf_sign.CONSTANT_SUM, sf_sign.CHAIN_TOP, sf_sign.SF_WOTS_C_PRF = saved
        finally:
            sf_sign.CONSTANT_SUM, sf_sign.CHAIN_TOP, sf_sign.SF_WOTS_C_PRF = saved
        self.assertEqual(sf_sign.sign(seckey, message, 1).signature, want)


if __name__ == "__main__":
    unittest.main()

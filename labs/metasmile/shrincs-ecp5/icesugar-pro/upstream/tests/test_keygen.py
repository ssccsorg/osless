"""
Checks the key generation model (`model/keygen.py`) against the draft's
reference implementation: the same secret and public key from the same
seed, and the draft's own count of the work.
"""
import random
import unittest

from tests import test_model as tm
from model import keygen, sf_sign

ref = tm.ref


class Keygen(unittest.TestCase):
    def test_keys_are_the_reference_s(self):
        rng = random.Random(0x4B47)
        for depth in (1, 2, 31, 255):
            seed = rng.randbytes(48)
            want = ref.shrincs_keygen(seed, bytes([ref.FXMSS_SHAPE_UNBALANCED, depth]))
            got = keygen.keygen(seed, sf_sign.UNBALANCED, depth)
            self.assertEqual((got.seckey, got.pubkey), want, depth)
            # A key made here signs, and the reference verifier accepts.
            made = sf_sign.sign(got.seckey, bytes(32), depth)
            self.assertTrue(ref.shrincs_verify(bytes(32), made.signature, b"", got.pubkey))

    def test_the_work_is_the_draft_s(self):
        # The draft's table of key generation costs; the midstate is one more.
        seed = bytes(range(48))
        self.assertEqual(keygen.keygen(seed, 0, 255).compressions, 425982 + 1)
        self.assertEqual(keygen.keygen(seed, 0, 31).compressions, 309054 + 1)

    def test_smaller_stateless_trees(self):
        # The tests of the hardware use small trees: they must be the
        # reference's too. And every compression is spelled out.
        rng = random.Random(0x534D)
        for height in (1, 2, 3, 5):
            seed = rng.randbytes(48)
            trace = []
            got = keygen.keygen(seed, 0, 2, trace, height=height)
            want = ref.xmss_node(seed[0:16], 0, height, seed[32:48], ref.SPHX_LAYER_COUNT - 1, 0)
            self.assertEqual(got.seckey[48:64], want, height)
            self.assertEqual(len(trace), got.compressions)
            self.assertEqual(got.compressions, 1 + 2 ** height * 570 + 2 ** height - 1 + 3 * 521 + 2)
            self.assertEqual(got, keygen.keygen(seed, 0, 2, height=height))        # traced or not: the same

    def test_trees_it_does_not_make(self):
        seed = bytes(48)
        self.assertIsNone(keygen.keygen(seed, sf_sign.BALANCED, 4))
        self.assertIsNone(keygen.keygen(seed, sf_sign.UNBALANCED, 0))

    def test_a_wrong_generator_is_noticed(self):
        seed = bytes(range(48))
        want = ref.shrincs_keygen(seed, bytes([0, 2]))
        saved = (keygen.SL_CHAIN_COUNT, keygen.TOP_LAYER, keygen.SL_WOTS_TW_PRF)
        try:
            for name, value in (("SL_CHAIN_COUNT", 34), ("TOP_LAYER", 3), ("SL_WOTS_TW_PRF", 6)):
                setattr(keygen, name, value)
                self.assertNotEqual(keygen.keygen(seed, 0, 2).pubkey, want[1], name)
                keygen.SL_CHAIN_COUNT, keygen.TOP_LAYER, keygen.SL_WOTS_TW_PRF = saved
        finally:
            keygen.SL_CHAIN_COUNT, keygen.TOP_LAYER, keygen.SL_WOTS_TW_PRF = saved
        self.assertEqual(keygen.keygen(seed, 0, 2).pubkey, want[1])


if __name__ == "__main__":
    unittest.main()

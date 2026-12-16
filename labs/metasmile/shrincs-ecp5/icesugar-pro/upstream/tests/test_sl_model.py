"""
Checks the stateless signing model (`model/sl_sign.py`) against the
draft's reference implementation: the same signature byte for byte, at
the draft's sizes and, for the sizes the hardware's tests use, against
the reference with its tree heights turned down.
"""
import contextlib
import random
import unittest

from tests import test_model as tm
from model import keygen, sf_sign, sl_sign

ref = tm.ref


@contextlib.contextmanager
def reference_sized(sizes):
    """The reference implementation with smaller trees. Its sizes are
    module constants, some derived from others when it is loaded: all of
    them are set here, by the reference's own formulas, and put back."""
    names = ("SPHX_FORS_HEIGHT", "SPHX_XMSS_HEIGHT", "FORS_DIGEST_SIZE", "FORS_SIGNATURE_SIZE",
             "SPHX_XMSS_SIGNATURE_SIZE", "HYPERTREE_SIGNATURE_SIZE", "SPHX_TREE_INDEX_BITS",
             "SPHX_DIGEST_TREE_INDEX_SIZE", "SPHX_DIGEST_LEAF_INDEX_SIZE", "SPHX_DIGEST_PREFIX_SIZE",
             "SPHX_SIGNATURE_SIZE", "SHRINCS_SL_SIGNATURE_SIZE")
    saved = {n: getattr(ref, n) for n in names}
    try:
        ref.SPHX_FORS_HEIGHT, ref.SPHX_XMSS_HEIGHT = sizes.fors_height, sizes.xmss_height
        ref.FORS_DIGEST_SIZE = ref.ceildiv(ref.SPHX_FORS_COUNT * ref.SPHX_FORS_HEIGHT, 8)
        ref.FORS_SIGNATURE_SIZE = 16 * ref.SPHX_FORS_COUNT * (ref.SPHX_FORS_HEIGHT + 1)
        ref.SPHX_XMSS_SIGNATURE_SIZE = ref.WOTS_TW_CHAINS_SIZE + 16 * ref.SPHX_XMSS_HEIGHT
        ref.HYPERTREE_SIGNATURE_SIZE = ref.SPHX_LAYER_COUNT * ref.SPHX_XMSS_SIGNATURE_SIZE
        ref.SPHX_TREE_INDEX_BITS = ref.SPHX_XMSS_HEIGHT * (ref.SPHX_LAYER_COUNT - 1)
        ref.SPHX_DIGEST_TREE_INDEX_SIZE = ref.ceildiv(ref.SPHX_TREE_INDEX_BITS, 8)
        ref.SPHX_DIGEST_LEAF_INDEX_SIZE = ref.ceildiv(ref.SPHX_XMSS_HEIGHT, 8)
        ref.SPHX_DIGEST_PREFIX_SIZE = (ref.FORS_DIGEST_SIZE + ref.SPHX_DIGEST_TREE_INDEX_SIZE
                                       + ref.SPHX_DIGEST_LEAF_INDEX_SIZE)
        ref.SPHX_SIGNATURE_SIZE = 16 + ref.FORS_SIGNATURE_SIZE + ref.HYPERTREE_SIGNATURE_SIZE
        ref.SHRINCS_SL_SIGNATURE_SIZE = 1 + ref.SPHX_SIGNATURE_SIZE
        yield
    finally:
        for n, v in saved.items():
            setattr(ref, n, v)


def reference_signature(seckey, message, sizes=sl_sign.Sizes()):
    with reference_sized(sizes):
        return ref.shrincs_sign(message, b"", seckey, None, None)


def reference_accepts(pubkey, message, signature, sizes=sl_sign.Sizes()):
    with reference_sized(sizes):
        return ref.shrincs_verify(message, signature, b"", pubkey)


SMALL = sl_sign.Sizes(fors_height=3, xmss_height=3)


class Stateless(unittest.TestCase):
    def test_the_draft_s_sizes(self):
        rng = random.Random(0x534C)
        key = keygen.keygen(rng.randbytes(48), 0, 2)
        self.assertEqual(sl_sign.Sizes().signature_bytes, 5777)
        self.assertEqual(sl_sign.Sizes().compressions, 1707518)
        for _ in range(2):
            message = rng.randbytes(32)
            got = sl_sign.sign(key.seckey, message)
            self.assertEqual(got.status, sf_sign.SIGNED)
            self.assertEqual(got.signature, reference_signature(key.seckey, message))
            self.assertEqual((len(got.signature), got.compressions), (5777, 1707518))
            self.assertTrue(reference_accepts(key.pubkey, message, got.signature))

    def test_small_trees(self):
        rng = random.Random(0x534D4C)
        for sizes in (SMALL, sl_sign.Sizes(2, 4), sl_sign.Sizes(5, 2), sl_sign.Sizes(8, 1)):
            key = keygen.keygen(rng.randbytes(48), 0, 2, height=sizes.xmss_height)
            for _ in range(4):
                message = rng.randbytes(32)
                trace = []
                got = sl_sign.sign(key.seckey, message, trace, sizes)
                self.assertEqual(got.signature, reference_signature(key.seckey, message, sizes), sizes)
                self.assertTrue(reference_accepts(key.pubkey, message, got.signature, sizes), sizes)
                self.assertEqual((len(trace), len(got.signature)), (sizes.compressions, sizes.signature_bytes))
                self.assertEqual(got, sl_sign.sign(key.seckey, message, None, sizes))     # traced or not: the same

    def test_the_patched_reference_is_put_back(self):
        before = (ref.SPHX_FORS_HEIGHT, ref.SPHX_XMSS_HEIGHT, ref.SHRINCS_SL_SIGNATURE_SIZE)
        with reference_sized(SMALL):
            self.assertEqual(ref.SHRINCS_SL_SIGNATURE_SIZE, SMALL.signature_bytes)
        self.assertEqual((ref.SPHX_FORS_HEIGHT, ref.SPHX_XMSS_HEIGHT, ref.SHRINCS_SL_SIGNATURE_SIZE), before)
        self.assertEqual(before, (13, 9, 5777))

    def test_a_key_whose_stateless_root_is_wrong_gets_no_signature(self):
        rng = random.Random(0x57524F)
        key = keygen.keygen(rng.randbytes(48), 0, 2, height=SMALL.xmss_height)
        wrong = key.seckey[:48] + bytes([key.seckey[48] ^ 1]) + key.seckey[49:]
        got = sl_sign.sign(wrong, rng.randbytes(32), None, SMALL)
        self.assertEqual((got.status, got.signature), (sf_sign.FAILED, b""))

    def test_a_wrong_signer_is_noticed(self):
        rng = random.Random(0x4E4F)
        key = keygen.keygen(rng.randbytes(48), 0, 2, height=SMALL.xmss_height)
        message = rng.randbytes(32)
        want = reference_signature(key.seckey, message, SMALL)
        saved = (sl_sign.SL_FORS_PRF, sl_sign.SL_FORS_ROOTS, sl_sign.FORS_COUNT)
        try:
            for name, value in (("SL_FORS_PRF", 5), ("SL_FORS_ROOTS", 3)):
                setattr(sl_sign, name, value)
                self.assertNotEqual(sl_sign.sign(key.seckey, message, None, SMALL).signature, want, name)
                sl_sign.SL_FORS_PRF, sl_sign.SL_FORS_ROOTS, sl_sign.FORS_COUNT = saved
        finally:
            sl_sign.SL_FORS_PRF, sl_sign.SL_FORS_ROOTS, sl_sign.FORS_COUNT = saved
        self.assertEqual(sl_sign.sign(key.seckey, message, None, SMALL).signature, want)


if __name__ == "__main__":
    unittest.main()

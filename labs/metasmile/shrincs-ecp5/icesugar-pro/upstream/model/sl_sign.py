"""
Stateless SHRINCS signing, written as the hardware's work: a fixed set
of SHA-256 compressions, which the hardware does, these and no others
(side by side where they do not depend on one another, so not in this
order).

The reference is `shrincs_sign` with no state counter, in
`ref/shrincs-bip/`; `tests/test_sl_model.py` holds this model to it byte
for byte (in its default, deterministic mode the stateless signature is
a function of key and message). The stateless path is SLH-DSA with the
draft's parameters:

    randomizer and digest          9 compressions
    a few-time signature (FORS)    10 trees of 2**13 leaves; from each,
                                   the secret of the leaf the digest
                                   picks and the 13 nodes beside its path
    its public key                 the 10 roots compressed
    5 layers of one-time keys      at each layer one tree of 2**9
                                   one-time keys of 35 chains; the key
                                   the indices pick signs the root below
                                   it (first, the few-time public key),
                                   and the 9 nodes beside its path follow

Every tree is computed whole, leaves left to right and joined as soon as
two nodes of a height exist, and what the signature needs is taken as it
goes by: the chain values at the signed positions of the one signing
key, and each node that sits beside the path. So the work does not
depend on the message:

    1 + 9 + 10 x (2 x 8192 + 8191) + 3 + 5 x (512 x 570 + 511) = 1,707,518

compressions, the first of them the per-key midstate, which is computed
here every time: a stateless signature must not need anything prepared
(the draft's table has 1,707,229 on average for its own signer, which
computes the pieces separately). The root of the last tree is the key's
stateless root; a signature is only given out if it comes to that.

`sizes` shrinks the trees for tests of the hardware: the height of the
few-time trees and of the one-time-key trees.
"""
from dataclasses import dataclass

from . import sf_sign
from .sf_sign import address, fold, Hasher, N
from .keygen import SL_CHAIN_COUNT, SL_WOTS_TW_HASH, SL_WOTS_TW_PK, SL_WOTS_TW_PRF, SL_XMSS_TREE

# Parameters of the draft, stateless path.
FORS_HEIGHT = 13
FORS_COUNT = 10
XMSS_HEIGHT = 9
LAYERS = 5
SL_MARK = 255             # the first byte of a stateless signature

# More address types.
SL_FORS_TREE = 3
SL_FORS_ROOTS = 4
SL_FORS_PRF = 6


@dataclass(frozen=True)
class Sizes:
    fors_height: int = FORS_HEIGHT
    xmss_height: int = XMSS_HEIGHT

    @property
    def fors_digest_bytes(self):
        return -(-FORS_COUNT * self.fors_height // 8)

    @property
    def tree_bits(self):
        return self.xmss_height * (LAYERS - 1)

    @property
    def tree_bytes(self):
        return -(-self.tree_bits // 8)

    @property
    def leaf_bytes(self):
        return -(-self.xmss_height // 8)

    @property
    def signature_bytes(self):
        return (1 + N + FORS_COUNT * (self.fors_height + 1) * N
                + LAYERS * (SL_CHAIN_COUNT + self.xmss_height) * N)

    @property
    def compressions(self):
        return (1 + 9 + FORS_COUNT * (2 * 2 ** self.fors_height + 2 ** self.fors_height - 1) + 3
                + LAYERS * (2 ** self.xmss_height * 570 + 2 ** self.xmss_height - 1))


def digits(message):
    """The 35 chain positions for a 16-byte message: its 32 nibbles, and
    three more for 480 minus their sum."""
    out = [nibble for byte in message for nibble in (byte >> 4, byte & 15)]
    check = 15 * 32 - sum(out)
    return out + [(check >> 8) & 15, (check >> 4) & 15, check & 15]


def sign(seckey, message, trace=None, sizes=Sizes()):
    """The stateless signature of `seckey` (the reference's 82-byte form)
    on a 32-byte message with an empty context, in the deterministic
    mode. Returns an `sf_sign.Result`: SIGNED with the signature, or
    FAILED if what was made does not come to the key's stateless root."""
    if len(seckey) != sf_sign.SECKEY_SIZE:
        raise ValueError("secret key length")
    if len(message) != sf_sign.MESSAGE_BYTES:
        return sf_sign.Result(sf_sign.UNSUPPORTED, reason="this signer takes a 32-byte message")
    sk_seed, sk_prf, pk_seed = seckey[0:16], seckey[16:32], seckey[32:48]
    sl_root, sf_root = seckey[48:64], seckey[66:82]
    h = Hasher(pk_seed, trace)
    bound = bytes([0, 0]) + sf_root + message           # no context; bound to the stateful root

    # Randomizer: HMAC-SHA256 keyed with sk_prf padded with zeros, over
    # pk_seed (in place of fresh randomness) and the bound message.
    key = sk_prf + bytes(48)
    inner = h.plain("sl-hmac-inner", bytes(b ^ 0x36 for b in key) + pk_seed + bound)
    randomizer = h.plain("sl-hmac-outer", bytes(b ^ 0x5C for b in key) + inner)[:N]

    # Digest, and what it picks: a leaf in each few-time tree, a tree, a one-time key.
    inner = h.plain("sl-digest-inner", randomizer + pk_seed + sl_root + bound)
    digest = h.plain("sl-digest-outer", randomizer + pk_seed + inner + bytes(4))
    fd, tb, lb = sizes.fors_digest_bytes, sizes.tree_bytes, sizes.leaf_bytes
    picks_bits = int.from_bytes(digest[:fd], "big") >> (8 * fd - FORS_COUNT * sizes.fors_height)
    picks = [(picks_bits >> (sizes.fors_height * (FORS_COUNT - 1 - i))) & (2 ** sizes.fors_height - 1)
             for i in range(FORS_COUNT)]
    tree = int.from_bytes(digest[fd:fd + tb], "big") % 2 ** sizes.tree_bits
    keypair = int.from_bytes(digest[fd + tb:fd + tb + lb], "big") % 2 ** sizes.xmss_height

    # The few-time signature, under one-time key `keypair` of tree `tree` at layer 0.
    signature = bytes([SL_MARK]) + randomizer
    roots = b""
    for i in range(FORS_COUNT):
        first = i << sizes.fors_height                   # leaves and nodes are numbered across all ten trees
        secrets = {}

        def leaf(l):
            at = first + l
            secrets[l] = h.tweaked("fors-secret", address(0, tree, SL_FORS_PRF, word1=keypair, word3=at), sk_seed)
            return h.tweaked("fors-leaf", address(0, tree, SL_FORS_TREE, word1=keypair, word3=at), secrets[l])

        def join(level, index, left, right):
            at = (i << (sizes.fors_height - level)) + index
            return h.tweaked("fors-tree", address(0, tree, SL_FORS_TREE, word1=keypair, word2=level, word3=at),
                             left + right)

        root, path = fold(2 ** sizes.fors_height, leaf, join, picks[i])
        signature += secrets[picks[i]] + b"".join(path)
        roots += root
    node = h.tweaked("fors-roots", address(0, tree, SL_FORS_ROOTS, word1=keypair), roots)

    # The layers: at each, one-time key `keypair` of tree `tree` signs the node from below.
    for layer in range(LAYERS):
        positions = digits(node)
        values = {}

        def leaf(k):
            tips = b""
            for c in range(SL_CHAIN_COUNT):
                v = h.tweaked("sl-secret", address(layer, tree, SL_WOTS_TW_PRF, word1=k, word2=c), sk_seed)
                for j in range(sf_sign.CHAIN_TOP):
                    if k == keypair and j == positions[c]:
                        values[c] = v
                    v = h.tweaked("sl-chain", address(layer, tree, SL_WOTS_TW_HASH, word1=k, word2=c, word3=j), v)
                if k == keypair and positions[c] == sf_sign.CHAIN_TOP:
                    values[c] = v
                tips += v
            return h.tweaked("sl-leaf", address(layer, tree, SL_WOTS_TW_PK, word1=k), tips)

        def join(level, index, left, right):
            return h.tweaked("sl-tree", address(layer, tree, SL_XMSS_TREE, word2=level, word3=index), left + right)

        node, path = fold(2 ** sizes.xmss_height, leaf, join, keypair)
        signature += b"".join(values[c] for c in range(SL_CHAIN_COUNT)) + b"".join(path)
        keypair = tree % 2 ** sizes.xmss_height
        tree >>= sizes.xmss_height

    count = h.count + 1                                 # with the midstate
    assert count == sizes.compressions and len(signature) == sizes.signature_bytes
    if node != sl_root:
        return sf_sign.Result(sf_sign.FAILED, compressions=count,
                              reason="the signature made does not come to the key's stateless root")
    return sf_sign.Result(sf_sign.SIGNED, signature, count)

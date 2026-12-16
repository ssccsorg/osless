"""
SHRINCS key generation, written as the hardware's work: a fixed set of
SHA-256 compressions, which the hardware does, these and no others
(side by side where they do not depend on one another, so not in this
order).

The reference is `shrincs_keygen` in `ref/shrincs-bip/`; this model is
checked against it in `tests/test_keygen.py`. A key is made from a
48-byte seed, which is cut into three secrets, and two roots computed
from them:

    sk_seed | sk_prf | pk_seed          the seed, as it comes
    sl_root                             the stateless root
    tree shape, depth
    sf_root                             the stateful root

The stateless root is the root of one balanced tree of 2**9 one-time
keys, the top tree of the stateless path's five layers. A leaf is 35
chains of 15 steps from secret starts, their tips compressed: 35 + 525 +
10 = 570 compressions. Leaves are made left to right and joined as soon
as two nodes of a height exist, so at most one node per height is held:

    512 x 570 + 511 = 292,351 compressions

The stateful root is what `sf_sign.prepare` computes anyway: 133,631 for
an unbalanced tree of depth 255. With the per-key midstate, 425,983 in
all, the draft's 425,982 and the midstate.

Only the unbalanced stateful tree is done, and a depth of at least 1.
"""
from dataclasses import dataclass

from . import sf_sign
from .sf_sign import address

# Parameters of the draft, stateless path.
XMSS_HEIGHT = 9           # of each tree of the stateless path's layers
LAYERS = 5
TOP_LAYER = LAYERS - 1
SL_CHAIN_COUNT = 35       # 32 for the message and 3 for its checksum
SEED_SIZE = 48

# Address types on the stateless path.
SL_WOTS_TW_HASH = 0
SL_WOTS_TW_PK = 1
SL_XMSS_TREE = 2
SL_WOTS_TW_PRF = 5


@dataclass(frozen=True)
class Key:
    seckey: bytes
    pubkey: bytes
    compressions: int         # including the per-key midstate


def sl_leaf(h, sk_seed, layer, tree, keypair):
    """The one-time public key number `keypair` of a tree of the stateless path."""
    tips = b""
    for i in range(SL_CHAIN_COUNT):
        node = h.tweaked("sl-secret", address(layer, tree, SL_WOTS_TW_PRF, word1=keypair, word2=i), sk_seed)
        for j in range(sf_sign.CHAIN_TOP):
            node = h.tweaked("sl-chain", address(layer, tree, SL_WOTS_TW_HASH, word1=keypair, word2=i, word3=j), node)
        tips += node
    return h.tweaked("sl-leaf", address(layer, tree, SL_WOTS_TW_PK, word1=keypair), tips)


def sl_root(h, sk_seed, height=XMSS_HEIGHT):
    """The root of the top tree of the stateless path. `height` is the
    draft's 9; the tests also use smaller trees, which the reference's
    node function computes just as well."""
    def join(level, index, left, right):
        return h.tweaked("sl-tree", address(TOP_LAYER, 0, SL_XMSS_TREE, word2=level, word3=index), left + right)

    root, _ = sf_sign.fold(2 ** height, lambda i: sl_leaf(h, sk_seed, TOP_LAYER, 0, i), join)
    return root


def keygen(seed, shape, depth, trace=None, height=XMSS_HEIGHT):
    """The key the reference makes from `seed` for an unbalanced stateful
    tree of `depth`, or None for a tree this signer does not make."""
    if len(seed) != SEED_SIZE:
        raise ValueError("seed length")
    if shape != sf_sign.UNBALANCED or not 1 <= depth <= 255:
        return None
    sk_seed, sk_prf, pk_seed = seed[0:16], seed[16:32], seed[32:48]
    h = sf_sign.Hasher(pk_seed, trace)
    stateless = sl_root(h, sk_seed, height)

    # The stateful tree, as `prepare` makes it, from the bottom up.
    node = sf_sign.leaf(h, sk_seed, depth, depth, 0)
    node = sf_sign.stateful_tree(h, sk_seed, depth, node, {}, {})
    structure = bytes([shape, depth])
    return Key(sk_seed + sk_prf + pk_seed + stateless + structure + node, pk_seed + stateless + node,
               h.count + 1)

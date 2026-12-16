"""
Stateful SHRINCS signing, written as the hardware's work: a fixed set of
SHA-256 compressions. The hardware does exactly these and no others.
Where they do not depend on one another (the chains of a leaf) it does
them side by side, so not in the order they are written down here.

This is not the reference. The reference is the draft's own code, vendored
under `ref/shrincs-bip/`; this model is checked against it in
`tests/test_model.py`, where every signature must equal the reference
signer's byte for byte (stateful signing is deterministic). What this
file adds is the hardware view: every hash spelled out as blocks, the
per-key midstate computed once, and the work counted.

Only the unbalanced tree shape is done. A key with an unbalanced tree of
depth D has D + 1 one-time leaves. Signature number c (the state counter,
from 0) uses the leaf at depth c + 1, and the last one the leaf at the
bottom of the spine:

            root
           /    \\
       spine 1   leaf 1          depth 1: signature 0
       /    \\
   spine 2   leaf 2              depth 2: signature 1
     ...
   /       \\
 bottom    leaf D                depth D: signatures D and D - 1

Two steps.

`prepare` is done once when a key is taken up (and again whenever the
device is powered up: what it makes is kept in ordinary memory, not in
the non-volatile store). It computes every leaf and every spine node:
521 compressions a leaf (32 secrets, 32 x 15 chain steps, 9 to compress
the chain tips) and one for each spine node, about 134 thousand for
D = 255. The root it arrives at must be the key's stateful root, which
checks the key.

`sign` then needs, for a 32-byte message and an empty context:

    randomizer       5      HMAC-SHA256 over the bound message
    message digest   4
    grinding         one per counter tried, about 65 on average
    chains           32 secrets + 480 steps: every chain is run to its top,
                     the value at its signed position going into the
                     signature on the way
    own leaf         9      the tips compressed
    check            one per level of the signing leaf's depth: the leaf
                     and the path that is being given out are folded up to
                     the root, which must be the key's

about 600 to 850, the path itself being read from what `prepare` made. A
signature is only given out if that last check passes, so one that would
not verify is never given out.
"""
import hashlib
from dataclasses import dataclass

from . import sha256c

# Parameters of the draft.
N = 16                    # bytes kept from every tweaked hash
CHAIN_BITS = 4
CHAIN_COUNT = 32          # ceil(128 / CHAIN_BITS)
CHAIN_TOP = 2 ** CHAIN_BITS - 1
CONSTANT_SUM = 240
FXMSS_HEIGHT = 255
GRIND_TRIES = 2 ** 16

UNBALANCED, BALANCED = 0, 1

# Address types on the stateful path.
SF_WOTS_C_HASH = 16
SF_WOTS_C_PK = 17
SF_FXMSS_TREE = 18
SF_WOTS_C_PRF = 21
SF_WOTS_C_GRIND = 22

SECKEY_SIZE = 82
MESSAGE_BYTES = 32

SIGNED, EXHAUSTED, UNSUPPORTED, FAILED = "signed", "exhausted", "unsupported", "failed"


@dataclass(frozen=True)
class Result:
    status: str               # SIGNED, EXHAUSTED, UNSUPPORTED or FAILED
    signature: bytes = b""
    compressions: int = 0     # excluding the per-key midstate
    grind_tries: int = 0
    reason: str = ""

    def __bool__(self):
        return self.status == SIGNED


def address(height, index, kind, word1=0, word2=0, word3=0):
    """The 22-byte address: height, 64-bit index, type, three 32-bit words."""
    return (height.to_bytes(1, "big") + index.to_bytes(8, "big") + bytes([kind])
            + word1.to_bytes(4, "big") + word2.to_bytes(4, "big") + word3.to_bytes(4, "big"))


class Hasher:
    """Counts compressions. `trace`, if given, receives one
    (label, state_in, block, state_out) tuple per compression.

    With a trace every compression is computed explicitly, block by block,
    as the hardware does it. Without one the same hashes are taken from
    `hashlib` and the compressions are counted from the lengths, which is
    much faster; `tests/test_model.py` checks that the two agree.

    The per-key midstate is the first compression traced, unless
    `midstate_known`: the hardware computes it in `prepare` and keeps it."""

    def __init__(self, pk_seed, trace=None, midstate_known=False):
        self.count = 0
        self.trace = trace
        self.label = "key"
        self._prefix = hashlib.sha256(pk_seed + bytes(48))
        self.midstate = sha256c.compress(sha256c.IV, pk_seed + bytes(48))
        if trace is not None and not midstate_known:
            self._note(sha256c.IV, pk_seed + bytes(48), self.midstate)

    def _note(self, state, block, nxt):
        self.trace.append((self.label, state, block, nxt))

    def tweaked(self, label, adrs, data):
        """sha256(pk_seed + 48 zero bytes + adrs + data), first N bytes."""
        if self.trace is None:
            h = self._prefix.copy()
            h.update(adrs + data)
            self.count += (len(adrs) + len(data) + 9 + 63) // 64
            return h.digest()[:N]
        self.label = label
        digest, n = sha256c.digest_from(self.midstate, 64, adrs + data, self._note)
        self.count += n
        return digest[:N]

    def plain(self, label, data):
        if self.trace is None:
            self.count += (len(data) + 9 + 63) // 64
            return hashlib.sha256(data).digest()
        self.label = label
        digest, n = sha256c.digest_from(sha256c.IV, 0, data, self._note)
        self.count += n
        return digest


def fold(count, leaf, join, beside=None):
    """A balanced tree of `count` leaves: `leaf(i)` makes leaf i, and two
    nodes are joined as soon as both exist: `join(level, index, left,
    right)` makes the node at `level` above them.

    Returns (root, the node beside `beside`'s path at each height, bottom
    first)."""
    held, path = {}, {}
    for i in range(count):
        node, index, level = leaf(i), i, 0
        while True:
            if beside is not None and index == (beside >> level) ^ 1:
                path[level] = node
            if not index & 1:
                break
            index >>= 1
            level += 1
            node = join(level, index, held.pop(level - 1), node)
        held[level] = node
    (top, root), = held.items()
    return root, [path[j] for j in range(top)] if beside is not None else []


def secret(h, sk_seed, tree_depth, height, index, chain):
    """Where chain number `chain` of the leaf at (height, index) starts."""
    prf = address(height, index, SF_WOTS_C_PRF, word1=tree_depth << 16, word2=chain)
    return h.tweaked("secret", prf, sk_seed)


def step(h, node, height, index, chain, j):
    return h.tweaked("chain", address(height, index, SF_WOTS_C_HASH, word2=chain, word3=j), node)


def leaf(h, sk_seed, tree_depth, depth, index):
    """The one-time public key at `depth` (index 1, or 0 at the bottom of the spine)."""
    height = FXMSS_HEIGHT - depth
    tips = b""
    for i in range(CHAIN_COUNT):
        node = secret(h, sk_seed, tree_depth, height, index, i)
        for j in range(CHAIN_TOP):
            node = step(h, node, height, index, i, j)
        tips += node
    return h.tweaked("leaf", address(height, index, SF_WOTS_C_PK), tips)


def parent(h, child_depth, left, right):
    """The spine node above two nodes at `child_depth`."""
    return h.tweaked("spine", address(FXMSS_HEIGHT - (child_depth - 1), 0, SF_FXMSS_TREE), left + right)


@dataclass(frozen=True)
class Prepared:
    """What `prepare` makes of a key: every node a signature's path can need."""
    ok: bool                  # the root computed is the key's stateful root
    leaves: dict              # depth k (1..D) -> the leaf at (k, index 1)
    spine: dict               # depth k (1..D) -> the spine node at k; at D that is the bottom leaf
    compressions: int = 0     # including the per-key midstate


def leaf_for(depth, counter):
    """(leaf index, leaf depth) of signature number `counter`, or None when the key is used up."""
    if depth == 0 or counter > depth:
        return None
    return (0, depth) if counter == depth else (1, counter + 1)


def prepare(seckey, trace=None):
    """Every leaf and spine node of the key's tree, from the bottom up.
    Returns a `Prepared`, or None for a key this signer has no tree for."""
    if len(seckey) != SECKEY_SIZE:
        raise ValueError("secret key length")
    sk_seed, pk_seed, shape, depth, sf_root = seckey[0:16], seckey[32:48], seckey[64], seckey[65], seckey[66:82]
    if shape != UNBALANCED or depth == 0:
        return None
    h = Hasher(pk_seed, trace)
    leaves, spine = {}, {}
    node = leaf(h, sk_seed, depth, depth, 0)
    spine[depth] = node
    node = stateful_tree(h, sk_seed, depth, node, leaves, spine)
    return Prepared(node == sf_root, leaves, spine, h.count + 1)


def stateful_tree(h, sk_seed, depth, node, leaves, spine):
    """From the bottom leaf `node` up to the root, filling in `leaves` and `spine`."""
    for d in range(depth, 0, -1):
        leaves[d] = leaf(h, sk_seed, depth, d, 1)
        node = parent(h, d, node, leaves[d])
        if d > 1:
            spine[d - 1] = node
    return node


def sign(seckey, message, counter, prepared=None, trace=None):
    """Signature number `counter` by `seckey` (the reference's 82-byte
    form) on a 32-byte message with an empty context. Returns a `Result`.
    `prepared` is what `prepare` made of this key (made here if not given).

    The caller owns the counter: it must have been advanced in persistent
    storage before the signature this returns is let out."""
    if len(seckey) != SECKEY_SIZE:
        raise ValueError("secret key length")
    if len(message) != MESSAGE_BYTES:
        return Result(UNSUPPORTED, reason="this signer takes a 32-byte message")
    sk_seed, sk_prf, pk_seed = seckey[0:16], seckey[16:32], seckey[32:48]
    sl_root, shape, depth, sf_root = seckey[48:64], seckey[64], seckey[65], seckey[66:82]
    if shape != UNBALANCED:
        return Result(UNSUPPORTED, reason="only the unbalanced tree shape is done")
    where = leaf_for(depth, counter)
    if where is None:
        return Result(EXHAUSTED, reason="no stateful signature left: use the stateless path")
    if prepared is None:
        prepared = prepare(seckey)
    if not prepared.ok:
        return Result(FAILED, reason="the key's tree does not give the key's root")
    index, leaf_depth = where
    height = FXMSS_HEIGHT - leaf_depth

    h = Hasher(pk_seed, trace, midstate_known=True)
    here = bytes([height]) + index.to_bytes(8, "big")
    bound = bytes([0, 0]) + sl_root + message

    # Randomizer: HMAC-SHA256 keyed with sk_prf padded with 0xFF to a block.
    key = sk_prf + bytes([0xFF]) * 48
    inner = h.plain("hmac-inner", bytes(b ^ 0x36 for b in key) + pk_seed + here + bound)
    randomizer = h.plain("hmac-outer", bytes(b ^ 0x5C for b in key) + inner)[:N]

    # Message digest.
    inner = h.plain("digest-inner", randomizer + pk_seed + sf_root + here + bound)
    digest = h.plain("digest-outer", randomizer + pk_seed + inner + here)

    # Grinding: the first counter whose hash gives chain positions that sum to the constant.
    grind = address(height, index, SF_WOTS_C_GRIND)[:10]
    for tries in range(GRIND_TRIES):
        hashed = h.tweaked("grind", grind, digest + bytes(8) + tries.to_bytes(2, "big"))
        positions = [nibble for byte in hashed for nibble in (byte >> 4, byte & 15)]
        if sum(positions) == CONSTANT_SUM:
            break
    else:
        raise RuntimeError("no grinding counter gives the constant sum")       # 2**16 misses: not in practice

    # Every chain from its secret start to its top. The value at the signed
    # position goes into the signature; the tips give this leaf's public key.
    chains, tips = b"", b""
    for i in range(CHAIN_COUNT):
        node = secret(h, sk_seed, depth, height, index, i)
        for j in range(CHAIN_TOP):
            if j == positions[i]:
                chains += node
            node = step(h, node, height, index, i, j)
        if positions[i] == CHAIN_TOP:
            chains += node
        tips += node
    node = h.tweaked("leaf", address(height, index, SF_WOTS_C_PK), tips)

    # The path, bottom level first, folded up to the root as it is given
    # out. Level 0 is the leaf's sibling: for the last signature another
    # leaf, otherwise the spine node beside it. The levels above are the
    # leaves already used, deepest first.
    if index == 1:
        path = prepared.spine[leaf_depth]
        node = parent(h, leaf_depth, path, node)
        above = range(leaf_depth - 1, 0, -1)
    else:
        path = b""
        above = range(depth, 0, -1)
    for k in above:
        path += prepared.leaves[k]
        node = parent(h, k, node, prepared.leaves[k])
    if node != sf_root:
        return Result(FAILED, compressions=h.count, grind_tries=tries + 1,
                      reason="the signature made does not lead to the key's root")

    index_size = -(-min(leaf_depth, 64) // 8)
    signature = (bytes([height]) + randomizer + index.to_bytes(index_size, "big")
                 + tries.to_bytes(2, "big") + chains + path)
    return Result(SIGNED, signature, h.count, tries + 1)

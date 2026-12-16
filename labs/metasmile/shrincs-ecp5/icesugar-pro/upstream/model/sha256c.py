"""
SHA-256 as hardware sees it: one compression of a 64-byte block into a
256-bit state, plus the padding rule that turns a message into blocks.

The hardware has one primitive, `compress`. Everything SHRINCS hashes is
some number of calls to it, and that number is the unit of verification
cost, so the model counts calls instead of hiding them behind a library
hash. `tests/test_model.py` checks this file against `hashlib`.
"""
import struct
from math import isqrt

MASK = 0xFFFFFFFF


def _primes(n):
    out, c = [], 2
    while len(out) < n:
        if all(c % p for p in out):
            out.append(c)
        c += 1
    return out


def _icbrt(x):
    lo, hi = 0, 1 << (x.bit_length() // 3 + 1)
    while lo < hi:
        mid = (lo + hi + 1) // 2
        if mid ** 3 <= x:
            lo = mid
        else:
            hi = mid - 1
    return lo


# Fractional parts of the square roots (IV) and cube roots (K) of the first
# primes, 32 bits each (FIPS 180-4, 4.2.2 and 5.3.3).
IV = tuple(isqrt(p << 64) & MASK for p in _primes(8))
K = tuple(_icbrt(p << 96) & MASK for p in _primes(64))


def _rotr(x, n):
    return ((x >> n) | (x << (32 - n))) & MASK


def compress(state, block):
    """One compression: 8-word state and a 64-byte block to a new 8-word state."""
    assert len(state) == 8 and len(block) == 64
    w = list(struct.unpack(">16I", block))
    for t in range(16, 64):
        s0 = _rotr(w[t - 15], 7) ^ _rotr(w[t - 15], 18) ^ (w[t - 15] >> 3)
        s1 = _rotr(w[t - 2], 17) ^ _rotr(w[t - 2], 19) ^ (w[t - 2] >> 10)
        w.append((w[t - 16] + s0 + w[t - 7] + s1) & MASK)
    a, b, c, d, e, f, g, h = state
    for t in range(64):
        t1 = (h + (_rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25))
              + ((e & f) ^ (~e & g)) + K[t] + w[t]) & MASK
        t2 = ((_rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22))
              + ((a & b) ^ (a & c) ^ (b & c))) & MASK
        a, b, c, d, e, f, g, h = (t1 + t2) & MASK, a, b, c, (d + t1) & MASK, e, f, g
    return tuple((x + y) & MASK for x, y in zip(state, (a, b, c, d, e, f, g, h)))


def blocks(data, prefix_len=0):
    """The padded 64-byte blocks for `data`, when `prefix_len` bytes (a
    multiple of 64) have already been absorbed ahead of it."""
    assert prefix_len % 64 == 0
    padded = (data + b"\x80" + bytes(-(len(data) + 9) % 64)
              + ((prefix_len + len(data)) * 8).to_bytes(8, "big"))
    return [padded[i:i + 64] for i in range(0, len(padded), 64)]


def digest_from(state, prefix_len, data, on_compress=None):
    """Hash `data` starting from `state`. Returns (32-byte digest, compressions)."""
    n = 0
    for block in blocks(data, prefix_len):
        nxt = compress(state, block)
        if on_compress is not None:
            on_compress(state, block, nxt)
        state = nxt
        n += 1
    return struct.pack(">8I", *state), n


def sha256(data):
    return digest_from(IV, 0, data)[0]

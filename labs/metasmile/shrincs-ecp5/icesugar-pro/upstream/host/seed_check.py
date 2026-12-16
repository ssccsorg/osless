"""
Is the device's own seed source obviously broken? Many seeds, and the plainest checks.

    python3 host/seed_check.py <the device's serial port> [how many seeds, default 1000]

Needs a TEST image (one that can destroy its key): each seed is had by making a key with the
seed window open, reading the seed, and destroying the key. Seeds are held in memory only and
never printed or written; only statistics are. The device is left with a fresh key whose seed
was not read. About a quarter of a second a seed.

What it looks for: a seed or a public key that comes twice; a bit position that is stuck or
leans; byte values that are too common or too rare; a bit that follows its neighbour; seeds
that resemble the one before, or any other; long runs. Passing says the source is not
obviously broken. It does not say that it is good: no test of the output can.
"""
import math
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from host import owner                                    # noqa: E402

if len(sys.argv) < 2:
    sys.exit(__doc__)
port, n = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 1000
dev = owner.Device.open(port)
info = dev.info()
if not info.test:
    sys.exit("this is not a test image: it makes its key once and cannot be asked for many")
seeds, pks, t0 = [], [], time.time()
for k in range(n):
    if dev.info().state != "no key":
        dev.wipe()
    info, seed = dev.make_key(signatures=256, export=True)
    assert seed is not None and len(seed) == 48
    seeds.append(seed); pks.append(info.public_key)
    if k in (4, 49) or (k + 1) % 250 == 0:
        print(f"  {k + 1} seeds, {time.time() - t0:.0f} s", flush=True)
dev.wipe()
info, _ = dev.make_key(signatures=256)            # leave the card with a fresh key, its seed never read
print("left with:", dev.info().state, "used", dev.info().used)
dev.close()

N, B = len(seeds), 384
bits = [[(s[i // 8] >> (7 - i % 8)) & 1 for i in range(B)] for s in seeds]
print(f"seeds: {N}; distinct: {len(set(seeds))}; distinct public keys: {len(set(pks))}")
where = [o for o in (0, 16, 32) if all(s[o:o + 16] == p[:16] for s, p in zip(seeds, pks))]
print("the public key's first 16 bytes are the seed's bytes from offset:", where)
ones = sum(map(sum, bits)); tot = N * B
print(f"ones: {100 * ones / tot:.3f} % of {tot} bits (z = {(ones - tot / 2) / math.sqrt(tot / 4):+.2f})")
col = [sum(b[i] for b in bits) for i in range(B)]
zs = [(c - N / 2) / math.sqrt(N / 4) for c in col]
print(f"per bit position, share of ones: least {100 * min(col) / N:.1f} %, most {100 * max(col) / N:.1f} %; "
      f"largest |z| {max(map(abs, zs)):.2f} (384 fair positions: about 3 expected); positions beyond 4 sigma: {sum(abs(z) > 4 for z in zs)}")
chi_pos = sum(z * z for z in zs)
print(f"  sum of z^2 over positions: {chi_pos:.0f} (fair: 384 +- {math.sqrt(2 * 384):.0f})")
hist = [0] * 256
for s in seeds:
    for v in s: hist[v] += 1
e = N * 48 / 256
chi = sum((h - e) ** 2 / e for h in hist)
print(f"byte values: chi-square {chi:.0f} (fair: 255 +- {math.sqrt(2 * 255):.0f}); rarest value seen {min(hist)} times, commonest {max(hist)} (expected {e:.0f})")
adj = sum(b[i] == b[i + 1] for b in bits for i in range(B - 1)); ta = N * (B - 1)
print(f"a bit equals the next bit of the same seed: {100 * adj / ta:.3f} % (z = {(adj - ta / 2) / math.sqrt(ta / 4):+.2f})")
ints = [int.from_bytes(s, "big") for s in seeds]
hd = [bin(a ^ b).count("1") for a, b in zip(ints, ints[1:])]
m = sum(hd) / len(hd)
print(f"bits differing between one seed and the next made: mean {m:.1f} (fair: 192, standard error {math.sqrt(96 / len(hd)):.2f}), least {min(hd)}, most {max(hd)}")
lo, hi = B, 0
for i in range(N):
    a = ints[i]
    for j in range(i + 1, N):
        d = bin(a ^ ints[j]).count("1")
        if d < lo: lo = d
        if d > hi: hi = d
pairs = N * (N - 1) // 2
print(f"over all {pairs} pairs of seeds: least bits differing {lo}, most {hi} (fair, this many pairs: about {192 - 9.8 * math.sqrt(2 * math.log(pairs)) + 4:.0f} and {192 + 9.8 * math.sqrt(2 * math.log(pairs)) - 4:.0f})")
run = best = 1
flat = [x for b in bits for x in b]
for a, b in zip(flat, flat[1:]):
    run = run + 1 if a == b else 1
    best = max(best, run)
print(f"longest run of one value in all the bits end to end: {best} (fair: about {math.log2(tot):.0f})")
half = [sum(sum(b[i:i + 128]) for b in bits) / (N * 128) for i in (0, 128, 256)]
print("ones in each third of the seed (bytes 0-15, 16-31, 32-47): " + ", ".join(f"{100 * h:.2f} %" for h in half))

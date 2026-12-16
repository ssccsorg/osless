"""
The pool of SHA-256 cores by itself (`rtl/sha_pool.v`, `rtl/sha_core.v`):
request frames in, response frames out, checked against the compression
function of `model/sha256c.py`, with one, two and four cores.
"""
import os
import random
import unittest

from model import sha256c
from tests import sim

FILES = sim.rtl("sha_pool.v", "sha_core.v", "axi/axis_cyclic_demux.v", "axi/axis_cyclic_mux.v", "node_ram.v",
                rtl_dir=os.environ.get("SIGNER_RTL_DIR"))
TAG = os.environ.get("SIGNER_SIM_TAG", "")
H_CTX, H_SHORT = 1 << 31, 1 << 30


def words(state):
    return "".join(f"{w:08x}" for w in state)


def request(header, blocks):
    """A request frame as hex: the header, then each 64-byte block as sixteen words."""
    return f"{header:08x}" + b"".join(blocks).hex()


def expected(header, blocks, ctx):
    """The response frame the pool owes for it."""
    state = ctx if header & H_CTX else sha256c.IV
    for block in blocks:
        state = sha256c.compress(state, block)
    return f"{header:08x}" + words(state[:4] if header & H_SHORT else state)


def run_pool(tag, steps, n):
    """Returns the responses as (clock, hex), and (bad, the clock at the end)."""
    sim.lint("sha_pool", FILES, params=[f"N={n}"])
    exe, out = sim.build(f"{tag}_n{n}{TAG}", "tb_pool.sv", FILES, params=[f"N={n}"])
    path = os.path.join(out, "script.txt")
    with open(path, "w") as fh:
        for step in steps:
            fh.write(" ".join([step[0]] + [v if isinstance(v, str) else f"{v:x}" for v in step[1:]]) + "\n")
    got, end = [], None
    for line in sim.run([exe, f"+script={path}"]).splitlines():
        parts = line.split()
        if parts and parts[0] == "A":
            got.append((int(parts[1]), parts[2]))
        elif parts and parts[0] == "B":
            end = (int(parts[1]), int(parts[2]))
    return got, end


class Pool(unittest.TestCase):
    def jobs(self, rng, count, ctx):
        """Requests of every kind, and what each must be answered with."""
        made = []
        for k in range(count):
            header = rng.getrandbits(30) | (H_CTX if rng.random() < 0.6 else 0) | (H_SHORT if rng.random() < 0.5 else 0)
            blocks = [rng.randbytes(64) for _ in range(1 if rng.random() < 0.8 else rng.randrange(2, 11))]
            made.append((request(header, blocks), expected(header, blocks, ctx)))
        return made

    def test_every_response_is_its_request_s_hash_in_order(self):
        for n in (1, 2, 4):
            rng = random.Random(0x504F4F4C + n)
            ctx = tuple(rng.getrandbits(32) for _ in range(8))
            made = self.jobs(rng, 120, ctx)
            steps = [("c", words(ctx))]
            # Back to back and taken at once; then with pauses in both; then nobody taking for a
            # while, the requests piling up as far as they can.
            steps += [("q", r) for r, _ in made[:40]] + [("l", 40)]
            steps += [("g", 1), ("t", 2)] + [("q", r) for r, _ in made[40:80]] + [("l", 80)]
            steps += [("g", 0), ("t", 0)] + [("q", r) for r, _ in made[80:]] + [("w", 3000), ("t", 1), ("l", 120)]
            got, end = run_pool("pool_all", steps, n)
            self.assertEqual([g[1] for g in got], [e for _, e in made], n)
            self.assertEqual(end[0], 0, n)

    def test_more_cores_do_more_at_once(self):
        # Two hundred one-block requests, back to back. One core takes a block's 16 words, runs
        # its 50 other rounds and answers: some 68 clocks a request. With N cores the same
        # stream of requests is dealt N ways, as long as its words can keep up (16 of every 66
        # clocks a core).
        rng = random.Random(0x52415445)
        made = [(request(k, [rng.randbytes(64)]), None) for k in range(200)]
        took = {}
        for n in (1, 2, 4):
            got, _ = run_pool("pool_rate", [("q", r) for r, _ in made] + [("l", 200)], n)
            took[n] = got[-1][0] - got[0][0]
            self.assertEqual([int(g[1][:8], 16) for g in got], list(range(200)))       # in order, each with its header
        per = {n: took[n] / 199 for n in took}
        self.assertTrue(66 <= per[1] <= 70, per)
        self.assertTrue(per[2] <= per[1] / 2 * 1.03, per)
        self.assertTrue(per[4] <= per[1] / 4 * 1.08, per)

    def test_a_frame_that_is_not_whole_blocks_is_reported(self):
        rng = random.Random(0x424144)
        good = request(1, [rng.randbytes(64)])
        for name, frame in (("a block of fifteen words", good[:-8]), ("a header alone", good[:8]),
                            ("a block and a word", good + "00000000")):
            got, end = run_pool("pool_bad", [("q", frame), ("w", 400), ("q", good), ("w", 400)], 2)
            self.assertEqual(end[0], 1, name)
        got, end = run_pool("pool_bad", [("q", good), ("q", good), ("l", 2)], 2)
        self.assertEqual((end[0], len(got)), (0, 2))


if __name__ == "__main__":
    unittest.main()

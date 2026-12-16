"""
The record window by itself (`rtl/rec_window.v`): its bus written and
read directly, responses of every length pushed into it, requests taken
out of it at every pace. The window is not the signer's alone, and the
signer's responses come in two lengths modulo four only: what it does
with the others is checked here. The store keeps 64 bytes and the queue
three requests, so that their edges are near.
"""
import os
import random
import unittest

from tests import sim

FILES = sim.rtl("rec_window.v", "node_ram.v", rtl_dir=os.environ.get("SIGNER_RTL_DIR"))
TAG = os.environ.get("SIGNER_SIM_TAG", "")
NAME, STATUS, REQUEST, RESPONSE = 0x000, 0x004, 0x100, 0x800
OKAY, SLVERR = 0, 2
STORE = 64                              # bytes of a response the window keeps here
QUEUE = 3                               # requests its queue holds here


def run_window(tag, steps):
    """`steps`: ("W", address, word), ("R", address), ("s", bytes), ("g"|"t"|"e"|"w"|"r", number).
    Returns what came out, in order: ("W", address, response), ("R", address, word, response),
    ("Q", bytes), "#reset"."""
    sim.lint("rec_window", FILES, params=["QUEUE_AW=5", "RSP_AW=4"])
    exe, out = sim.build(tag + TAG, "tb_window.sv", FILES, params=["QUEUE_AW=5", "RSP_AW=4"])
    path = os.path.join(out, "script.txt")
    with open(path, "w") as fh:
        for step in steps:
            if step[0] == "s":
                fh.write(f"s {bytes(step[1]).hex()}\n")
            else:
                fh.write(" ".join([step[0]] + ([f"{v:x}" for v in step[1:]] or ["0"])) + "\n")
    got = []
    for line in sim.run([exe, f"+script={path}"]).splitlines():
        parts = line.split()
        if line == "#reset":
            got.append(line)
        elif parts and parts[0] == "W":
            got.append(("W", int(parts[1], 16), int(parts[2])))
        elif parts and parts[0] == "R":
            got.append(("R", int(parts[1], 16), int(parts[2], 16), int(parts[3])))
        elif parts and parts[0] == "Q":
            got.append(("Q", bytes.fromhex(parts[1])))
    return got


def status(word):
    """(a request can be taken, a response is there, requests waiting, bytes left to read)."""
    return bool(word & 1), bool(word & 2), (word >> 8) & 0xFF, word >> 16


class Window(unittest.TestCase):
    def test_responses_of_every_length(self):
        rng = random.Random(0x4C454E)
        lengths = list(range(1, 14)) + [STORE - 3, STORE - 2, STORE - 1, STORE] + [17, 30, 31]
        frames = [rng.randbytes(n) for n in lengths]
        steps = [("R", NAME), ("R", STATUS), ("R", RESPONSE)]
        for k, frame in enumerate(frames):
            steps += [("g", k % 2), ("s", frame), ("e",), ("w", 4), ("R", STATUS)]
            words = (len(frame) + 3) // 4
            for i in range(words):
                steps += [("R", RESPONSE + 4 * ((7 * i + k) % 512))]         # any word of the page is the next
                steps += [("R", STATUS)]
            steps += [("R", RESPONSE)]                                        # and after the last there is none
        got = run_window("window_lengths", steps)
        r = [g for g in got if g[0] == "R"]
        self.assertEqual((r[0][2], r[0][3]), (0x72656331, OKAY))
        self.assertEqual(status(r[1][2]), (True, False, 0, 0))
        self.assertEqual(r[2][3], SLVERR)
        at = 3
        for frame in frames:
            n, words = len(frame), (len(frame) + 3) // 4
            self.assertEqual(status(r[at][2]), (True, True, 0, n), n)
            at += 1
            data = b""
            for i in range(words):
                self.assertEqual(r[at][3], OKAY, (n, i))
                data += r[at][2].to_bytes(4, "little")
                left = n - 4 * (i + 1)
                self.assertEqual(status(r[at + 1][2]), (True, left > 0, 0, max(left, 0)), (n, i))
                at += 2
            self.assertEqual(data[:n], frame, n)
            self.assertEqual(data[n:], bytes(len(data) - n), n)              # what is past its end reads 0
            self.assertEqual(r[at][3], SLVERR, n)
            at += 1

    def test_one_response_is_kept_and_the_next_waits(self):
        rng = random.Random(0x4E455854)
        a, b, c = rng.randbytes(9), rng.randbytes(22), rng.randbytes(5)
        # Three given at once: the window takes the first whole and nothing of the second
        # until the first has been read to its end.
        steps = [("s", a), ("s", b), ("s", c), ("w", 400), ("R", STATUS)]
        steps += [("R", RESPONSE)] * 2 + [("w", 400), ("R", STATUS)]          # two of a's three words: b still waits
        steps += [("R", RESPONSE), ("w", 400), ("R", STATUS)]                 # a's last: now b comes in
        steps += [("R", RESPONSE)] * 6 + [("w", 400), ("R", STATUS)] + [("R", RESPONSE)] * 2 + [("R", STATUS)]
        # A response longer than the store: a store's worth of it is kept, and the rest is
        # taken from the stream and gone, so that what follows is not held up.
        long, after = rng.randbytes(STORE + 9), rng.randbytes(6)
        steps += [("g", 1), ("s", long), ("s", after), ("w", 1000), ("R", STATUS)]
        steps += [("R", RESPONSE)] * (STORE // 4) + [("w", 400), ("R", STATUS)] + [("R", RESPONSE)] * 2
        # And a reset forgets what was kept.
        steps += [("s", a), ("e",), ("w", 8), ("r",), ("R", STATUS), ("R", RESPONSE)]
        got = run_window("window_waits", steps)
        r = [g for g in got if g[0] == "R"]

        def words(rows, n):
            self.assertTrue(all(x[3] == OKAY for x in rows), rows)
            return b"".join(x[2].to_bytes(4, "little") for x in rows)[:n]

        self.assertEqual(status(r[0][2])[1:], (True, 0, 9))
        self.assertEqual(status(r[3][2])[1:], (True, 0, 1))
        self.assertEqual(words(r[1:3] + r[4:5], 9), a)
        self.assertEqual(status(r[5][2])[1:], (True, 0, 22))
        self.assertEqual(words(r[6:12], 22), b)
        self.assertEqual(status(r[12][2])[1:], (True, 0, 5))
        self.assertEqual(words(r[13:15], 5), c)
        self.assertEqual(status(r[15][2])[1:], (False, 0, 0))
        self.assertEqual(status(r[16][2])[1:], (True, 0, STORE))
        self.assertEqual(words(r[17:17 + STORE // 4], STORE), long[:STORE])
        at = 17 + STORE // 4
        self.assertEqual(status(r[at][2])[1:], (True, 0, 6))
        self.assertEqual(words(r[at + 1:at + 3], 6), after)
        self.assertEqual((status(r[at + 3][2]), r[at + 4][3]), ((True, False, 0, 0), SLVERR))

    def test_a_response_shows_only_when_it_is_whole(self):
        rng = random.Random(0x57484F4C)
        frame = rng.randbytes(61)
        # Its bytes come with pauses, and the status is read all the while.
        steps = [("g", 1), ("s", frame)] + [("R", STATUS)] * 12 + [("e",), ("w", 4), ("R", STATUS)]
        got = run_window("window_whole", steps)
        r = [status(g[2]) for g in got if g[0] == "R"]
        self.assertEqual(r[-1], (True, True, 0, 61))
        coming = [x for x in r[:-1] if x != (True, True, 0, 61)]
        self.assertGreaterEqual(len(coming), 8)                     # most of the reads fell while it came in
        self.assertEqual(set(coming), {(True, False, 0, 0)})

    def test_requests_go_out_as_they_came_in(self):
        rng = random.Random(0x52455153)
        reqs = [[rng.getrandbits(32) for _ in range(10)] for _ in range(9)]

        def write(words, first=0):
            return [("W", REQUEST + 4 * (first + i), w) for i, w in enumerate(words)]

        as_bytes = lambda words: b"".join(w.to_bytes(4, "little") for w in words)
        # Nobody takes them: three fit, the fourth is refused at its first word and at every other.
        steps = [("t", 0)] + write(reqs[0]) + write(reqs[1]) + [("R", STATUS)] + write(reqs[2]) + [("R", STATUS)]
        steps += write(reqs[3]) + [("R", STATUS)]
        # Taken now and then: they come out whole and in order, and there is room again.
        steps += [("t", 2), ("w", 4000), ("R", STATUS)]
        steps += write(reqs[4][:6]) + write(reqs[5][:2]) + write(reqs[6])     # two begun and left, one whole
        steps += write(reqs[7][3:5], first=3) + write(reqs[7][:9]) + [("W", REQUEST + 4 * 9 + 4, 0)]
        steps += [("W", REQUEST + 4 * 9, reqs[7][9])]                         # refused words do not complete a request
        steps += [("t", 1)] + write(reqs[8]) + [("w", 2000), ("R", STATUS)]
        got = run_window("window_requests", steps)
        w = [g[2] for g in got if g[0] == "W"]
        r = [g for g in got if g[0] == "R"]
        q = [g[1] for g in got if g[0] == "Q"]
        self.assertEqual(w[:30], [OKAY] * 30)
        self.assertEqual(status(r[0][2]), (True, False, 2, 0))
        self.assertEqual(status(r[1][2]), (False, False, 3, 0))
        self.assertEqual(w[30:40], [SLVERR] * 10)
        self.assertEqual(status(r[2][2]), (False, False, 3, 0))
        self.assertEqual(status(r[3][2]), (True, False, 0, 0))
        self.assertEqual(w[40:58], [OKAY] * 18)
        self.assertEqual(w[58:60], [SLVERR] * 2)                              # words 3 and 4 with none begun
        self.assertEqual(w[60:69], [OKAY] * 9)
        self.assertEqual(w[69:71], [SLVERR] * 2)                              # past the end; and then word 9 is not next
        self.assertEqual(w[71:81], [OKAY] * 10)
        self.assertEqual(q, [as_bytes(x) for x in (reqs[0], reqs[1], reqs[2], reqs[6], reqs[8])])
        self.assertEqual(status(r[4][2]), (True, False, 0, 0))


if __name__ == "__main__":
    unittest.main()

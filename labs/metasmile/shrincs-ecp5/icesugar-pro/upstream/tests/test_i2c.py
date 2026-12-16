"""
Checks the I2C FRAM port (`rtl/nv_i2c.v`) in simulation against a model
of the part: bytes written are the bytes read back, at the right
addresses; a part that is absent or write-protected is reported, and a
write it refused has changed nothing. Requests that follow one another
through the memory must share one transfer on the bus, and the bus's
timing must be what the divider promises.
"""
import os
import random
import unittest

from tests import sim

# tests/mutate_rtl.py runs this file against changed copies of rtl/ (SIGNER_RTL_DIR, SIGNER_SIM_TAG).
RTL = sim.rtl("nv_i2c.v", rtl_dir=os.environ.get("SIGNER_RTL_DIR"))
FILES = RTL + [os.path.join(sim.ROOT, "sim", "i2c_fram.sv")]
TAG = os.environ.get("SIGNER_SIM_TAG", "")


def run_steps(tag, steps, base=0):
    sim.lint("nv_i2c", RTL)
    exe, out = sim.build(tag + TAG, "tb_i2c.sv", FILES, params=[f"BASE={base}"])
    path = os.path.join(out, "in.txt")
    with open(path, "w") as fh:
        fh.writelines(f"{op} {a:x} {b:x}\n" for op, a, b in steps)
    out = []
    for line in sim.run([exe, f"+in={path}"]).splitlines():
        if line in ("K", "S"):
            out.append(line)
        elif line.startswith("A "):
            out.append((int(line.split()[1]), int(line.split()[2], 16)))
        elif line.startswith("P "):
            out.append(("P", int(line.split()[1], 16)))
        elif line.startswith("T "):
            out.append(("T",) + tuple(int(x) for x in line.split()[1:]))
    return out


class I2c(unittest.TestCase):
    def test_reads_and_writes(self):
        rng = random.Random(0x493243)
        mem, steps, want = {}, [], []
        addresses = [0, 1, 0xFF, 0x100, 0x1234, 0x1FFE, 0x1FFF] + [rng.randrange(8192) for _ in range(40)]
        for _ in range(300):
            a = rng.choice(addresses)
            if a in mem and rng.random() < 0.5:
                steps.append(("r", a, 0))
                want.append((0, mem[a]))
            else:
                v = rng.choice((0x00, 0xFF, 0x80, 0x01, 0xA5, rng.randrange(256)))
                steps.append(("w", a, v))
                want.append((0, None))
                mem[a] = v
        for a in sorted(mem):                                  # and all of it once more at the end,
            steps.append(("r", a, 0))                          # through the bus and straight from the part
            want.append((0, mem[a]))
            steps.append(("p", a, 0))
            want.append(("P", mem[a]))
        got = run_steps("i2c", steps)
        self.assertEqual(len(got), len(want))
        for (step, (fail, value), (wfail, wvalue)) in zip(steps, got, want):
            self.assertEqual(fail, wfail, step)
            if wvalue is not None:
                self.assertEqual(value, wvalue, step)

    def test_a_part_that_refuses(self):
        steps = [("w", 0x10, 0x5A), ("r", 0x10, 0),
                 ("m", 2, 0), ("w", 0x10, 0xC3), ("r", 0x10, 0),        # write-protected: refused, unchanged
                 ("m", 1, 0), ("w", 0x11, 0x01), ("r", 0x10, 0),        # absent: nothing answers
                 ("m", 0, 0), ("r", 0x10, 0), ("r", 0x11, 0),
                 ("w", 0x2000, 0x01), ("r", 0x1FFFF, 0)]                # outside the part
        got = run_steps("i2c_refuse", steps)
        self.assertEqual([g[0] for g in got], [0, 0, 1, 0, 1, 1, 0, 0, 1, 1])
        self.assertEqual((got[1][1], got[3][1], got[6][1]), (0x5A, 0x5A, 0x5A))

    def test_requests_in_a_row_share_a_transfer(self):
        rng = random.Random(0x534551)
        data = rng.randbytes(40)
        steps, want = [("t", 0, 0)], ["T"]

        def group(ops, starts, stops):
            """`ops` then a look at the bus, which must have seen that many STARTs and STOPs."""
            for op in ops:
                steps.append(op)
                want.append((0, data[op[1] - 0x80]) if op[0] == "r" else (0, None))
            steps.append(("t", 0, 0))
            want.append(("T", starts, stops))

        group([("w", 0x80 + i, data[i]) for i in range(17)], 1, 1)             # a slot record: one transfer
        group([("r", 0x80 + i, 0) for i in range(17)], 2, 1)                   # START, repeated START, STOP
        group([("w", 0x80 + i, data[i]) for i in range(17, 40)], 1, 1)
        group([("r", 0x80 + i, 0) for i in range(40)], 2, 1)
        # Not in a row: backwards, the same byte twice, a step of two, a change of direction.
        group([("r", 0x85, 0), ("r", 0x84, 0)], 4, 2)
        group([("r", 0x85, 0), ("r", 0x85, 0)], 4, 2)
        group([("r", 0x85, 0), ("r", 0x87, 0)], 4, 2)
        group([("w", 0x85, data[5]), ("w", 0x85, data[5])], 2, 2)
        group([("w", 0x85, data[5]), ("r", 0x86, 0)], 3, 2)
        group([("r", 0x85, 0), ("w", 0x86, data[6])], 3, 2)
        # Across the 256-byte line the row goes on; past the end of the part it does not.
        steps += [("w", 0xFE + i, 0x30 + i) for i in range(4)] + [("t", 0, 0)]
        want += [(0, None)] * 4 + [("T", 1, 1)]
        steps += [("r", 0xFE + i, 0) for i in range(4)] + [("t", 0, 0)]
        want += [(0, 0x30 + i) for i in range(4)] + [("T", 2, 1)]
        steps += [("w", 0x1FFE, 1), ("w", 0x1FFF, 2), ("w", 0x2000, 3), ("t", 0, 0), ("p", 0, 0)]
        want += [(0, None), (0, None), (1, None), ("T", 1, 1), ("P", None)]    # byte 0 of the part untouched
        # A request that comes too late for the transfer starts its own; the data is the same.
        steps.append(("g", 40, 0))
        group([("r", 0x80 + i, 0) for i in range(4)], 8, 4)
        group([("w", 0x80 + i, data[i]) for i in range(4)], 4, 4)
        steps.append(("g", 1, 0))                                              # and as soon as can be
        group([("r", 0x80 + i, 0) for i in range(40)], 2, 1)
        got = run_steps("i2c_row", steps)
        asked = [s for s in steps if s[0] != "g"]
        self.assertEqual(len(got), len(want))
        untouched = None
        for step, g, w in zip(asked, got, want):
            if w == "T":
                continue
            if w[0] == "T":
                self.assertEqual(g[:3], w, step)
            elif w[0] == "P":
                untouched = g[1]
            else:
                self.assertEqual(g[0], w[0], step)
                if w[1] is not None:
                    self.assertEqual(g[1], w[1], step)
        self.assertNotEqual(untouched, 3)
        # The clock at 4 MHz / 100 kHz: ten clocks a quarter. Low and high are
        # never shorter than two quarters, and the bus is free for four
        # quarters (and the clock it takes to see the request) between a
        # STOP and the next START.
        _, _, _, low, high, free = got[-1]
        self.assertEqual((low, high, free), (20, 20, 41))

    def test_the_logic_stopped_in_the_middle_of_a_transfer(self):
        # The logic is reset at every moment of a read of four bytes and of a write of four
        # (a transfer of four bytes is some 3,300 clocks here), and the part is not: it is left
        # wherever it was, in the middle of sending a byte or of taking one. Whatever is then
        # asked first must be answered rightly, and must not say it failed; and of the bytes
        # that were being written, those not reached keep what they held.
        old = [0x00, 0x00, 0x81, 0x00]                         # (zeros: a part sending them holds the line low)
        new = [0xFF, 0x00, 0x7E, 0xA5]
        steps = [("w", 0x40 + i, v) for i, v in enumerate(old)] + [("w", 0x60, 0x3C), ("w", 0x200, 0xC3)]
        marks = []
        for k, at in enumerate(range(0, 3500, 23)):
            reading = k % 2 == 0
            steps += [("w", 0x40 + i, v) for i, v in enumerate(old)]
            steps.append(("k", at, 0))
            steps += [("r", 0x40 + i, 0) for i in range(4)] if reading else [("w", 0x40 + i, v) for i, v in enumerate(new)]
            steps.append(("c", 0, 0))
            marks.append((len(steps), reading))
            # The first thing asked after it, and the second; then the four bytes, straight from the part.
            steps += [("r", 0x60, 0), ("r", 0x200, 0)] + [("p", 0x40 + i, 0) for i in range(4)]
        got = run_steps("i2c_stopped", steps)
        answered = [i for i, s in enumerate(steps) if s[0] not in ("k", "g", "m", "c")]
        self.assertEqual(len(got), len(answered))
        at = dict(zip(answered, got))                           # what each step was answered with
        stops = 0
        for end, reading in marks:
            before = [at[i] for i in range(end - 5, end - 1)]
            first, second = at[end], at[end + 1]
            held = [at[i][1] for i in range(end + 2, end + 6)]
            stops += "K" in before
            self.assertEqual((first, second), ((0, 0x3C), (0, 0xC3)), (end, reading, before))
            if reading:
                self.assertEqual(held, old)
            else:
                # Bytes answered before the stop are the new ones; the one in hand is anything;
                # those after it are the old ones.
                done = before.index("K") if "K" in before else 4
                self.assertEqual(held[:done], new[:done], before)
                self.assertEqual(held[done + 1:], old[done + 1:], before)
        self.assertGreater(stops, 120)                          # nearly all of them fell inside a transfer

    def test_base_address(self):
        # With a base, the store's address 0 is the part's address BASE, and the end of the part is the end.
        got = run_steps("i2c_base", [("w", 0, 0x77), ("r", 0, 0), ("w", 0xFF, 0x12), ("r", 0xFF, 0),
                                     ("w", 0x100, 0x99), ("r", 0x100, 0),
                                     ("p", 0x1F00, 0), ("p", 0x1FFF, 0)], base=0x1F00)
        self.assertEqual(got[:4], [(0, got[0][1]), (0, 0x77), (0, got[2][1]), (0, 0x12)])
        self.assertEqual([g[0] for g in got[4:6]], [1, 1])
        self.assertEqual(got[6:], [("P", 0x77), ("P", 0x12)])


if __name__ == "__main__":
    unittest.main()

"""
Checks the counter store's RTL (`rtl/store.v`) against its model
(`model/store.py`): for scripts of loads, reservations, installs and
wipes, with the power cut at chosen writes and the memory failing to
answer, the RTL must take the same byte writes in the same order, leave
the same memory, and answer the same.

The RTL reads the key record once and then holds it, where the model
reads everything every time. The two can only differ if the memory is
changed behind the store's back, which the scripts do only together with
a reset; that the RTL does hold the key, and lets go of it when it
should, is checked by which commands stream key bytes out.

An install is given its key from where the streamed bytes go to, so the
look before it streams none: an install's line of key bytes is one key,
the one read back, or, if a key was there after all, that key. Whoever
takes the bytes is told which is a key's first.

Because the writes are the same and in the same order, what
tests/test_store.py shows about a cut at every byte holds for the RTL.
"""
import os
import random
import unittest

from model import store
from tests import sim
from tests.test_store import CutMemory, make_key

FILES = sim.rtl("store.v")
CODE = {store.NO_KEY: 0, store.NO_COUNTER: 1, store.USED_UP: 2, store.READY: 3}


class LoggedMemory(CutMemory):
    """A CutMemory that notes the writes it took, and can take one of them
    with a bit wrong (`flip`: which write, counted from 0)."""

    def __init__(self, data, budget=None, debris=None, flip=None):
        super().__init__(data, budget, debris)
        self.log, self.flip = [], flip

    def __setitem__(self, at, value):
        before = self.writes
        super().__setitem__(at, value)
        if self.budget is None or before < self.budget:
            self.log.append(f"W {at} {value}")
            if before == self.flip:
                self.data[at] = value ^ 0x04


def expect(steps, initial, memories=None):
    """What the model does with `steps`: the lines the testbench should
    give, each a string or, for an answer, ("D", command, ok, state,
    counter, memory reported bad), and the memory at the end. The memory
    after each command is added to `memories`, if given."""
    nv = bytearray(initial)
    out, cut, flip = [], None, None
    for step in steps:
        op = step[0]
        if op == "C":
            cut = (step[1], None if step[2] < 0 else step[2])
            continue
        if op == "B":
            flip = step[1]
            continue
        if op == "I":
            nv = bytearray(step[1])
            continue
        mem = LoggedMemory(nv, *(cut or (None, None)), flip=flip)
        bad = 0
        if op == "L":
            ok = 0
        elif op == "R":
            before = store.read_state(nv)
            got = store.reserve(mem)
            ok = int(got is not None)
            bad = int(got is None and before.status == store.READY)      # it had a counter and could not keep it
        elif op == "P":
            ok = int(store.provision(mem, step[1]))
        else:
            store.wipe(mem)
            ok = 1
        out += mem.log
        nv = bytearray(mem.data)
        if memories is not None:
            memories.append(bytes(nv))
        if cut is not None and mem.writes > cut[0]:
            out.append("CUT")
        else:
            state = store.read_state(nv)
            out.append(("D", op, ok, CODE[state.status], got if (op == "R" and ok) else state.counter, bad))
        cut, flip = None, None
    return out, nv


def script_text(steps, initial):
    lines = ["I " + bytes(initial).hex()]
    for step in steps:
        if step[0] in ("P", "I"):
            lines.append(f"{step[0]} " + bytes(step[1]).hex())
        elif step[0] == "C":
            lines.append(f"C {step[1]} {step[2]}")
        elif step[0] == "B":
            lines.append(f"B {step[1]}")
        else:
            lines.append(step[0])
    return "\n".join(lines) + "\n"


def simulate(steps, initial, files=None, tag="store"):
    files = files or FILES
    sim.lint("store", files)
    exe, out = sim.build(tag, "tb_store.sv", files)
    path_in, path_out = os.path.join(out, "in.txt"), os.path.join(out, "out.txt")
    with open(path_in, "w") as fh:
        fh.write(script_text(steps, initial))
    sim.run([exe, f"+in={path_in}", f"+out={path_out}"])
    with open(path_out) as fh:
        return [line.strip() for line in fh]


def disagreements(steps, initial, lines):
    """Compares what the RTL did with what the model does."""
    want, nv = expect(steps, initial)
    out = []
    got = [l for l in lines if not l.startswith(("K ", "M ", "RESET"))]
    wanted = want
    for k, (g, w) in enumerate(zip(got, wanted)):
        if isinstance(w, tuple):
            parts = g.split()
            if parts[0] != "D":
                out.append(f"step output {k}: {g!r}, expected an answer to {w[1]}")
                break
            _, op, ok, state, counter, bad, loaded = parts
            if int(loaded) != (0 if int(bad) else int(int(state) != 0)):
                out.append(f"step output {k}: {g!r}: the key is {'held' if int(loaded) else 'not held'}")
            if w[5]:                                           # the memory let it down: refused, and it says so
                if (op, int(ok), int(bad)) != (w[1], 0, 1):
                    out.append(f"step output {k}: {g!r}, expected {w[1]} refused with the memory reported bad")
            elif (op, int(ok), int(state)) != (w[1], w[2], w[3]) or int(bad):
                out.append(f"step output {k}: {g!r}, expected {w[1]} ok={w[2]} state={w[3]}")
            elif int(state) >= 2 and int(counter) != w[4]:
                out.append(f"step output {k}: counter {counter}, expected {w[4]}")
        elif g != w:
            out.append(f"step output {k}: {g!r}, expected {w!r}")
            break
    if len(got) != len(wanted):
        out.append(f"{len(got)} lines of writes and answers, expected {len(wanted)}")
    memory = [l for l in lines if l.startswith("M ")]
    if len(memory) != 1 or bytes.fromhex(memory[0][2:]) != bytes(nv):
        out.append("the memory at the end is not the model's")
    return out


def build_script():
    rng = random.Random(0x53544F52)
    a, b, small = make_key(rng, 9), make_key(rng, 200), make_key(rng, 2)
    steps = [("L",), ("R",)]                                   # rubbish in the memory: nothing to load or reserve
    steps += [("P", a), ("L",), ("P", b)]                      # install; a second install is refused
    steps += [("R",)] * 4 + [("L",)]
    # An install refused with the key not held: after a reservation cut
    # before it changed anything (the key has few counters; none is spent here).
    steps += [("C", 5, -1), ("R",), ("P", b)]
    for budget in (0, 1, 5, 12, 16, 17, 18, 25, 33, 34):       # a cut at many points of a reservation, with debris
        steps += [("C", budget, rng.choice((-1, 0, 255, 0x43))), ("R",), ("L",), ("R",)]
    steps += [("R",)] * 12 + [("L",)]                          # to the end of the key and past it
    steps += [("W",), ("L",), ("R",)]
    for budget in (0, 1, 2, 3, 40, 92, 93, 100, 110, 126):     # cuts while installing
        steps += [("C", budget, rng.choice((-1, 0, 255))), ("P", small), ("L",), ("R",), ("W",)]
    steps += [("P", small), ("R",), ("R",), ("R",), ("R",), ("L",)]
    for budget in (0, 3, 90, 91, 100, 108, 124):               # cuts while wiping
        steps += [("C", budget, -1), ("W",), ("L",), ("R",), ("W",), ("P", small)]
    steps += [("W",), ("P", b)] + [("R",)] * 3 + [("L",)]      # a key of depth 200
    for nth in (0, 5, 16, 17, 20, 33):                         # a write taken wrongly, in either slot
        steps += [("B", nth), ("R",), ("L",), ("R",)]
    # Keys with nothing to sign with: no stateful tree, and a tree shape not done.
    for shape, depth in ((0, 0), (1, 4)):
        steps += [("W",), ("P", rng.randbytes(64) + bytes([shape, depth]) + rng.randbytes(16)), ("L",), ("R",)]
    # Slots that are not this key's counter, though their checksums are right.
    image = bytearray(256)
    store.provision(image, a)
    for _ in range(3):
        store.reserve(image)
    others = bytearray(256)
    store.provision(others, small)
    store.reserve(others)
    foreign = bytearray(image)
    foreign[0x80:0xC0] = others[0x80:0xC0]                     # another key's slots
    steps += [("I", foreign), ("L",), ("R",)]
    body = b"X" + store.crc(a) + (7).to_bytes(8, "big")        # the right key id, the wrong first byte
    marked = bytearray(image)
    marked[0xA0:0xA0 + store.SLOT_SIZE] = body + store.crc(body)
    steps += [("I", marked), ("L",), ("R",), ("L",)]
    return steps, rng.randbytes(256)


class StoreRtl(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.steps, cls.initial = build_script()
        cls.lines = simulate(cls.steps, cls.initial)

    def test_same_writes_same_memory_same_answers(self):
        self.assertEqual(disagreements(self.steps, self.initial, self.lines), [])

    def test_the_script_is_what_it_claims(self):
        memories = []
        want, _ = expect(self.steps, self.initial, memories)
        answers = [w for w in want if isinstance(w, tuple)]
        # Both slots readable and not the same, which only a cut between the two writes leaves:
        # the one state in which it matters which slot is believed.
        apart = 0
        for nv in memories:
            key = store.read_state(nv).seckey
            slots = [bytes(nv[at:at + store.SLOT_SIZE]) for at in store.SLOTS_AT]
            apart += bool(key) and slots[0] != slots[1] and all(
                s[:5] == store.SLOT_MAGIC + store.crc(key) and store.crc(s[:-4]) == s[-4:] for s in slots)
        self.assertGreaterEqual(apart, 2)
        self.assertGreaterEqual(sum(w[5] for w in answers), 4)                             # the memory let it down
        self.assertGreaterEqual(sum(w == "CUT" for w in want), 20)
        self.assertGreaterEqual(sum(1 for w in answers if w[1] == "R" and w[2]), 15)       # counters handed out
        self.assertGreaterEqual(sum(1 for w in answers if w[1] == "R" and not w[2]), 10)   # and refused
        self.assertEqual({w[3] for w in answers}, {0, 1, 2, 3})                            # every state seen
        self.assertGreater(sum(1 for w in want if isinstance(w, str) and w.startswith("W ")), 1500)

    def test_the_key_is_streamed_out_by_a_load(self):
        keys = [l[2:].replace("^", "") for l in self.lines if l.startswith("K ")]
        self.assertTrue(keys)
        # The last load in the script: the key the memory holds at the end, whole.
        _, nv = expect(self.steps, self.initial)
        self.assertEqual(keys[-1], store.read_state(nv).seckey.hex())

    def test_an_install_streams_the_key_that_is_there_afterwards(self):
        self.assertEqual(streamed_wrongly(self.steps, self.lines), [])
        made, refused = installs(self.steps, self.lines)
        self.assertGreater(made["count"], 10)
        self.assertGreaterEqual(refused["held"], 1)
        self.assertGreaterEqual(refused["not held"], 1)

    def test_the_key_is_read_once_and_held(self):
        wrong, without = holding(self.lines)
        self.assertEqual(wrong, [])
        self.assertGreater(without, 40)

    def test_a_memory_that_does_not_answer(self):
        self.assertEqual(not_answering(os.path.join(sim.ROOT, "build", "sim_store")), [])
        self.assertEqual(not_answering_an_install(os.path.join(sim.ROOT, "build", "sim_store")), [])


def holding(lines):
    """Walks the testbench's output: a command must read the key record
    (its bytes are streamed out) exactly when the command before it, since
    the last reset, did not leave a key held. Returns what is wrong, and
    how many commands went without reading it."""
    wrong, without = [], 0
    held = k_seen = False
    for line in lines:
        if line.startswith("K "):
            k_seen = True
        elif line in ("CUT", "RESET"):                         # the store was reset
            held = k_seen = False
        elif line.startswith("D "):
            _, op, ok, _, _, _, loaded = line.split()
            # A wipe reads the record back after destroying it, and an
            # install reads it afterwards whether it went ahead or not.
            expected = (not held) or op in "WP"
            if k_seen != expected:
                wrong.append(f"{line!r}: the key record was {'read' if k_seen else 'not read'}")
            held, k_seen = loaded == "1", False
            without += not expected
    return wrong, without


def installs(steps, lines):
    """Walks the testbench's output beside the script: the key bytes an
    install streamed must be the key it was given if it went ahead, and
    the key that was there if it was refused. Returns two tallies: for
    installs made (`count`), and for those refused with the key held and
    not held; each with what is `wrong`."""
    made = {"wrong": [], "count": 0}
    refused = {"wrong": [], "held": 0, "not held": 0}
    commands = iter(s for s in steps if s[0] in "LRPW")
    there, held, kline = None, False, None
    for line in lines:
        if line.startswith("K "):
            kline = line[2:].replace("^", "")
        elif line == "RESET":                                  # an "I": the memory is another
            there, held = None, False
        elif line == "CUT":
            step = next(commands)
            if step[0] in "PW":
                there = None                                   # whatever the cut left
            held, kline = False, None
        elif line.startswith("D "):
            step = next(commands)
            _, op, ok, state, _, _, loaded = line.split()
            if op == "P" and ok == "1":
                made["count"] += 1
                if kline != step[1].hex():
                    made["wrong"].append(f"{line!r}: streamed {kline}")
                there = step[1].hex()
            elif op == "P" and state != "0" and there is not None:
                refused["held" if held else "not held"] += 1
                if kline != there:
                    refused["wrong"].append(f"{line!r}: streamed {kline}, the key there is {there}")
            elif op == "W":
                there = None
            held, kline = loaded == "1", None
    return made, refused


def streamed_wrongly(steps, lines):
    """What is wrong with the key bytes the commands streamed out: never
    more than one key a command (the look before an install sends none),
    and after an install the key that is there."""
    wrong = []
    for l in lines:
        if l.startswith("K "):
            if len(l.replace("^", "")) != 166:
                wrong.append(f"a command streamed {len(l.replace('^', '')) - 2} digits of key")
            if not l.startswith("K ^") or l.count("^") != 1:        # the first byte is marked as the first, and only it
                wrong.append(f"a key's first byte is not marked, or another is: {l[:12]}...")
    made, refused = installs(steps, lines)
    return wrong + made["wrong"] + refused["wrong"]


def not_answering(out_dir):
    """With a key installed, the memory fails to answer one access of a
    reservation. Returns what is wrong: the reservation must be refused
    with the memory reported bad, and at most one counter lost to it."""
    rng = random.Random(3)
    base = bytearray(256)
    store.provision(base, make_key(rng, 9))
    wrong = []
    # In the key, the slots, the write, the read-back; and, with the key
    # already held ("L" first), in the slots, the write, the read-back.
    cases = [("", nth) for nth in (0, 50, 91, 100, 126, 130, 150, 160)]
    cases += [("L\n", nth) for nth in (0, 20, 34, 40, 60, 70, 100)]
    for first, nth in cases:
        path_in, path_out = os.path.join(out_dir, "x.txt"), os.path.join(out_dir, "xo.txt")
        with open(path_in, "w") as fh:
            fh.write("I " + bytes(base).hex() + f"\n{first}X {nth}\nR\nL\n")
        sim.run([os.path.join(out_dir, "obj", "tb_store"), f"+in={path_in}", f"+out={path_out}"])
        with open(path_out) as fh:
            lines = [line.split() for line in fh if line[0] in "DK"]
        if first:
            lines = lines[2:]                                  # the "L": key bytes and its answer
        name = f"access {nth} not answered{' (key held)' if first else ''}"
        answers = [l for l in lines if l[0] == "D"]
        if answers[0][1:3] + answers[0][5:] != ["R", "0", "1", "0"]:
            wrong.append(f"{name}: the reservation said {' '.join(answers[0])}")
        elif answers[1][1] != "L" or int(answers[1][4]) not in (0, 1) or answers[1][6] != "1":
            wrong.append(f"{name}: afterwards {' '.join(answers[1])}")
        elif lines[-2][0] != "K":
            wrong.append(f"{name}: the key was not read again afterwards")
    return wrong


def not_answering_an_install(out_dir):
    """With no key, the memory fails to answer one access of an install,
    at every access in turn. Returns what is wrong: the install must say
    it did not succeed and that the memory failed, and what is in the
    memory afterwards must be no key or the whole key at counter 0."""
    rng = random.Random(4)
    key = make_key(rng, 9)
    wrong = []
    total = 91 + 34 + len(store.writes_for_provision(key)) + 34 + 91 + 34      # the look, the writes, the slots' read-backs, the look after
    for nth in range(0, total + 2):
        path_in, path_out = os.path.join(out_dir, "y.txt"), os.path.join(out_dir, "yo.txt")
        with open(path_in, "w") as fh:
            fh.write("I " + bytes(256).hex() + f"\nX {nth}\nP {key.hex()}\nL\n")
        sim.run([os.path.join(out_dir, "obj", "tb_store"), f"+in={path_in}", f"+out={path_out}"])
        with open(path_out) as fh:
            answers = [line.split() for line in fh if line[0] == "D"]
        name = f"access {nth} of an install not answered"
        install, after = answers[0], answers[1]
        # D <cmd> <ok> <state> <counter> <nv_bad> <loaded>; state 0 no key, 3 ready
        if nth < total and install[1:3] + install[5:] != ["P", "0", "1", "0"]:
            if install[2] == "1" and after[2:5] == ["1", "3", "0"]:
                continue                                       # it was past the install's last access
            wrong.append(f"{name}: the install said {' '.join(install)}")
        elif after[1] != "L" or (after[3], after[4]) not in (("0", "0"), ("3", "0")) or after[5] != "0":
            wrong.append(f"{name}: afterwards {' '.join(after)}")
    return wrong


if __name__ == "__main__":
    unittest.main()

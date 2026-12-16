"""
Checks the signing circuit (`rtl/signer.v`) in simulation.

A script of steps is run: keys shifted in, `keygen`, `prepare`,
signatures. For every signature the bytes produced must equal the
reference signer's, a key made must be the one the model makes (which
tests/test_keygen.py holds to the reference's), and the compressions
done, in making a key, in `prepare` and in signing (chaining value in,
block, chaining value out), must be the model's: every one of them and
no other. Not in the model's order: a leaf's chains are made side by
side by however many cores there are, and what is held to here is what
was hashed, not when.

The scripts make their keys with a stateless tree of height 3, not the
draft's 9, to keep them short; `FullKey` makes one of the real size.
"""
import dataclasses
import os
import random
import unittest

from tests import sim
from tests import test_model as tm
from model import keygen, sf_sign, sl_sign
from tests import test_sl_model as tsl

ref = tm.ref
FILES = sim.rtl("signer.v", "key_mem.v", "control.v", "key_port.v", "msg_hash.v", "sf_words.v", "chains.v", "tree.v", "spine.v", "signature.v", "hash_engine.v", "msg_former.v", "req_sender.v", "words_out.v", "sha_pool.v", "sha_core.v",
                "axi/axis_cyclic_demux.v", "axi/axis_cyclic_mux.v", "axi/axis_frame_mux.v", "axi/axis_skid.v", "byte_ram.v", "node_ram.v")
FAILED, DONE, USED_UP, SHAPE = 0, 1, 2, 3
SMALL = 3                           # the height of the stateless path's trees of one-time keys in the scripts,
SMALL_FORS = 7                      #   and of its few-time trees: four of the rows the chains make them in
SIZES = sl_sign.Sizes(fors_height=SMALL_FORS, xmss_height=SMALL)


def hex256(state):
    return "".join(f"{x:08x}" for x in state)


def as_lines(trace):
    """A trace as the testbench writes it, a line a compression; sorted,
    since the order they are done in is not the model's."""
    return sorted(f"C {hex256(s)} {block.hex()} {hex256(n)}" for _, s, block, n in trace)


@dataclasses.dataclass
class Step:
    """One step of a script and, once `expect` has walked it, what the
    hardware is to do there."""
    name: str
    op: str                         # K: a key, G: make a key of it, P: prepare, S: sign, D: damage a prepared node,
                                    # T: sign stateless, O: read the key out, M: the beginning of a message,
                                    # F: a response's header goes wrong in the next operation
    seckey: bytes = b""
    message: bytes = b""
    counter: int = 0
    which: str = ""                 # D: "L" a leaf, "S" a spine node
    depth: int = 0                  #    at this depth
    status: int = None
    ready: bool = None              # P: `ready` afterwards
    signature: bytes = b""          # S: the reference signer's bytes, where a signature is to come out
    pub: bytes = b""                # G: tree shape, depth and the public key afterwards
    lines: list = None              # the model's compressions
    tries: int = 0                  # S: grinding counters tried

    def text(self):
        return {"K": f"K {self.seckey.hex()}", "P": "P", "G": "G", "O": "O", "M": f"M {self.message.hex()}", "D": f"D {self.which} {self.depth}",
                "F": f"F {self.which} {self.depth}",
                "T": f"T {self.message.hex()}",
                "S": f"S {self.message.hex()} {self.counter}"}[self.op]


def key(name, seckey):
    return Step(name, "K", seckey=seckey)


def prepare(name):
    return Step(name, "P")


def seed_key(name, seed, shape, depth, filler=bytes(16)):
    """A seed and a tree, shifted in as a key whose two roots are still `filler`."""
    return Step(name, "K", seckey=seed + filler + bytes([shape, depth]) + filler)


def make_key(name):
    return Step(name, "G")


def read_out(name):
    return Step(name, "O")


def message_begun(name, some):
    return Step(name, "M", message=some)


def sign(name, message, counter):
    return Step(name, "S", message=message, counter=counter)


def sign_stateless(name, message):
    return Step(name, "T", message=message)


def damage(name, which, depth):
    return Step(name, "D", which=which, depth=depth)


def wrong_header(name, whose, clocks):
    """In the next operation, `clocks` in or later, an answer's header is
    not the one owed. "s" and "l": the hash engine loses count of what it
    was asked, or of what it has answered, and its own check sees it. "m",
    "c", "p", "k": a bit of the header of an answer to the message's
    hashes, the chains, the spine or the key's box is flipped on its way
    back, which only that box's own check can see."""
    return Step(name, "F", which=whose, depth=clocks)


def expect(script, height=SMALL, sizes=SIZES):
    """Fills in what each step is to give, from the model and the reference."""
    seckey, prepared, faulted = None, None, False
    for s in script:
        if s.op == "M":
            continue
        if s.op == "F":
            faulted = True
            continue
        if faulted and s.op in "GPST":
            # The pool answered with a header that was not expected: nothing comes of this
            # operation, or of any after it. How far each got is not the model's to say.
            s.status, s.ready, s.lines = FAILED, False, None
            continue
        if s.op == "K":
            seckey, prepared = s.seckey, None
        elif s.op == "T":
            # Needs nothing prepared and changes nothing prepared.
            trace = []
            made = sl_sign.sign(seckey, s.message, trace, sizes)
            s.lines, s.status = as_lines(trace), (DONE if made else FAILED)
            assert made.compressions == len(trace) == sizes.compressions
            if made:
                s.signature = tsl.reference_signature(seckey, s.message, sizes)
                assert made.signature == s.signature and s.signature[0] == 255
        elif s.op == "G":
            trace = []
            made = keygen.keygen(seckey[0:48], seckey[64], seckey[65], trace, height=height)
            prepared, s.ready, s.lines = None, False, as_lines(trace)
            if made is None:
                s.status = SHAPE if seckey[64] else USED_UP
                s.pub = seckey[64:66] + seckey[32:64] + seckey[66:82]      # nothing was put in
            else:
                assert made.compressions == len(trace)
                seckey, s.status = made.seckey, DONE
                s.pub = seckey[64:66] + made.pubkey
        elif s.op == "O":
            # The key as it stands, roots included. Reading it changes nothing.
            s.seckey, s.status, s.ready, s.lines = seckey, 0, prepared is not None, []
        elif s.op == "D":
            nodes = dict(prepared.leaves if s.which == "L" else prepared.spine)
            nodes[s.depth] = nodes[s.depth][:-1] + bytes([nodes[s.depth][-1] ^ 1])
            prepared = dataclasses.replace(prepared, **{"leaves" if s.which == "L" else "spine": nodes})
        elif s.op == "P":
            trace = []
            made = sf_sign.prepare(seckey, trace)
            prepared = made if made and made.ok else None
            s.lines, s.ready = as_lines(trace), prepared is not None
            s.status = (SHAPE if seckey[64] else USED_UP) if made is None else (DONE if made.ok else FAILED)
            if made:
                assert made.compressions == len(trace)
        else:
            shape, depth = seckey[64], seckey[65]
            s.lines = []
            if shape:
                s.status = SHAPE
            elif depth == 0 or s.counter > depth:
                s.status = USED_UP
            elif prepared is None:
                s.status = FAILED
            else:
                trace = []
                made = sf_sign.sign(seckey, s.message, s.counter, prepared, trace)
                s.lines = as_lines(trace)
                assert made.compressions == len(trace)
                s.status, s.tries = (DONE if made else FAILED), made.grind_tries
                if made:
                    # The reference signer's bytes, not the model's.
                    s.signature = ref.shrincs_sign(s.message, b"", seckey, s.counter, None)
                    assert s.signature[0] != ref.FXMSS_HEIGHT
                    assert made.signature == s.signature
    return script


def simulate(script, files=None, tag="signer", height=SMALL, fors_height=SMALL_FORS, lines=True, cores=1,
             patience=None):
    """Returns, per G, P, S, T and O step: (op, status, ready or signature, clocks, elapsed, compression
    lines), and for G the public part of the key as well, for O the key read out. An operation that
    has not ended after `patience` clocks ends the run: the results stop before it."""
    files = files or FILES
    sim.lint("signer", files)
    exe, out = sim.build(tag, "tb_signer.sv", files, params=[f"XMSS_HEIGHT={height}", f"FORS_HEIGHT={fors_height}", f"CORES={cores}"])
    path_in, path_out = os.path.join(out, "in.txt"), os.path.join(out, "out.txt")
    with open(path_in, "w") as fh:
        for s in script:
            fh.write(s.text() + "\n")
    sim.run([exe, f"+in={path_in}", f"+out={path_out}"] + ([] if lines else ["+nolines=1"])
            + ([f"+patience={patience}"] if patience else []))
    results, lines, last = [], [], None
    with open(path_out) as fh:
        for line in fh:
            parts = line.split()
            if parts[0] == "C":
                lines.append(line.strip())
            elif parts[0] == "P":
                results.append(["P", int(parts[1]), parts[2] == "1", int(parts[3]), int(parts[4]), lines])
                lines = []
            elif parts[0] == "G":
                results.append(["G", int(parts[1]), parts[2] == "1", int(parts[3]), int(parts[4]), lines,
                                bytes.fromhex(parts[5])])
                lines = []
            elif parts[0] == "O":
                results.append(["O", 0, parts[1] == "1", 0, 0, lines, bytes.fromhex(parts[2])])
                lines = []
            elif parts[0] in "RU":
                last = ["S" if parts[0] == "R" else "T", int(parts[1]), b"", int(parts[3]), int(parts[4]), lines]
                results.append(last)
                lines = []
            elif parts[0] == "S":
                last[2] = bytes.fromhex(parts[1])
    # The lines come as the cores finish: sorted, to be held against the model's.
    for r in results:
        r[5].sort()
    return [tuple(r) for r in results]


def disagreements(script, results):
    """What differs between what the RTL did and what it should have done."""
    out = []
    steps = [s for s in script if s.op in "GPSTO"]
    if len(results) != len(steps):
        return [f"{len(results)} results for {len(steps)} steps"]
    for s, (op, status, value, clocks, elapsed, lines, *more) in zip(steps, results):
        if op != s.op:
            return [f"{s.name}: a result of the wrong kind"]
        if status != s.status:
            out.append(f"{s.name}: status {status}, expected {s.status}")
        if s.op in "GPO" and value != s.ready:
            out.append(f"{s.name}: ready is {value}")
        if s.op == "G" and more[0] != s.pub:
            where = next(i for i, (a, b) in enumerate(zip(more[0], s.pub)) if a != b)
            out.append(f"{s.name}: the key made differs from the model's at byte {where} of shape, depth, public key")
        if s.op == "O" and more[0] != s.seckey:
            out.append(f"{s.name}: the key read out is not the key")
        if s.op in "ST" and value != s.signature:
            where = next((i for i, (a, b) in enumerate(zip(value, s.signature)) if a != b),
                         min(len(value), len(s.signature)))
            out.append(f"{s.name}: signature differs from the reference's at byte {where} "
                       f"({len(value)} bytes against {len(s.signature)})")
        if s.lines is not None and lines != s.lines:
            extra, missing = set(lines) - set(s.lines), set(s.lines) - set(lines)
            out.append(f"{s.name}: the compressions are not the model's ({len(lines)} done, {len(s.lines)} "
                       f"expected; {len(extra)} of them not the model's, {len(missing)} of the model's not done)")
        if abs(elapsed - clocks) > 2:
            out.append(f"{s.name}: says it took {elapsed} clocks, took {clocks}")
    return out


def build_script():
    rng = random.Random(0x52544C53)
    script = []
    first = tm.make_key(rng, 3)[0]
    script.append(key("a key", first))
    script.append(sign("signing before prepare", rng.randbytes(32), 0))
    for depth in (1, 2, 3, 9):
        seckey, _ = tm.make_key(rng, depth)
        script += [key(f"depth {depth}", seckey), prepare(f"depth {depth}, prepare")]
        for counter in range(depth + 2):                 # every signature, and one past the end
            script.append(sign(f"depth {depth}, signature {counter}", rng.randbytes(32), counter))
    seckey, _ = tm.make_key(rng, 20)                     # a 3-byte leaf index, and the 2-byte boundary
    script += [key("depth 20", seckey), prepare("depth 20, prepare")]
    for counter in (0, 7, 8, 15, 16, 19, 20):
        script.append(sign(f"depth 20, signature {counter}", rng.randbytes(32), counter))

    # A node of the prepared tree goes wrong afterwards: a signature whose
    # path has it is not reported as made; one whose path does not, is.
    script.append(damage("the leaf at depth 5 damaged", "L", 5))
    script.append(sign("depth 20, damaged leaf in the path", rng.randbytes(32), 9))        # leaf 10: path has leaves 9..1
    script.append(sign("depth 20, damaged leaf not in the path", rng.randbytes(32), 3))    # leaf 4: leaves 3..1
    # The damaged leaf is itself the one signed with: it is made anew by the chains for the
    # signature, and that one is folded, not the one kept. (Its own generator: the script's
    # other messages are what they were.)
    script.append(sign("depth 20, the damaged leaf is the one signed with", random.Random(0x4C454146).randbytes(32), 4))
    script.append(damage("the spine node at depth 4 damaged", "S", 4))
    script.append(sign("depth 20, damaged spine node in the path", rng.randbytes(32), 3))  # leaf 4: spine node 4
    script.append(sign("depth 20, damaged spine node not in the path", rng.randbytes(32), 2))
    script.append(prepare("depth 20, prepared again"))
    script.append(sign("depth 20, after preparing again", rng.randbytes(32), 9))

    # The same key shifted in again: what was prepared no longer counts.
    script.append(key("depth 20 again", seckey))
    script.append(sign("a key shifted in and not prepared", rng.randbytes(32), 4))

    seckey, _ = tm.make_key(rng, 3)
    script += [key("depth 3", seckey), prepare("depth 3, prepare")]
    script.append(sign("counter far past the end", rng.randbytes(32), 300))
    script.append(sign("counter with the low byte in range", rng.randbytes(32), 256 + 1))
    script.append(sign("signed after refusals", rng.randbytes(32), 2))
    wrong = seckey[:81] + bytes([seckey[81] ^ 1])
    script += [key("a key whose root is not its tree's", wrong), prepare("wrong root, prepare"),
               prepare("wrong root, prepare again")]         # and trying again does not make it right
    script.append(sign("wrong root, signature", rng.randbytes(32), 0))
    # The root is compared a word at a time: wrong in its first byte only, and in its sixth.
    for at in (66, 71):
        wrong = seckey[:at] + bytes([seckey[at] ^ 0x80]) + seckey[at + 1:]
        script += [key(f"a key whose root is wrong at byte {at - 66}", wrong), prepare(f"root wrong at byte {at - 66}, prepare")]
    # A key and a message that stop half way are followed by whole ones, which begin again from their first byte.
    script += [key("a key cut short", seckey[:30]), key("depth 3 after a key cut short", seckey),
               prepare("depth 3, prepare after a key cut short"),
               message_begun("a message cut short", rng.randbytes(5)),
               sign("signed after a message cut short", rng.randbytes(32), 0)]
    none = seckey[:64] + bytes([0, 0]) + seckey[66:]
    script += [key("a key with no stateful tree", none), prepare("no tree, prepare")]
    script.append(sign("no tree, signature", rng.randbytes(32), 0))
    balanced = seckey[:64] + bytes([1, 3]) + seckey[66:]
    script += [key("balanced tree", balanced), prepare("balanced, prepare")]
    script.append(sign("balanced, signature", rng.randbytes(32), 0))
    script += [key("depth 3 once more", seckey), prepare("depth 3, prepare once more")]
    script.append(sign("signed after other keys", rng.randbytes(32), 1))

    # Keys made here from a seed. A key made is not ready to sign with
    # until it is prepared; then every signature must be the reference's
    # for the key the model makes of that seed, both roots included.
    for depth in (1, 4):
        script += [seed_key(f"a seed, depth {depth}", rng.randbytes(48), 0, depth, rng.randbytes(16)),
                   make_key(f"made, depth {depth}"),
                   sign(f"made, depth {depth}, signing before prepare", rng.randbytes(32), 0),
                   prepare(f"made, depth {depth}, prepare")]
        for counter in range(depth + 2):
            script.append(sign(f"made, depth {depth}, signature {counter}", rng.randbytes(32), counter))
    script += [seed_key("a seed with a balanced tree", rng.randbytes(48), 1, 4), make_key("balanced, made"),
               seed_key("a seed with no tree", rng.randbytes(48), 0, 0), make_key("no tree, made"),
               sign("after keys that were not made", rng.randbytes(32), 0)]
    # A key made straight after another, with what the first left behind.
    script += [seed_key("another seed", rng.randbytes(48), 0, 2), make_key("made after another"),
               prepare("made after another, prepare"), sign("made after another, signature", rng.randbytes(32), 2)]
    # Made once more from what is held, with nothing shifted in since the
    # prepare: the same key, and again not ready until it is prepared.
    script += [make_key("made again"), sign("made again, signing before prepare", rng.randbytes(32), 0)]

    # Stateless signatures. They need the key and nothing prepared; and
    # what was prepared is as good afterwards as before.
    script += [sign_stateless("stateless, nothing prepared", rng.randbytes(32)),
               prepare("prepared after a stateless signature"),
               sign("stateful after it", rng.randbytes(32), 0)]
    for n in range(4):
        script.append(sign_stateless(f"stateless {n}", rng.randbytes(32)))
    script.append(sign("stateful after stateless ones, nothing prepared again", rng.randbytes(32), 1))
    made = keygen.keygen(rng.randbytes(48), 0, 3, height=SMALL)
    script += [key("a whole key shifted in", made.seckey),
               sign_stateless("stateless with a key just shifted in", rng.randbytes(32)),
               sign_stateless("the same message twice", rng.randbytes(32))]
    script.append(sign_stateless("the same message again", script[-1].message))
    # A key whose stateless root is not its tree's: all the work, and no signature.
    wrong = made.seckey[:48] + bytes([made.seckey[48] ^ 0x40]) + made.seckey[49:]
    script += [key("a key whose stateless root is wrong", wrong),
               sign_stateless("stateless, wrong root", rng.randbytes(32)),
               sign_stateless("stateless, wrong root, again", rng.randbytes(32))]   # and trying does not make it right
    # A balanced stateful tree, which this does not sign with, does not stop a stateless signature.
    balanced = made.seckey[:64] + bytes([1, 3]) + made.seckey[66:]
    script += [key("a balanced-tree key", balanced), sign_stateless("stateless, balanced-tree key", rng.randbytes(32))]
    # The key read out, as the store reads it to write it down: all 82
    # bytes in order, the two roots made here among them; and it changes
    # nothing: what was prepared still signs.
    script += [seed_key("a seed to be read out", rng.randbytes(48), 0, 3, rng.randbytes(16)),
               make_key("made, to be read out"), read_out("a made key read out"),
               prepare("prepared after being read out"), sign("signed after being read out", rng.randbytes(32), 1),
               read_out("read out when prepared"), sign("signed after being read out again", rng.randbytes(32), 2),
               sign_stateless("stateless after being read out", rng.randbytes(32))]
    return expect(script)


class Signer(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.script = build_script()
        cls.steps = [s for s in cls.script if s.op in "GPSTO"]
        cls.got = simulate(cls.script)

    def test_signatures_and_compressions(self):
        self.assertEqual(disagreements(self.script, self.got), [])

    def test_the_script_is_what_it_claims(self):
        signed = [s for s in self.steps if s.op == "S" and s.status == DONE]
        self.assertGreaterEqual(len(signed), 30)
        sizes = {len(s.signature) for s in signed}
        self.assertIn(548, sizes)                        # a first signature
        self.assertTrue(any(s.signature[17:19] == b"\x00\x01" for s in signed))     # a two-byte leaf index
        tries = [s.tries for s in signed]
        self.assertTrue(min(tries) < 10 and max(tries) > 100, tries)                 # short and long grinds
        # Refused: before prepare, a key shifted in again, the wrong root; and a damaged node, twice.
        refused = [s for s in self.steps if s.op == "S" and s.status == FAILED]
        self.assertEqual(sum(not s.lines for s in refused), 3 + 3)                  # and a key made, not prepared
        self.assertEqual(sum(bool(s.lines) for s in refused), 2)
        # Past each end (6), far past (2), no tree (2), no tree to make and signing after (2).
        self.assertEqual(sum(s.status == USED_UP for s in self.steps), 6 + 2 + 2 + 2)
        self.assertEqual(sum(s.status == SHAPE for s in self.steps), 2 + 1)
        made = [s for s in self.steps if s.op == "G" and s.status == DONE]
        self.assertEqual(len(made), 5)
        self.assertEqual([len(s.lines) for s in made],
                         [1 + 8 * 570 + 7 + (d + 1) * 521 + d for d in (1, 4, 2, 2, 3)])
        self.assertEqual(made[2].pub, made[3].pub)
        self.assertEqual([s.status for s in self.steps if s.op == "P"].count(FAILED), 2 + 2)
        # The key read out: one just made (its roots are not what was shifted in), and one prepared.
        out = [s for s in self.script if s.op == "O"]
        seed = next(s for s in self.script if s.name == "a seed to be read out")
        self.assertEqual(len(out), 2)
        self.assertEqual(out[0].seckey, out[1].seckey)
        self.assertEqual(out[0].seckey[:48], seed.seckey[:48])
        self.assertNotEqual(out[0].seckey[48:64], seed.seckey[48:64])
        self.assertNotEqual(out[0].seckey[66:], seed.seckey[66:])
        self.assertEqual((out[0].ready, out[1].ready), (False, True))
        self.assertEqual(self.steps[self.steps.index(out[1]) + 1].status, DONE)
        stateless = [s for s in self.steps if s.op == "T"]
        self.assertEqual([s.status for s in stateless], [DONE] * 8 + [FAILED, FAILED, DONE, DONE])
        self.assertTrue(all(len(s.signature) == SIZES.signature_bytes for s in stateless if s.status == DONE))
        self.assertEqual(stateless[6].signature, stateless[7].signature)          # the same message twice
        self.assertEqual(len({s.signature for s in stateless}), 10)               # otherwise all different, one empty

    def test_clocks(self):
        # A compression is 66 clocks, and with one core they are done one after another: a
        # request is taken while the one before it is hashed, so there is little between them.
        for s, (_, status, _, clocks, _, lines, *_) in zip(self.steps, self.got):
            if lines:
                self.assertTrue(66 * len(lines) < clocks < 84 * len(lines), (s.name, clocks, len(lines)))


class Cores(unittest.TestCase):
    """The same script with more cores in the pool. Keys and signatures
    must be what they were, and the compressions the same ones."""

    def run_with(self, cores):
        script = build_script()
        got = simulate(script, tag=f"signer_c{cores}", cores=cores)
        self.assertEqual(disagreements(script, got), [])
        return script, got

    def test_four_cores(self):
        script, got = self.run_with(4)
        steps = [s for s in script if s.op in "GPSTO"]
        # Everything that is mostly leaves takes well under half the clocks it takes with one core.
        clocks = {s.name: g[3] for s, g in zip(steps, got)}
        single = {s.name: g[3] for s, g in zip(steps, simulate(build_script()))}
        for name in ("stateless 0", "made, depth 4", "depth 20, prepare"):
            print(f"\n    {name}: {single[name]} clocks with one core, {clocks[name]} with four", end="")
            self.assertLess(clocks[name], 0.45 * single[name], name)

    def test_two_and_eight_cores(self):
        for cores in (2, 8):
            self.run_with(cores)


class Quick(unittest.TestCase):
    """Half a minute's worth for work in progress (./quick.sh): one key made
    from a seed, prepared, signed with three times and once stateless, with
    two cores (bytes against the reference, compressions against the
    model); and twelve more stateless signatures' bytes. It is not the
    script: what it passes has not been shown to be right."""

    def test_a_key_three_signatures_and_a_stateless_one(self):
        rng = random.Random(0x515549434B)
        script = [seed_key("a seed", rng.randbytes(48), 0, 2, rng.randbytes(16)), make_key("made"), prepare("prepare")]
        script += [sign(f"signature {c}", rng.randbytes(32), c) for c in range(3)]
        script += [sign_stateless("stateless", rng.randbytes(32))]
        got = simulate(expect(script), tag="signer_quick", cores=2)
        self.assertEqual(disagreements(script, got), [])
        self.assertEqual([g[1] for g in got], [DONE] * 6)

    def test_twelve_stateless_signatures(self):
        script = twelve_stateless()
        got = simulate(script, tag="signer_twelve", lines=False, cores=2)
        self.assertEqual(disagreements(script, got), [])


def twelve_stateless():
    """A key and twelve stateless signatures, to be run with two cores: bytes against the
    reference. One stateless signature is not enough: which nodes a signature has, and when
    they come by, differs with every message. (With these very messages and two cores, two of
    the first three came out wrong when a tree's copy of a leaf to the signature could be
    broken into by its copy of a join's answer; one signature, and every test with one core
    or four, passed.)"""
    rng = random.Random(1002)
    seed, filler = rng.randbytes(48), rng.randbytes(16)
    script = expect([seed_key("a seed", seed, 0, 2, filler), make_key("made")])
    script[1].lines = None
    seckey = keygen.keygen(seed, 0, 2, height=SMALL).seckey
    for i in range(12):
        s = sign_stateless(f"stateless {i}", rng.randbytes(32))
        s.status, s.signature = DONE, tsl.reference_signature(seckey, s.message, SIZES)
        script.append(s)
    return script


def deep_key():
    """A key deeper than 64 leaves, prepared, and signed with at leaves on both sides of
    32 and of 64: the leaf's index in the message's hashes is then more than four bytes
    (two pieces), and past 64 no longer."""
    rng = random.Random(0x44454550)
    seckey, _ = tm.make_key(rng, 70)
    script = [key("depth 70", seckey), prepare("depth 70, prepare")]
    script += [sign(f"depth 70, signature {c}", rng.randbytes(32), c) for c in (0, 31, 32, 33, 63, 64, 65, 70)]
    return expect(script)


class DeepKey(unittest.TestCase):
    def test_leaves_past_32_and_past_64(self):
        script = deep_key()
        got = simulate(script, tag="signer_deep", cores=4)
        self.assertEqual(disagreements(script, got), [])
        self.assertEqual([s.status for s in script[1:]], [DONE] * 9)


def fault_scripts():
    """Six short scripts in which an answer's header is once not the one
    owed. Every request is numbered by the hash engine and the number
    checked when the answer comes back ("s", "l": the engine made to lose
    count); and each box holds the header of an answer against the one it
    sent ("m", "c", "p", "k": a bit of it flipped on the way back, which
    the engine's count does not see). Nothing may come of an operation in
    which a header was wrong, nor of any after it."""
    out = []
    for whose in "slmcpk":
        rng = random.Random(0x464C54 + ord(whose))
        seckey, _ = tm.make_key(rng, 3)
        script = [key("a key", seckey), prepare("prepare"), sign("a signature", rng.randbytes(32), 0),
                  wrong_header("a wrong header", whose, 3000 if whose in "sl" else 0)]
        after = [sign("a signature when a header was wrong", rng.randbytes(32), 1),
                 sign("a signature after that", rng.randbytes(32), 2),
                 sign_stateless("a stateless signature after that", rng.randbytes(32))]
        # (The key's box is answered only when the engine is loaded, which a stateful
        # signature does not do: there the stateless signature comes first.)
        script += (after[2:] + after[:2] if whose == "k" else after) + [prepare("prepare after that")]
        out.append(expect(script))
    return out


class Faults(unittest.TestCase):
    def test_a_wrong_header_ends_it(self):
        for n, script in enumerate(fault_scripts()):
            got = simulate(script, tag=f"signer_fault{n}", cores=2)
            self.assertEqual(disagreements(script, got), [])
            steps = [s for s in script if s.op in "GPSTO"]
            self.assertEqual([s.status for s in steps], [DONE, DONE, FAILED, FAILED, FAILED, FAILED])
            self.assertEqual([g[2] for g in got[2:5]], [b"", b"", b""])          # and no signature is read out


class LargestKey(unittest.TestCase):
    """A key of depth 255, the size a wallet would use: preparing it, its
    first signature, one deep enough for an 8-byte leaf index, and its
    last two. About ten million clocks, nearly all of them `prepare`, so
    this is kept out of the script the deliberate breaks are run against."""

    def test_prepare_first_deep_and_last(self):
        rng = random.Random(0x4C4B)
        seckey, pubkey = tm.make_key(rng, 255)
        script = [key("depth 255", seckey), prepare("depth 255, prepare")]
        script += [sign(f"depth 255, signature {c}", rng.randbytes(32), c) for c in (0, 200, 254, 255)]
        got = simulate(expect(script), tag="signer_255")
        self.assertEqual(disagreements(script, got), [])
        steps = script[1:]
        for s, (_, _, value, clocks, _, lines, *_) in zip(steps, got):
            print(f"\n    {s.name}: {len(lines)} compressions, {clocks} clocks", end="")
            if s.op == "S":
                self.assertTrue(ref.shrincs_verify(s.message, value, b"", pubkey), s.name)
        self.assertEqual(len(steps[0].lines), 256 * 521 + 255 + 1)
        self.assertEqual([len(g[2]) for g in got[1:]], [548, 3755, 4619, 4619])


class FullKey(unittest.TestCase):
    """A key of the real size made from a seed: the stateless tree of
    height 9 and a stateful tree of depth 255. The key must be the
    reference key generator's, and the compressions the model's: 425,983
    of them, 30 million clocks."""

    def test_the_reference_s_key(self):
        rng = random.Random(0x46554C4C)
        seed = rng.randbytes(48)
        script = [seed_key("a seed", seed, 0, 255), make_key("a full key made"),
                  prepare("a full key, prepare"), sign("a full key, signature", rng.randbytes(32), 0)]
        got = simulate(expect(script, height=keygen.XMSS_HEIGHT), tag="signer_full", height=keygen.XMSS_HEIGHT)
        self.assertEqual(disagreements(script, got), [])
        seckey, pubkey = ref.shrincs_keygen(seed, bytes([0, 255]))
        self.assertEqual(got[0][6], bytes([0, 255]) + pubkey)
        self.assertEqual(len(got[0][5]), 425982 + 1)
        self.assertEqual(got[2][2], ref.shrincs_sign(script[3].message, b"", seckey, 0, None))
        print(f"\n    a full key: {len(got[0][5])} compressions, {got[0][3]} clocks", end="")


class FullStateless(unittest.TestCase):
    """A stateless signature of the draft's size: ten few-time trees of
    8,192 leaves and five trees of 512 one-time keys, 1,707,518
    compressions, 115 million clocks. Checked by its bytes against the
    reference signer (the compressions themselves are compared at small
    sizes, where there are few enough to write down)."""

    def test_the_reference_s_signature(self):
        rng = random.Random(0x46534C)
        made = keygen.keygen(rng.randbytes(48), 0, 2)
        message = rng.randbytes(32)
        script = [key("a key", made.seckey), sign_stateless("a full stateless signature", message)]
        got = simulate(script, tag="signer_full_sl", height=keygen.XMSS_HEIGHT,
                       fors_height=sl_sign.FORS_HEIGHT, lines=False)
        (op, status, signature, clocks, elapsed, _), = got
        self.assertEqual((op, status, len(signature)), ("T", DONE, 5777))
        self.assertEqual(signature, ref.shrincs_sign(message, b"", made.seckey, None, None))
        self.assertTrue(ref.shrincs_verify(message, signature, b"", made.pubkey))
        self.assertTrue(66 * 1707518 < clocks < 70 * 1707518 and abs(elapsed - clocks) <= 2, (clocks, elapsed))
        print(f"\n    a full stateless signature: {clocks} clocks", end="")


if __name__ == "__main__":
    unittest.main()

"""
The signer as an application (`rtl/signer_app.v`, `rtl/signer_page.v`):
requests in and responses out as records on two byte streams, and the
register page, with the block-RAM stand-in for its memory.

Every signature that comes out is compared with the reference signer's
bytes for the counter the response names. The stateless path's trees
have height 3 here.
"""
import os
import random
import unittest

from host import records, regmap
from model import keygen, sl_sign
from model import store as store_model
from tests import sim
from tests import test_model as tm
from tests import test_sl_model as tsl

ref = tm.ref
FILES = sim.rtl("signer_app.v", "rec_codec.v", "signer_ctl.v", "key_maker.v", "signer_page.v", "seed_source.v", "store.v", "signer.v", "key_mem.v", "control.v", "key_port.v", "msg_hash.v", "sf_words.v", "chains.v", "tree.v", "spine.v", "signature.v", "hash_engine.v", "msg_former.v", "req_sender.v", "words_out.v", "sha_pool.v", "sha_core.v", "axi/axis_cyclic_demux.v", "axi/axis_cyclic_mux.v", "axi/axis_frame_mux.v", "axi/axis_skid.v", "byte_ram.v", "node_ram.v", "nv_ram.v",
                rtl_dir=os.environ.get("SIGNER_RTL_DIR"))
TAG = os.environ.get("SIGNER_SIM_TAG", "")
SMALL = 3
SIZES = sl_sign.Sizes(fors_height=SMALL, xmss_height=SMALL)
R = regmap.REG
OKAY, SLVERR = 0, 2
ST_BUSY, ST_PREPARED, ST_MEMORY, ST_SEED_OPEN, ST_TEST = 1 << 0, 1 << 3, 1 << 4, 1 << 5, 1 << 6


def key_state(word):
    return (word >> 1) & 3


def run_app(tag, steps, test=1, cores=1, files=None):
    """`steps`: tuples of a testbench step's letter and its numbers (a
    request's bytes for "q"). Returns what came out, in order: ("A",
    Response or None, the bytes), ("R", address, word, response),
    ("W", address, response), "#reset"."""
    files = files or FILES
    sim.lint("signer_app", [f for f in files if not f.endswith("nv_ram.v")], params=[f"TEST={test}"])
    exe, out = sim.build(tag + TAG, "tb_app.sv", files,
                         params=[f"XMSS_HEIGHT={SMALL}", f"FORS_HEIGHT={SMALL}", f"CORES={cores}", f"TEST={test}"])
    path = os.path.join(out, "script.txt")
    with open(path, "w") as fh:
        for step in steps:
            if step[0] == "q":
                fh.write(f"q {bytes(step[1]).hex()}\n")
            else:
                fh.write(" ".join([step[0]] + ([f"{v:x}" for v in step[1:]] or ["0"])) + "\n")
    got = []
    for line in sim.run([exe, f"+script={path}"]).splitlines():
        parts = line.split()
        if line == "#reset":
            got.append(line)
        elif parts and parts[0] == "A":
            data = bytes.fromhex(parts[1])
            got.append(("A", records.response(data), data))
        elif parts and parts[0] == "R":
            got.append(("R", int(parts[1], 16), int(parts[2], 16), int(parts[3])))
        elif parts and parts[0] == "W":
            got.append(("W", int(parts[1], 16), int(parts[2])))
    return got


def answers(got):
    return [g[1] for g in got if g[0] == "A"]


def reads(got):
    return [g for g in got if g[0] == "R"]


def writes(got):
    return [g for g in got if g[0] == "W"]


def make_key(seed, depth, export=False):
    """The steps that make a key from `seed` in a test build, and wait for it."""
    words = [int.from_bytes(seed[4 * i:4 * i + 4], "little") for i in range(12)]
    return ([("W", R["SEED_IN"] + 4 * i, w) for i, w in enumerate(words)]
            + [("W", R["KEY_DEPTH"], depth),
               ("W", R["MAKE_KEY"], regmap.MAKE_KEY_MAGIC | (regmap.MAKE_KEY_EXPORT if export else 0)), ("i",)])


def own_key(depth, export=False):
    """The steps that have the device make a key from its own seed, and wait for it."""
    return [("W", R["KEY_DEPTH"], depth),
            ("W", R["MAKE_KEY"], regmap.MAKE_KEY_MAGIC | (regmap.MAKE_KEY_EXPORT if export else 0)), ("i",)]


WINDOW = 1024                           # samples the seed source folds into a bit
LAG = 2                                 # clocks from the oscillators' bit to the fold


def stand_in_seed():
    """The first seed the device makes of the testbench's stand-in for its oscillators (a
    shift register, sim/tb_app.sv): every sample of a window folded into a bit by XOR, the
    first window left out, the bits into bytes high bit first."""
    state, bits = 0x2f6e2b1, []
    for _ in range(WINDOW * 385):
        bits.append(state & 1)
        state = ((state << 1) & 0x7FFFFFFF) | (((state >> 30) ^ (state >> 27)) & 1)
    seed = bytearray(48)
    for k in range(384):
        fold = 0
        for i in range(WINDOW * (k + 1), WINDOW * (k + 2)):
            fold ^= bits[max(i - LAG, 0)]
        seed[k // 8] |= fold << (7 - k % 8)
    return bytes(seed)


def read_block(name, words=12):
    return [("R", R[name] + 4 * i) for i in range(words)]


def as_bytes(rows):
    """The bytes of a run of page reads (each must have answered OKAY)."""
    assert all(r[3] == OKAY for r in rows), rows
    return b"".join(r[2].to_bytes(4, "little") for r in rows)


class App(unittest.TestCase):
    def check_signature(self, answer, seckey, pubkey, message, counter):
        self.assertTrue(answer is not None and answer.signed and not answer.stateless, answer)
        self.assertEqual(answer.counter, counter)
        self.assertEqual(answer.signature, ref.shrincs_sign(message, b"", seckey, counter, None))
        self.assertTrue(ref.shrincs_verify(message, answer.signature, b"", pubkey))

    def check_stateless(self, answer, seckey, pubkey, message):
        self.assertTrue(answer is not None and answer.signed and answer.stateless, answer)
        self.assertEqual(answer.counter, 0)
        self.assertEqual(answer.signature, tsl.reference_signature(seckey, message, SIZES))
        self.assertTrue(tsl.reference_accepts(pubkey, message, answer.signature, SIZES))

    def test_a_key_s_life(self):
        rng = random.Random(0x415050)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 3, height=SMALL)
        m = [rng.randbytes(32) for _ in range(10)]
        steps = [("R", R["APP_ID"]), ("R", R["APP_VER"]), ("R", R["STATE"]), ("R", R["PARAMS"])]
        steps += read_block("PUBKEY") + [("R", R["TREE"])]
        steps += [("q", records.request(m[0], 7)), ("l", 1)]                       # no key: refused
        steps += make_key(seed, 3)
        steps += [("R", R["STATE"]), ("R", R["COUNTER"]), ("R", R["TREE"])] + read_block("PUBKEY")
        steps += [("R", R["CLOCKS_KEY"]), ("R", R["CLOCKS_TREE"])]
        steps += [("W", R["MAKE_KEY"], regmap.MAKE_KEY_MAGIC)]                     # refused: a key is there
        for k in range(4):                                                         # the four one-time leaves
            steps += [("q", records.request(m[1 + k], 100 + k)), ("l", 2 + k)]
        steps += [("R", R["CLOCKS_SIGN"]), ("R", R["CLOCKS_TOTAL"])]
        steps += [("q", records.request(m[5], 200)), ("l", 6)]                     # none left: stateless by itself
        steps += [("q", records.request(m[6], 201, stateless=True)), ("l", 7)]     # and when asked
        steps += [("W", R["FALLBACK"], 0), ("q", records.request(m[7], 202)), ("l", 8)]     # not allowed: refused
        steps += [("W", R["FALLBACK"], 1), ("q", records.request(m[8], 203, key=1)), ("l", 9)]   # no such key
        steps += [("R", R["STATE"]), ("R", R["COUNTER"])]
        got = run_app("app_life", steps)
        a, r, w = answers(got), reads(got), writes(got)
        self.assertEqual(len(a), 9)

        self.assertEqual([x[2] for x in r[0:2]], [regmap.APP_ID, regmap.APP_VER])
        self.assertEqual((key_state(r[2][2]), r[2][2] & ST_TEST, r[2][2] & ST_BUSY), (0, ST_TEST, 0))
        self.assertEqual(r[3][2], (SMALL << 16) | (SMALL << 8) | 1)
        self.assertEqual(as_bytes(r[4:16]), bytes(48))                             # no key: no public key
        self.assertEqual(r[16][2], 0)
        self.assertEqual((a[0].tag, a[0].refused, a[0].causes, a[0].signature), (7, True, {regmap.NO_KEY}, b""))

        self.assertTrue(all(x[2] == OKAY for x in w[:14]), w[:14])                 # the seed, the depth, make-key
        state, counter, tree = r[17][2], r[18][2], r[19][2]
        self.assertEqual((key_state(state), state & ST_PREPARED, state & ST_SEED_OPEN, (state >> 8) & 3),
                         (3, ST_PREPARED, 0, 1))
        self.assertEqual((counter, tree), (0, 3 << 8))
        self.assertEqual(as_bytes(r[20:32]), made.pubkey)
        work = (1 + 8 * 570 + 7 + 4 * 521 + 3) + SIZES.compressions       # the key, and the stateless signature that checks it
        self.assertTrue(66 * work < r[32][2] < 84 * work, r[32][2])
        self.assertTrue(4 * 521 * 66 < r[33][2] < 4 * 521 * 84, r[33][2])
        self.assertEqual(w[14][2], SLVERR)

        for k in range(4):
            self.assertEqual(a[1 + k].tag, 100 + k)
            self.check_signature(a[1 + k], made.seckey, made.pubkey, m[1 + k], k)
        self.assertTrue(530 * 66 < r[34][2] < 100000, r[34][2])                    # the signer's own clocks
        self.assertTrue(100 < r[35][2] - r[34][2] < 1000, (r[35][2], r[34][2]))    # and with the reservation
        self.check_stateless(a[5], made.seckey, made.pubkey, m[5])
        self.check_stateless(a[6], made.seckey, made.pubkey, m[6])
        self.assertEqual((a[5].tag, a[6].tag), (200, 201))
        self.assertEqual((a[7].refused, a[7].causes, a[7].tag), (True, {regmap.NO_LEAF}, 202))
        self.assertEqual((a[8].refused, a[8].causes, a[8].tag), (True, {regmap.NO_KEY}, 203))
        self.assertEqual((key_state(r[36][2]), r[37][2]), (2, 4))
        # Nothing secret comes out on the record path or in what was read of the page.
        out = b"".join(g[2] for g in got if g[0] == "A") + as_bytes(r[20:32])
        for secret in (seed[0:16], seed[16:32]):
            self.assertNotIn(secret, out)

    def test_a_damaged_request_gets_no_answer_and_spends_nothing(self):
        rng = random.Random(0x44414D)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 6, height=SMALL)
        m = [rng.randbytes(32) for _ in range(3)]
        good = records.request(m[1], 50)
        flipped = bytearray(good)
        flipped[5] ^= 0x10                                    # a bit of the message
        wrong_crc = good[:-1] + bytes([good[-1] ^ 1])
        steps = make_key(seed, 6) + [("q", records.request(m[0], 1)), ("l", 1)]
        # And frames of the wrong length whose last byte is the right CRC for what came before it.
        other = [body + bytes([records.crc8(body, regmap.CRC_REQUEST)])
                 for body in (good[:19], good[:38], good[:39] + b"\x00", good[:39] + bytes(4), good[:39] + bytes(60))]
        # 64 bytes and then a whole request, in one frame: a count that came round would take it.
        other.append(rng.randbytes(64) + good)
        damaged = [wrong_crc, bytes(flipped), good[:39], good + b"\x00", good + bytes(40), good[:1], bytes(40)] + other
        for bad in damaged:
            steps += [("q", bad), ("e",), ("w", 3000)]
        steps += [("g", 1), ("q", records.request(m[2], 2)), ("l", 2), ("w", 3000), ("R", R["COUNTER"])]
        got = run_app("app_damaged", steps)
        a = answers(got)
        self.assertEqual([x.tag for x in a], [1, 2])          # the thirteen in between were dropped whole
        self.check_signature(a[0], made.seckey, made.pubkey, m[0], 0)
        self.check_signature(a[1], made.seckey, made.pubkey, m[2], 1)      # and spent nothing
        self.assertEqual(reads(got)[-1][2], 2)

    def test_nothing_is_taken_or_signed_while_a_response_waits(self):
        rng = random.Random(0x4250)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 6, height=SMALL)
        m = [rng.randbytes(32) for _ in range(5)]
        steps = make_key(seed, 6)
        steps += [("t", 0)] + [("q", records.request(m[k], 300 + k)) for k in range(3)]
        steps += [("w", 400000), ("R", R["COUNTER"]), ("R", R["STATE"])]           # time for all three, were they made
        steps += [("t", 2), ("l", 3), ("i",), ("R", R["COUNTER"])]
        # Taken now and then, with pauses between the requests' bytes too.
        steps += [("g", 1), ("q", records.request(m[3], 303)), ("q", records.request(m[4], 304, stateless=True)),
                  ("l", 5), ("i",), ("R", R["COUNTER"])]
        # A response taken all but for its last byte still waits: the next request is not begun.
        more = [rng.randbytes(32) for _ in range(2)]
        steps += [("W", R["FALLBACK"], 0), ("g", 0), ("t", 3), ("q", records.request(more[0], 305)),
                  ("q", records.request(more[1], 306)), ("w", 400000), ("R", R["COUNTER"]), ("t", 1), ("l", 7)]
        got = run_app("app_backpressure", steps)
        a, r = answers(got), reads(got)
        self.assertEqual(r[4][2], 5)
        self.check_signature(a[5], made.seckey, made.pubkey, more[0], 4)
        self.check_signature(a[6], made.seckey, made.pubkey, more[1], 5)
        # While nobody took the first response: one leaf spent, the device waiting, the others not begun.
        self.assertEqual((r[0][2], r[1][2] & ST_BUSY), (1, ST_BUSY))
        self.assertEqual([x.tag for x in a], [300, 301, 302, 303, 304, 305, 306])
        for k in range(4):
            self.check_signature(a[k], made.seckey, made.pubkey, m[k], k)
        self.check_stateless(a[4], made.seckey, made.pubkey, m[4])
        self.assertEqual((r[2][2], r[3][2]), (3, 4))

    def test_the_device_is_busy_until_a_response_has_gone(self):
        """A response taken as far as twenty bytes of its signature and no further: the device
        still says it is busy. (Requests are held back by the response's byte on the way out
        in any case; this is what the page is told, and what making a key or wiping wait on.)"""
        rng = random.Random(0x42555359)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 6, height=SMALL)
        message = rng.randbytes(32)
        steps = make_key(seed, 6) + [("t", 4), ("q", records.request(message, 77)), ("w", 400000), ("R", R["STATE"]),
                                     ("t", 1), ("l", 1), ("i",), ("R", R["STATE"])]
        got = run_app("app_busy", steps)
        a, r = answers(got), reads(got)
        self.assertEqual((r[-2][2] & ST_BUSY, r[-1][2] & ST_BUSY), (ST_BUSY, 0))
        self.check_signature(a[0], made.seckey, made.pubkey, message, 0)

    def test_the_seed_window(self):
        rng = random.Random(0x53454544)
        seeds = [rng.randbytes(48) for _ in range(4)]
        wipe = [("W", R["WIPE"], regmap.WIPE_MAGIC), ("i",)]
        block = read_block("SEED")
        steps = make_key(seeds[0], 2) + block + [("R", R["STATE"])]                # not asked for: closed
        steps += wipe + make_key(seeds[1], 2, export=True) + [("R", R["STATE"])] + block + block
        steps += [("W", R["SEED_TAKEN"], 0), ("R", R["STATE"])] + block           # closed by the write
        steps += wipe + make_key(seeds[2], 2, export=True) + block
        steps += [("q", records.request(rng.randbytes(32), 1)), ("l", 1), ("i",)] + block   # by the first request
        steps += wipe + make_key(seeds[3], 2, export=True) + block + [("r", 10)] + block   # by the power going
        steps += [("R", R["STATE"])]
        got = run_app("app_seed", steps)
        r = reads(got)
        blocks = [as_bytes(r[i:i + 12]) for i in (0, 14, 26, 39, 51, 63, 75, 87)]
        self.assertEqual(blocks[0], bytes(48))
        self.assertEqual(r[12][2] & ST_SEED_OPEN, 0)
        self.assertEqual(r[13][2] & ST_SEED_OPEN, ST_SEED_OPEN)
        self.assertEqual(blocks[1:3], [seeds[1], seeds[1]])                        # read as often as wanted
        self.assertEqual((r[38][2] & ST_SEED_OPEN, blocks[3]), (0, bytes(48)))
        self.assertEqual(blocks[4:6], [seeds[2], bytes(48)])
        self.assertEqual(blocks[6:8], [seeds[3], bytes(48)])
        self.assertEqual((r[99][2] & ST_SEED_OPEN, key_state(r[99][2])), (0, 3))   # the key itself is still there
        self.assertEqual(r[99][2] & ST_PREPARED, ST_PREPARED)                      # and its tree prepared again
        # The seed that was shown is the key's: the reference makes the device's public key from it.
        self.assertTrue(all(a.signed for a in answers(got)))

    def test_what_the_page_refuses(self):
        rng = random.Random(0x524546)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 2, height=SMALL)
        words = [int.from_bytes(seed[4 * i:4 * i + 4], "little") for i in range(12)]
        magic = regmap.MAKE_KEY_MAGIC
        steps, want = [], []

        def write(name, value, answer, word=0):
            steps.append(("W", (R[name] if isinstance(name, str) else name) + 4 * word, value))
            want.append(answer)

        write("APP_ID", 5, SLVERR)                                 # read-only
        write("PUBKEY", 5, SLVERR)
        write(0xFC, 5, SLVERR)                                     # not there
        steps.append(("R", 0xFC))
        for i in range(5):
            write("SEED_IN", words[i], OKAY, i)
        write("MAKE_KEY", magic, SLVERR)                           # a seed begun and not whole: no key of it,
        write("SEED_IN", words[7], SLVERR, 7)                      # not the next word
        write("SEED_IN", words[5], OKAY, 5)                        # the next one is
        for i in range(12):                                        # from the first again
            write("SEED_IN", words[i], OKAY, i)
        write("SEED_IN", words[3], SLVERR, 3)                      # a whole seed is there: only a new first word
        steps += [("q", records.request(rng.randbytes(32), 8)), ("l", 1), ("i",)]
        for i in range(12):
            write("SEED_IN", words[i], OKAY, i)
        write("MAKE_KEY", 0x12345600, SLVERR)                      # not the word that makes a key
        write("KEY_DEPTH", 0, OKAY)
        write("MAKE_KEY", magic, SLVERR)                           # a tree of no depth
        write("KEY_DEPTH", 2, OKAY)
        write("WIPE", 1, SLVERR)                                   # not the word that wipes
        for i in range(12):                                        # the seed once more, and make-key at once after it
            write("SEED_IN", words[i], OKAY, i)
        write("MAKE_KEY", magic, OKAY)                             # and now it is made
        write("MAKE_KEY", magic, SLVERR)                           # (asked again while it is being made: no)
        steps += [("i",), ("R", R["STATE"])]
        write("SEED_IN", 1, SLVERR)                                # a key is there
        write("MAKE_KEY", magic, SLVERR)
        # While it works, the key memory is not to be read: a stateless signature is long enough to try.
        steps += [("q", records.request(rng.randbytes(32), 9, stateless=True)), ("e",), ("w", 2000),
                  ("R", R["PUBKEY"]), ("R", R["TREE"]), ("R", R["STATE"])]
        write("WIPE", regmap.WIPE_MAGIC, SLVERR)                   # nor is it wiped while it works
        steps += [("l", 2), ("i",), ("R", R["PUBKEY"])]
        got = run_app("app_refusals", steps)
        r = reads(got)
        self.assertEqual([x[2] for x in writes(got)], want)
        self.assertEqual((r[0][2], r[0][3]), (0, OKAY))
        self.assertEqual((key_state(r[1][2]), (r[1][2] >> 8) & 3), (3, 1))
        self.assertEqual([(x[2], x[3]) for x in r[2:4]], [(0, SLVERR), (0, SLVERR)])
        self.assertEqual((r[4][2] & ST_BUSY, r[4][3]), (ST_BUSY, OKAY))            # its state can always be read
        self.assertEqual(r[5][2].to_bytes(4, "little"), made.pubkey[0:4])
        self.assertEqual(answers(got)[0].causes, {regmap.NO_KEY})
        self.assertTrue(answers(got)[1].stateless)

    def test_a_memory_that_fails_once(self):
        rng = random.Random(0x4D454D)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 6, height=SMALL)
        m = [rng.randbytes(32) for _ in range(3)]
        steps = make_key(seed, 6) + [("q", records.request(m[0], 1)), ("l", 1), ("i",)]
        steps += [("f",), ("q", records.request(m[1], 2)), ("l", 2), ("R", R["STATE"])]
        steps += [("q", records.request(m[2], 3)), ("l", 3), ("i",), ("R", R["STATE"]), ("R", R["COUNTER"])]
        got = run_app("app_memfail", steps)
        a, r = answers(got), reads(got)
        self.check_signature(a[0], made.seckey, made.pubkey, m[0], 0)
        self.assertEqual((a[1].refused, a[1].causes, a[1].signature), (True, {regmap.MEMORY}, b""))
        self.assertEqual(r[0][2] & ST_MEMORY, ST_MEMORY)
        # The next one reads the key again, prepares its tree and signs: with the next counter.
        self.check_signature(a[2], made.seckey, made.pubkey, m[2], 1)
        self.assertEqual((r[1][2] & ST_MEMORY, key_state(r[1][2]), r[2][2]), (0, 3, 2))

    def test_the_memory_fails_while_a_key_is_made(self):
        rng = random.Random(0x4D4B46)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 2, height=SMALL)
        m = rng.randbytes(32)
        # The memory does not answer when the key made is to be stored: none is, and the page says so.
        # It was asked to show the seed, and shows none: the window is for a key that is stored.
        steps = [("f",)] + make_key(seed, 2, export=True) + [("R", R["STATE"])] + read_block("SEED")
        steps += make_key(seed, 2) + [("R", R["STATE"])]
        steps += read_block("PUBKEY") + [("q", records.request(m, 1)), ("l", 1)]
        got = run_app("app_makefail", steps)
        r = reads(got)
        self.assertEqual((key_state(r[0][2]), (r[0][2] >> 8) & 3, r[0][2] & ST_MEMORY), (0, 2, ST_MEMORY))
        self.assertEqual((r[0][2] & ST_SEED_OPEN, as_bytes(r[1:13])), (0, bytes(48)))
        r = r[12:]
        self.assertEqual((key_state(r[1][2]), (r[1][2] >> 8) & 3, r[1][2] & ST_MEMORY), (3, 1, 0))
        self.assertEqual(as_bytes(r[2:14]), made.pubkey)
        self.check_signature(answers(got)[0], made.seckey, made.pubkey, m, 0)

    def test_no_key_is_made_over_one_the_first_read_missed(self):
        # The memory holds a key, and does not answer when the device reads it at power-up:
        # the device then believes it has none, and takes a make-key. The store looks again
        # before it installs anything, finds the key and keeps it. No key was made, the page
        # says so, and the seed window (asked for) stays shut: what is in the key memory now
        # is the old key, whose seed was shown, or not, when IT was made.
        rng = random.Random(0x424F4F54)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 4, height=SMALL)
        m = [rng.randbytes(32) for _ in range(2)]
        steps = make_key(seed, 4) + [("q", records.request(m[0], 1)), ("l", 1), ("i",)]
        steps += [("f",), ("r", 10), ("R", R["STATE"])]
        steps += own_key(4, export=True) + [("R", R["STATE"])] + read_block("SEED") + read_block("PUBKEY")
        steps += [("R", R["COUNTER"]), ("q", records.request(m[1], 2)), ("l", 2)]
        got = run_app("app_bootfail", steps)
        r, w, a = reads(got), writes(got), answers(got)
        self.assertEqual((key_state(r[0][2]), r[0][2] & ST_MEMORY), (0, ST_MEMORY))
        self.assertEqual(w[-1][2], OKAY)                           # the make-key was taken
        state = r[1][2]
        self.assertEqual((key_state(state), (state >> 8) & 3, state & ST_SEED_OPEN), (3, 2, 0))
        self.assertEqual(as_bytes(r[2:14]), bytes(48))
        self.assertEqual(as_bytes(r[14:26]), made.pubkey)
        self.assertEqual(r[26][2], 1)
        self.check_signature(a[1], made.seckey, made.pubkey, m[1], 1)

    def test_after_a_key_that_was_not_made_the_memory_is_read_again(self):
        # As above, the device wrongly believes it has no key and takes a make-key; but this
        # time its seed source has stopped, so nothing is hashed and nothing offered to the
        # store. What is in the key memory then is part of a seed and not the device's key:
        # the store is read again, and finds the key that was there all the time.
        rng = random.Random(0x52454C4F)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 4, height=SMALL)
        m = [rng.randbytes(32) for _ in range(2)]
        steps = make_key(seed, 4) + [("q", records.request(m[0], 1)), ("l", 1), ("i",)]
        steps += [("f",), ("r", 10), ("R", R["STATE"]), ("o", 1)] + own_key(4, export=True) + [("o", 0)]
        steps += [("R", R["STATE"]), ("R", R["COUNTER"])] + read_block("PUBKEY") + read_block("SEED")
        steps += [("q", records.request(m[1], 2)), ("l", 2)]
        got = run_app("app_reload", steps)
        r, a = reads(got), answers(got)
        self.assertEqual((key_state(r[0][2]), r[0][2] & ST_MEMORY), (0, ST_MEMORY))
        state = r[1][2]
        self.assertEqual((key_state(state), (state >> 8) & 3, state & ST_SEED_OPEN, state & ST_PREPARED),
                         (3, 3, 0, ST_PREPARED))
        self.assertEqual((r[2][2], as_bytes(r[3:15]), as_bytes(r[15:27])), (1, made.pubkey, bytes(48)))
        self.check_signature(a[1], made.seckey, made.pubkey, m[1], 1)

    def test_a_key_that_fails_its_check_is_not_kept(self):
        # A key is checked before it is given to the store: one stateless signature with it must
        # fold up to its stateless root. Here that root goes wrong after it was made (a bit of it
        # in the key memory). The device then holds no key, nothing was written to the memory,
        # and the same make-key again, with nothing going wrong, gives the reference's key.
        rng = random.Random(0x4B43484B)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 4, height=SMALL)
        m = rng.randbytes(32)
        steps = [("k",)] + make_key(seed, 4) + [("R", R["STATE"])]
        steps += [("r", 10), ("R", R["STATE"])]                       # (after a reset the memory is read afresh)
        steps += make_key(seed, 4) + [("R", R["STATE"]), ("R", R["COUNTER"])] + read_block("PUBKEY")
        steps += [("q", records.request(m, 1)), ("l", 1)]
        got = run_app("app_keycheck", steps)
        r, a = reads(got), answers(got)
        self.assertEqual((key_state(r[0][2]), (r[0][2] >> 8) & 3), (0, 2))       # no key; the last make-key: not made
        self.assertEqual((key_state(r[1][2]), r[1][2] & ST_MEMORY), (0, 0))      # and none in the memory
        state = r[2][2]
        self.assertEqual((key_state(state), (state >> 8) & 3, state & ST_PREPARED), (3, 1, ST_PREPARED))
        self.assertEqual((r[3][2], as_bytes(r[4:16])), (0, made.pubkey))
        self.check_signature(a[0], made.seckey, made.pubkey, m, 0)

    def test_a_key_whose_tree_is_not_its_root_s(self):
        # A key in the memory whose stateful root is wrong (its record's checksum is right).
        # Its tree cannot be prepared, so no counter is asked for and none is spent; and it is
        # not signed stateless instead, for the store says a leaf is there. Asked for outright,
        # a stateless signature needs only the key.
        rng = random.Random(0x4B4244)
        made = keygen.keygen(rng.randbytes(48), 0, 4, height=SMALL)
        wrong = made.seckey[:81] + bytes([made.seckey[81] ^ 1])
        image = bytearray(256)
        self.assertTrue(store_model.provision(image, wrong))
        m = [rng.randbytes(32) for _ in range(3)]
        steps = [("x", (at << 8) | image[at]) for at in range(256)] + [("r", 10), ("R", R["STATE"])]
        steps += [("q", records.request(m[0], 1)), ("l", 1), ("q", records.request(m[1], 2)), ("l", 2),
                  ("R", R["COUNTER"]), ("q", records.request(m[2], 3, stateless=True)), ("l", 3), ("R", R["COUNTER"])]
        got = run_app("app_keybad", steps)
        a, r = answers(got), reads(got)
        self.assertEqual((key_state(r[0][2]), r[0][2] & ST_PREPARED), (3, 0))
        for x in a[:2]:
            self.assertEqual((x.refused, x.causes, x.counter, x.signature), (True, {regmap.KEY_BAD}, 0, b""))
        self.assertEqual(r[1][2], 0)
        self.check_stateless(a[2], wrong, wrong[32:64] + wrong[66:82], m[2])
        self.assertEqual(r[2][2], 0)

    def test_a_signature_that_does_not_lead_to_the_root_is_not_sent(self):
        rng = random.Random(0x434845)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 6, height=SMALL)
        m = [rng.randbytes(32) for _ in range(3)]
        # The leaf at depth 1 is in the path of every signature but the first.
        steps = make_key(seed, 6) + [("q", records.request(m[0], 1)), ("l", 1), ("i",), ("d", 1)]
        steps += [("q", records.request(m[1], 2)), ("l", 2), ("q", records.request(m[2], 3)), ("l", 3),
                  ("i",), ("R", R["COUNTER"])]
        got = run_app("app_check", steps)
        a = answers(got)
        self.check_signature(a[0], made.seckey, made.pubkey, m[0], 0)
        for counter, x in ((1, a[1]), (2, a[2])):
            # Refused, and it says which leaf was spent on it.
            self.assertEqual((x.refused, x.causes, x.counter, x.signature), (True, {regmap.CHECK}, counter, b""))
        self.assertEqual(reads(got)[-1][2], 3)

    def test_power_lost_to_the_logic(self):
        rng = random.Random(0x505752)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 30, height=SMALL)
        steps = make_key(seed, 30)
        sent = {}
        tag = 0
        # A reset at many moments of taking a request, reserving, signing and answering
        # (a reservation is some 300 clocks with this memory, a signature some 40,000).
        for delay in (5, 30, 60, 100, 150, 200, 260, 320, 400, 1000, 20000, 39000, 41000, 43000, 60000):
            sent[tag] = rng.randbytes(32)
            steps += [("q", records.request(sent[tag], tag)), ("r", delay)]
            tag += 1
            sent[tag] = rng.randbytes(32)
            steps += [("q", records.request(sent[tag], tag)), ("e",), ("i",), ("w", 500)]
            tag += 1
        steps += [("R", R["COUNTER"])]
        got = run_app("app_power", steps)
        a = [x for x in answers(got)]
        self.assertTrue(all(x is not None and x.signed and not x.stateless for x in a), a)
        self.assertGreaterEqual(len(a), 15)
        counters = [x.counter for x in a]
        self.assertEqual(counters, sorted(set(counters)))                          # each once, and going up
        for x in a:
            self.check_signature(x, made.seckey, made.pubkey, sent[x.tag], x.counter)
        last = reads(got)[-1][2]
        self.assertGreater(last, counters[-1])
        # Some resets cost a leaf and brought no signature; none brought a counter back.
        self.assertGreater(last, len(a))

    def test_no_counter_no_stateful_signature(self):
        # A key that has signed, then both counter slots damaged: the key is whole and the
        # signer could sign, but there is no counter to be sure of. No stateful signature may
        # come of it, now or after a reset: what comes is stateless, or with that not allowed,
        # nothing. And no key is made over it to start again.
        rng = random.Random(0x4E4F43)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 5, height=SMALL)
        m = [rng.randbytes(32) for _ in range(5)]
        steps = make_key(seed, 5) + [("q", records.request(m[0], 1)), ("l", 1), ("q", records.request(m[1], 2)), ("l", 2)]
        steps += [("i",), ("x", 0x8955), ("x", 0xA9FF)]            # a counter byte in each slot (both were 0)
        steps += [("q", records.request(m[2], 3)), ("l", 3), ("i",), ("R", R["STATE"])] + read_block("PUBKEY")
        steps += [("r", 100), ("R", R["STATE"]), ("q", records.request(m[3], 4)), ("l", 4), ("i",)]
        steps += [("W", R["FALLBACK"], 0), ("q", records.request(m[4], 5)), ("l", 5), ("i",)]
        steps += own_key(5) + [("R", R["STATE"])] + read_block("PUBKEY")
        got = run_app("app_nocounter", steps)
        a, r, w = answers(got), reads(got), writes(got)
        self.check_signature(a[0], made.seckey, made.pubkey, m[0], 0)
        self.check_signature(a[1], made.seckey, made.pubkey, m[1], 1)
        self.check_stateless(a[2], made.seckey, made.pubkey, m[2])
        self.assertEqual((key_state(r[0][2]), as_bytes(r[1:13])), (1, made.pubkey))
        self.assertEqual(key_state(r[13][2]), 1)
        self.check_stateless(a[3], made.seckey, made.pubkey, m[3])
        self.assertEqual((a[4].refused, a[4].causes, a[4].signature), (True, {regmap.NO_LEAF}, b""))
        self.assertEqual(w[-1][2], SLVERR)                         # make-key: a key is there
        self.assertEqual((key_state(r[14][2]), as_bytes(r[15:27])), (1, made.pubkey))

    def test_power_lost_while_a_key_is_made_or_its_tree_prepared(self):
        rng = random.Random(0x4D4B50)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 4, height=SMALL)
        words = [("W", R["SEED_IN"] + 4 * i, int.from_bytes(seed[4 * i:4 * i + 4], "little")) for i in range(12)]
        ask = words + [("W", R["KEY_DEPTH"], 4), ("W", R["MAKE_KEY"], regmap.MAKE_KEY_MAGIC | regmap.MAKE_KEY_EXPORT)]
        look = [("R", R["STATE"]), ("R", R["COUNTER"])] + read_block("PUBKEY") + read_block("SEED")
        wipe = [("W", R["WIPE"], regmap.WIPE_MAGIC), ("i",)]
        steps, kinds = [], []
        # While the seed goes in and the roots are hashed: nothing has been stored.
        for delay in (1, 40, 3000, 200000):
            steps += ask + [("r", delay)] + look + wipe
            kinds.append("hashing")
        # While the key made is being stored (some 800 clocks with this memory), and just after.
        for delay in list(range(0, 1100, 13)) + [1500, 5000]:
            steps += ask + [("P", delay)] + look + wipe
            kinds.append("storing")
        # While its tree is prepared at the next power-up: it is prepared at the one after.
        m = rng.randbytes(32)
        steps += ask + [("i",), ("h", 10), ("w", 60000), ("r", 0)] + look + [("q", records.request(m, 1)), ("l", 1)]
        got = run_app("app_makepower", steps)
        r = reads(got)
        there = 0
        for k, kind in enumerate(kinds + ["preparing"]):
            state, counter = r[26 * k][2], r[26 * k + 1][2]
            pub, shown = as_bytes(r[26 * k + 2:26 * k + 14]), as_bytes(r[26 * k + 14:26 * k + 26])
            self.assertEqual((state & ST_SEED_OPEN, shown), (0, bytes(48)), (k, kind))      # asked for, and lost with the power
            if key_state(state) == 0:                              # no key: and nothing of one to be read
                self.assertNotEqual(kind, "preparing")
                self.assertEqual(pub, bytes(48), (k, kind))
            else:                                                  # or the whole key, unused, its tree prepared
                self.assertNotEqual(kind, "hashing")
                self.assertEqual((key_state(state), state & ST_PREPARED, counter, pub), (3, ST_PREPARED, 0, made.pubkey), (k, kind))
                there += 1
        self.assertTrue(5 < there < len(kinds) - 5, there)         # the stops fell on both sides of the storing
        self.check_signature(answers(got)[0], made.seckey, made.pubkey, m, 0)

    def test_no_test_build_takes_a_seed_or_wipes(self):
        rng = random.Random(0x50524F44)
        m = [rng.randbytes(32) for _ in range(2)]
        steps = [("R", R["STATE"]), ("W", R["SEED_IN"], 1), ("W", R["WIPE"], regmap.WIPE_MAGIC),
                 ("W", R["SOURCE_RUN"], 1), ("q", records.request(m[0], 4)), ("l", 1)]
        # It makes its key from its own seed, and shows the seed if asked when the key is made.
        steps += own_key(5, export=True) + read_block("SEED") + read_block("PUBKEY")
        steps += [("W", R["MAKE_KEY"], regmap.MAKE_KEY_MAGIC), ("R", R["SOURCE_RAW"]),
                  ("q", records.request(m[1], 5)), ("l", 2), ("i",)] + read_block("SEED")
        got = run_app("app_notest", steps, test=0)
        r, w, a = reads(got), writes(got), answers(got)
        self.assertEqual(r[0][2] & ST_TEST, 0)
        self.assertEqual([x[2] for x in w], [SLVERR] * 3 + [OKAY] * 2 + [SLVERR])
        self.assertEqual(a[0].causes, {regmap.NO_KEY})
        seed = as_bytes(r[1:13])
        self.assertEqual(seed, stand_in_seed())
        made = keygen.keygen(seed, 0, 5, height=SMALL)
        self.assertEqual(as_bytes(r[13:25]), made.pubkey)
        self.assertEqual(r[25][2], 0)                              # the source's bit is not shown
        self.check_signature(a[1], made.seckey, made.pubkey, m[1], 0)
        self.assertEqual(as_bytes(r[26:38]), bytes(48))            # and the seed no more

    def test_the_device_s_own_seed(self):
        rng = random.Random(0x4F574E)
        host = rng.randbytes(48)
        wipe = [("W", R["WIPE"], regmap.WIPE_MAGIC), ("i",)]
        # A seed from the host, whole, and then a request: the store reads the memory, and what
        # it reads goes where the seed was. The key made after that is of the device's own seed.
        steps = [("W", R["SEED_IN"] + 4 * i, int.from_bytes(host[4 * i:4 * i + 4], "little")) for i in range(12)]
        steps += [("q", records.request(rng.randbytes(32), 1)), ("l", 1), ("i",)]
        steps += own_key(4, export=True) + read_block("SEED") + read_block("PUBKEY") + [("R", R["STATE"])]
        steps += wipe + own_key(4, export=True) + read_block("SEED") + read_block("PUBKEY")
        steps += wipe + own_key(4) + read_block("SEED") + read_block("PUBKEY")                 # not asked for: not shown
        # The bit the seed is folded from can be looked at in a test build: it moves while it is watched.
        steps += [("R", R["SOURCE_RAW"]), ("w", 100), ("R", R["SOURCE_RAW"]), ("W", R["SOURCE_RUN"], 1), ("w", 100),
                  ("R", R["SOURCE_RAW"]), ("w", 100), ("R", R["SOURCE_RAW"]), ("W", R["SOURCE_RUN"], 0), ("w", 100),
                  ("R", R["SOURCE_RAW"]), ("w", 100), ("R", R["SOURCE_RAW"])]
        got = run_app("app_ownseed", steps)
        r = reads(got)
        first, second = as_bytes(r[0:12]), as_bytes(r[25:37])
        self.assertEqual(first, stand_in_seed())                   # every sample folded in, each once
        self.assertEqual(as_bytes(r[12:24]), keygen.keygen(first, 0, 4, height=SMALL).pubkey)
        self.assertEqual((key_state(r[24][2]), (r[24][2] >> 8) & 3, r[24][2] & ST_SEED_OPEN), (3, 1, ST_SEED_OPEN))
        self.assertEqual(as_bytes(r[37:49]), keygen.keygen(second, 0, 4, height=SMALL).pubkey)
        self.assertNotEqual(first, second)                         # the next key is of the next seed
        self.assertNotIn(host[:16], first + second)
        self.assertEqual(as_bytes(r[49:61]), bytes(48))
        third = as_bytes(r[61:73])
        self.assertTrue(all(third != keygen.keygen(s, 0, 4, height=SMALL).pubkey for s in (first, second, host)))
        raw = [x[2] for x in r[73:79]]
        self.assertEqual(raw[0], raw[1])                           # at rest
        self.assertTrue(raw[1] != raw[2] != raw[3] != raw[4], raw)  # watched
        self.assertEqual(raw[4], raw[5])                           # at rest again

    def test_a_seed_source_that_has_stopped(self):
        rng = random.Random(0x53544F50)
        m = [rng.randbytes(32) for _ in range(2)]
        # The oscillators' bit does not change: no key is made of it, and the page says why.
        steps = [("o", 1)] + own_key(3, export=True) + [("R", R["STATE"])] + read_block("SEED") + read_block("PUBKEY")
        steps += [("q", records.request(m[0], 1)), ("l", 1), ("i",)]
        # Running again, the next try makes a key.
        steps += [("o", 0)] + own_key(3, export=True) + [("R", R["STATE"])] + read_block("SEED") + read_block("PUBKEY")
        steps += [("q", records.request(m[1], 2)), ("l", 2)]
        got = run_app("app_stuck", steps)
        r, a = reads(got), answers(got)
        self.assertEqual((key_state(r[0][2]), (r[0][2] >> 8) & 3, r[0][2] & ST_SEED_OPEN, r[0][2] & ST_BUSY), (0, 3, 0, 0))
        self.assertEqual(as_bytes(r[1:25]), bytes(96))
        self.assertEqual(a[0].causes, {regmap.NO_KEY})
        self.assertEqual((key_state(r[25][2]), (r[25][2] >> 8) & 3), (3, 1))
        seed = as_bytes(r[26:38])
        made = keygen.keygen(seed, 0, 3, height=SMALL)
        self.assertEqual(as_bytes(r[38:50]), made.pubkey)
        self.assertTrue(len(set(seed)) > 16, seed.hex())
        self.check_signature(a[1], made.seckey, made.pubkey, m[1], 0)

    def test_four_cores(self):
        rng = random.Random(0x4C34)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 5, height=SMALL)
        m = [rng.randbytes(32) for _ in range(3)]
        steps = make_key(seed, 5) + read_block("PUBKEY")
        steps += [("q", records.request(m[0], 1)), ("q", records.request(m[1], 2)),
                  ("q", records.request(m[2], 3, stateless=True)), ("l", 3)]
        got = run_app("app_cores4", steps, cores=4)
        a = answers(got)
        self.assertEqual(as_bytes(reads(got)[0:12]), made.pubkey)
        self.check_signature(a[0], made.seckey, made.pubkey, m[0], 0)
        self.check_signature(a[1], made.seckey, made.pubkey, m[1], 1)
        self.check_stateless(a[2], made.seckey, made.pubkey, m[2])


if __name__ == "__main__":
    unittest.main()

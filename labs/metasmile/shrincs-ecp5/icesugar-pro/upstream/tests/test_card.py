"""
The signer as a card's image (`rtl/signer_card.v`): the register bridge
behind a UART, the card's common page, the signer's page and the record
window. The simulation is driven through its UART pins by the host
libraries that drive a board (`host/regio.py`, `host/signer.py`); what
`tests/test_app.py` holds the application to is not repeated here.

Every signature is compared with the reference signer's bytes for the
counter its response names. The stateless path's trees have height 3.
"""
import os
import random
import select
import subprocess
import unittest

from host import records, regio, regmap, signer
from model import keygen, sl_sign
from tests import sim
from tests import test_model as tm
from tests import test_sl_model as tsl

ref = tm.ref
RTL_DIR = os.environ.get("SIGNER_RTL_DIR")
FILES = sim.rtl("signer_card.v", "card_page.v", "rec_window.v", "signer_app.v", "rec_codec.v", "signer_ctl.v", "key_maker.v", "signer_page.v", "seed_source.v", "store.v",
                "signer.v", "key_mem.v", "control.v", "key_port.v", "msg_hash.v", "sf_words.v", "chains.v", "tree.v", "spine.v", "signature.v", "hash_engine.v", "msg_former.v", "req_sender.v", "words_out.v", "sha_pool.v", "sha_core.v", "axi/axis_cyclic_demux.v", "axi/axis_cyclic_mux.v", "axi/axis_frame_mux.v", "axi/axis_skid.v", "byte_ram.v",
                "node_ram.v", "nv_ram.v", "axi/axil_decoder.v", "regio/regio_bridge.v", "regio/regio_protocol.v",
                "regio/regio_rtu_rx.v", "regio/regio_rtu_tx.v", "regio/regio_uart_rx.v", "regio/regio_uart_tx.v",
                "regio/regio_crc16.v", rtl_dir=RTL_DIR)
WAIVERS = sim.rtl("regio/lint.vlt", rtl_dir=RTL_DIR)       # the bridge came with its widths as they are
TAG = os.environ.get("SIGNER_SIM_TAG", "")
SMALL = 3
SIZES = sl_sign.Sizes(fors_height=SMALL, xmss_height=SMALL)
QUEUE = 12                                                  # requests the window's queue holds
_built = {}


def executable(test=1, cores=1, store=11, xmss_height=SMALL, fors_height=SMALL):
    """The simulation, built once for each kind of build. The stateless path's trees are
    small unless their heights are given (the draft's are 9 and 13)."""
    kind = (test, cores, store, xmss_height, fors_height)
    if kind not in _built:
        sized = "" if (xmss_height, fors_height) == (SMALL, SMALL) else f"_x{xmss_height}_f{fors_height}"
        sim.lint("signer_card", WAIVERS + [f for f in FILES if not f.endswith("nv_ram.v")],
                 params=[f"TEST={test}", f"RSP_AW={store}"])
        _built[kind] = sim.build(f"card_t{test}_l{cores}_s{store}{sized}{TAG}", "tb_card.sv", FILES,
                                 params=[f"XMSS_HEIGHT={xmss_height}", f"FORS_HEIGHT={fors_height}", f"CORES={cores}",
                                         f"TEST={test}", f"RSP_AW={store}"])[0]
    return _built[kind]


class CardSim(regio.Memory):
    """The simulated card: a register plane for the host libraries, and the
    things only a simulation can do to it."""

    def __init__(self, test=1, cores=1, store=11, xmss_height=SMALL, fors_height=SMALL):
        self.clocks = 0                                     # of simulated time, roughly: what waits are measured in
        self.proc = subprocess.Popen([executable(test, cores, store, xmss_height, fors_height)],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)

    def step(self, text):
        self.proc.stdin.write(text + "\n")
        self.proc.stdin.flush()
        while True:
            if not select.select([self.proc.stdout], [], [], 300)[0]:
                raise AssertionError(f"the simulation did not answer '{text[:40]}'")
            line = self.proc.stdout.readline()
            if not line:
                raise AssertionError(f"the simulation ended at '{text[:40]}'")
            if line.startswith(("R", ".", "#reset")):
                return line.split()
            # anything else is the simulator's own talk

    def now(self):
        """Seconds of the device's time (its clock is 100 MHz), for a host that waits."""
        return self.clocks / 1e8

    def transact(self, request, most):
        self.clocks += 10 * 8 * (len(request) + most) + 500
        got = self.step("T " + request.hex())
        if len(got) < 2:
            raise TimeoutError("no answer from the device")
        return bytes.fromhex(got[1])

    def raw(self, data):
        """Bytes on the line as they are; what came back."""
        got = self.step("T " + bytes(data).hex())
        return bytes.fromhex(got[1]) if len(got) > 1 else b""

    def raw_write(self, address, words):
        """A write in one frame, however long."""
        regio.write_response(self.raw(regio.write_request(address, words)), address, len(words))

    def wait(self, clocks):
        self.clocks += clocks
        self.step(f"w {clocks}")

    def reset(self):
        self.step("r")

    def damage(self, address, value):
        self.step(f"x {(address << 8) | value:x}")

    def fail_next(self):
        self.step("f")

    def stuck(self, yes):
        """The oscillators the seed is made from stop, or run."""
        self.step(f"o {int(yes)}")

    def close(self):
        try:
            self.proc.stdin.write("q\n")
            self.proc.stdin.flush()
        except (BrokenPipeError, ValueError):
            pass
        self.proc.stdin.close()
        self.proc.stdout.close()
        self.proc.wait(timeout=60)


class Card(unittest.TestCase):
    def card(self, test=1, cores=1, store=11):
        mem = CardSim(test, cores, store)
        self.addCleanup(mem.close)
        # It waits in the device's time, not this machine's: a busy machine does not make a test fail.
        dev = signer.Signer(mem, sleep=lambda seconds: mem.wait(2000), patience=0.1, clock=mem.now)
        dev.idle()                                          # it reads its memory first
        return mem, dev

    def response_there(self, mem, dev):
        """Wait until a response can be read, but not for ever; the bytes of it."""
        end = mem.now() + 0.1
        while mem.now() < end:
            left = dev.waiting()[1]
            if left:
                return left
            mem.wait(2000)
        self.fail("no response came")

    def check_signature(self, answer, made, message, counter):
        self.assertTrue(answer is not None and answer.signed and not answer.stateless, answer)
        self.assertEqual(answer.counter, counter)
        self.assertEqual(answer.signature, ref.shrincs_sign(message, b"", made.seckey, counter, None))
        self.assertTrue(ref.shrincs_verify(message, answer.signature, b"", made.pubkey))

    def check_stateless(self, answer, made, message):
        self.assertTrue(answer is not None and answer.signed and answer.stateless, answer)
        self.assertEqual(answer.signature, tsl.reference_signature(made.seckey, message, SIZES))
        self.assertTrue(tsl.reference_accepts(made.pubkey, message, answer.signature, SIZES))

    def test_a_key_s_life_over_the_line(self):
        rng = random.Random(0x43415244)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 3, height=SMALL)
        mem, dev = self.card()
        ident = dev.identity()
        self.assertEqual((ident.build_hash, ident.substrate, ident.abi, ident.product, ident.hardware),
                         ("0123456789abcdef", 2, 0x53, 1, 0))
        self.assertEqual((ident.healthy, ident.dirty, ident.fram_fault, ident.fram_bytes, ident.queue),
                         (True, False, False, 8192, QUEUE))
        self.assertEqual((ident.application, ident.version), (regmap.APP_ID, regmap.APP_VER))
        self.assertEqual(mem.read(signer.W_NAME), [signer.WINDOW_NAME])
        state = dev.state()
        self.assertEqual((state.key, state.test, state.busy), (signer.NO_KEY, True, False))
        self.assertIsNone(dev.public_key())
        with self.assertRaises(signer.Refused) as no:
            dev.sign(rng.randbytes(32))
        self.assertEqual(no.exception.response.causes, {regmap.NO_KEY})

        self.assertIsNone(dev.make_key(depth=3, seed=seed))
        state = dev.state()
        self.assertEqual((state.key, state.prepared, state.seed_open, state.last_make), (signer.READY, True, False, 1))
        self.assertEqual(dev.public_key(), made.pubkey)
        self.assertEqual((dev.tree(), dev.counter()), ((0, 3), 0))
        with self.assertRaises(regio.RegioError) as again:                         # a key is there: none is made
            dev.make_key(depth=3)
        self.assertEqual(again.exception.code, regio.DEVICE_FAIL)

        out = b""
        for counter in range(4):                                                   # the four one-time leaves
            message = rng.randbytes(32)
            answer = dev.sign(message)
            self.check_signature(answer, made, message, counter)
            self.assertEqual(dev.counter(), counter + 1)
            out += answer.signature
        clocks = dev.clocks()
        self.assertTrue(530 * 66 < clocks[2] < clocks[3] < 100000, clocks)
        self.assertEqual(clocks[4], 100000000)
        message = rng.randbytes(32)
        self.check_stateless(dev.sign(message), made, message)                     # none left: stateless by itself
        message = rng.randbytes(32)
        self.check_stateless(dev.sign(message, stateless=True), made, message)     # and when asked
        self.assertEqual((dev.state().key, dev.counter()), (signer.USED_UP, 4))
        mem.write(dev.reg("FALLBACK"), [0])
        with self.assertRaises(signer.Refused) as none:
            dev.sign(rng.randbytes(32))
        self.assertEqual(none.exception.response.causes, {regmap.NO_LEAF})
        for secret in (seed[0:16], seed[16:32]):
            self.assertNotIn(secret, out)

    def test_a_full_queue_refuses_the_write(self):
        rng = random.Random(0x51554555)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 20, height=SMALL)
        mem, dev = self.card()
        dev.make_key(depth=20, seed=seed)
        sent = []

        def send():
            message = rng.randbytes(32)
            sent.append((dev.send(message), message))

        # Nobody reads responses. The first is made and waits in the window; the second is
        # made and waits behind it; then the queue fills.
        send()
        self.response_there(mem, dev)
        send()
        mem.wait(200000)
        self.assertEqual((dev.counter(), dev.state().busy), (2, True))
        for _ in range(QUEUE):
            self.assertTrue(dev.waiting()[0])
            send()
        self.assertEqual(dev.waiting()[0::2], (False, QUEUE))
        for _ in range(3):                                  # no room: the write fails, and the host is told
            with self.assertRaises(regio.RegioError) as full:
                dev.send(rng.randbytes(32), tag=0x7777)
            self.assertEqual(full.exception.code, regio.DEVICE_FAIL)
        mem.wait(200000)
        self.assertEqual(dev.counter(), 2)                  # nothing more was signed meanwhile
        # Every request that was taken is answered, in order, each with its own leaf.
        for counter, (tag, message) in enumerate(sent):
            answer = dev.collect()
            self.assertEqual(answer.tag, tag)
            self.check_signature(answer, made, message, counter)
        dev.idle()
        self.assertEqual((dev.counter(), dev.waiting()), (2 + QUEUE, (True, 0, 0)))
        # And the refused ones were never seen: the next request gets the next leaf.
        message = rng.randbytes(32)
        self.check_signature(dev.sign(message), made, message, 2 + QUEUE)

    def test_a_request_is_all_of_its_words_in_order(self):
        rng = random.Random(0x574F5244)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 6, height=SMALL)
        mem, dev = self.card()
        dev.make_key(depth=6, seed=seed)
        good = records.request(rng.randbytes(32), 9)
        words = [int.from_bytes(good[i:i + 4], "little") for i in range(0, 40, 4)]
        at = signer.W_REQUEST

        def refused(address, values):
            with self.assertRaises(regio.RegioError) as err:
                mem.write(address, values)
            self.assertEqual(err.exception.code, regio.DEVICE_FAIL)

        mem.write(at, words[:9])                            # all but the last word: no request
        mem.wait(100000)
        self.assertEqual((dev.waiting(), dev.counter()), ((True, 0, 0), 0))
        refused(at + 4 * 5, words[5:6])                     # a word out of its turn
        refused(at + 4 * 9, words[9:10])                    # and after that, not even the one that was next
        refused(at + 4, words[1:])                          # a request without its first word
        refused(at + 4 * 10, [0])                           # past a request's end
        refused(signer.W_NAME, [0])                         # not something to write
        mem.write(at, words[:4])                            # begun, left,
        mem.write(at, [w ^ 0xFFFFFFFF for w in words[:3]])  # begun again with other words, left,
        mem.write(at, words)                                # and written whole: this one is the request
        answer = dev.collect()
        self.assertEqual(answer.tag, 9)
        self.check_signature(answer, made, good[:32], 0)
        mem.wait(100000)
        self.assertEqual((dev.waiting(), dev.counter()), ((True, 0, 0), 1))        # one request came of all that
        # Written a word at a time, each in its own frame, it is the same request.
        for i, word in enumerate(words):
            mem.write(at + 4 * i, [word])
        self.check_signature(dev.collect(), made, good[:32], 1)
        # A request whose bytes are not a record's (its CRC is wrong) is taken by the window
        # and dropped by the signer: no response, no leaf.
        mem.write(at, words[:9] + [words[9] ^ 0x01000000])
        mem.wait(100000)
        self.assertEqual((dev.waiting(), dev.counter(), dev.state().busy), ((True, 0, 0), 2, False))

    def test_a_response_is_read_once_and_in_pieces(self):
        rng = random.Random(0x52535020)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 6, height=SMALL)
        mem, dev = self.card()
        with self.assertRaises(regio.RegioError) as none:   # no response: nothing to read
            mem.read(signer.W_RESPONSE)
        self.assertEqual(none.exception.code, regio.DEVICE_FAIL)
        dev.make_key(depth=6, seed=seed)
        m = [rng.randbytes(32) for _ in range(4)]
        tags = [dev.send(x) for x in m[:3]]
        # The first, a word at a time and from different addresses of the page: the same bytes.
        length = self.response_there(mem, dev)
        data = b""
        for i in range((length + 3) // 4):
            self.assertEqual(dev.waiting()[1], length - 4 * i)
            data += mem.read(signer.W_RESPONSE + 4 * ((i * 37) % 512))[0].to_bytes(4, "little")
        answer = records.response(data[:length])
        self.assertEqual(answer.tag, tags[0])
        self.check_signature(answer, made, m[0], 0)
        # The second: a host that lost its place after two words reads the rest away. That
        # response is lost; the third is whole.
        self.response_there(mem, dev)
        mem.read(signer.W_RESPONSE, 2)
        self.assertTrue(dev.discard())
        answer = dev.collect()
        self.assertEqual(answer.tag, tags[2])
        self.check_signature(answer, made, m[2], 2)
        self.assertFalse(dev.discard())
        # Reading more words than a response has: the bridge stops at the first that is not there.
        dev.send(m[3], stateless=True)
        length = self.response_there(mem, dev)
        words = (length + 3) // 4
        self.assertGreater(words, 512)                      # longer than the page: read from its start each time
        dev.take(words - 3)
        with self.assertRaises(regio.RegioError):
            mem.read(signer.W_RESPONSE, 4)
        self.assertEqual(dev.waiting(), (True, 0, 0))
        dev.settle()
        self.assertEqual(dev.counter(), 3)

    def test_a_response_longer_than_the_store(self):
        # Cannot happen in a real build (the store is twice the longest signature), so the
        # store is made small here: 256 words. What comes of a response that does not fit is
        # a store's worth of it, which is not a record; and the device goes on.
        rng = random.Random(0x4C4F4E47)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 6, height=SMALL)
        mem, dev = self.card(store=8)
        dev.make_key(depth=6, seed=seed)
        message = rng.randbytes(32)
        self.check_signature(dev.sign(message), made, message, 0)      # one that fits
        tag = dev.send(rng.randbytes(32), stateless=True)
        message = rng.randbytes(32)
        after = dev.send(message)
        self.response_there(mem, dev)
        self.assertEqual(dev.waiting()[1], 1024)
        words = dev.take(256)
        self.assertEqual(int.from_bytes(words[0].to_bytes(4, "little")[:2], "little"), tag)    # it began as that response
        self.assertIsNone(records.response(b"".join(w.to_bytes(4, "little") for w in words)))
        answer = dev.collect()
        self.assertEqual(answer.tag, after)
        self.check_signature(answer, made, message, 1)
        self.assertEqual(dev.waiting(), (True, 0, 0))

    def test_the_plane(self):
        mem, dev = self.card()
        # The scratch words: a write arrives, and where it was sent.
        mem.write(0x78, [0xCAFE0001, 0xCAFE0002])
        self.assertEqual(mem.read(0x78, 2), [0xCAFE0001, 0xCAFE0002])
        mem.write(0x7C, [0x12345678])
        self.assertEqual(mem.read(0x78, 2), [0xCAFE0001, 0x12345678])
        # One block read across two pages: every word from its own page.
        got = mem.read(0x00F8, 4)
        self.assertEqual(got, [0, 0, regmap.APP_ID, regmap.APP_VER])
        # Rows of the common page this image has nothing for read 0.
        self.assertEqual(mem.read(0x10, 4), [0, 0, 0, 0])

        def fails(code, action, *args):
            with self.assertRaises(regio.RegioError) as err:
                action(*args)
            self.assertEqual(err.exception.code, code)

        for address in (0x0200, 0x0FFC, 0x2000, 0xFFFC, 0x10000, 0x10100, 0xFFFF0078):     # nothing is there
            fails(regio.DEVICE_FAIL, mem.read, address)
            fails(regio.DEVICE_FAIL, mem.write, address, [1])
        fails(regio.DEVICE_FAIL, mem.write, 0x00, [1])      # the common page's rows are not written
        fails(regio.DEVICE_FAIL, mem.write, 0x20, [0])
        fails(regio.DEVICE_FAIL, mem.read, 0x00F8, 300)     # runs off the signer's page into nothing
        # What the bridge itself refuses.
        self.assertEqual(mem.raw(regio.framed(bytes([0x43, 0, 0, 0, 0, 0, 1])))[:2], bytes([0xC3, regio.ILLEGAL_FUNCTION]))
        self.assertEqual(mem.raw(regio.framed(bytes([0x41, 0, 0, 0, 0, 0, 0])))[:2], bytes([0xC1, regio.BAD_COUNT]))
        self.assertEqual(mem.raw(regio.framed(bytes([0x41, 0, 0, 0, 0, 0, 129])))[:2], bytes([0xC1, regio.BAD_COUNT]))
        self.assertEqual(mem.raw(regio.framed(bytes([0x41, 0, 0, 0, 2, 0, 1])))[:2], bytes([0xC1, regio.BAD_ADDRESS]))
        # A frame that is not as long as its count says: refused whole, nothing read or written.
        whole = regio.write_request(0x78, [0xDEAD0003, 0xDEAD0004])[:-2]
        for payload in (whole[:11], whole[:14], whole + b"\x00", whole + bytes(4), whole[:7],
                        regio.read_request(0x78, 2)[:-2] + b"\x00", regio.read_request(0x78, 2)[:-3], whole[:3]):
            self.assertEqual(mem.raw(regio.framed(payload))[:2], bytes([payload[0] | 0x80, regio.BAD_COUNT]))
        self.assertEqual(mem.read(0x78, 2), [0xCAFE0001, 0x12345678])
        # A frame damaged on the line is not answered, and nothing is written.
        frame = bytearray(regio.write_request(0x78, [0xDEAD0001]))
        frame[8] ^= 0x04
        self.assertEqual(mem.raw(frame), b"")
        frame = regio.write_request(0x78, [0xDEAD0002])
        self.assertEqual(mem.raw(frame[:-1]), b"")
        self.assertEqual(mem.read(0x78), [0xCAFE0001])
        # The longest block the bridge takes, read and written.
        block = regio.read_response(mem.raw(regio.read_request(signer.WINDOW, 128)), 128)
        self.assertEqual(block, [signer.WINDOW_NAME, 1] + [0] * 126)
        mem.write(0x78, [0xCAFE0003] + [0xCAFE0004] * 1)
        with self.assertRaises(regio.RegioError):           # 128 words written: the first two land, the third is refused
            mem.raw_write(0x78, [5] * 128)
        self.assertEqual(mem.read(0x78, 2), [5, 5])
        self.assertEqual(mem.raw(regio.framed(bytes([0x41, 0, 0, 0, 0, 0, 129])))[:2], bytes([0xC1, regio.BAD_COUNT]))

    def test_power_lost_to_the_logic_with_requests_waiting(self):
        rng = random.Random(0x52535421)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 20, height=SMALL)
        mem, dev = self.card()
        dev.make_key(depth=20, seed=seed)
        spent = 0
        for clocks in (10, 3000, 30000, 60000, 150000):
            for _ in range(4):
                dev.send(rng.randbytes(32))
            mem.wait(clocks)
            mem.reset()
            state = dev.idle()
            # The queue and any response were in the logic and are gone; the counter is not.
            self.assertEqual((dev.waiting(), state.key), ((True, 0, 0), signer.READY))
            now = dev.counter()
            self.assertGreaterEqual(now, spent)
            message = rng.randbytes(32)
            self.check_signature(dev.sign(message), made, message, now)
            spent = now + 1
        self.assertGreater(spent, 5 + 2)                    # some of the lost ones had cost a leaf

    def test_a_memory_that_fails_shows_on_the_card_s_page(self):
        rng = random.Random(0x4652414D)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 6, height=SMALL)
        mem, dev = self.card()
        dev.make_key(depth=6, seed=seed)
        message = rng.randbytes(32)
        self.check_signature(dev.sign(message), made, message, 0)
        mem.fail_next()
        with self.assertRaises(signer.Refused) as bad:
            dev.sign(rng.randbytes(32))
        self.assertEqual(bad.exception.response.causes, {regmap.MEMORY})
        ident = dev.identity()
        self.assertEqual((ident.healthy, ident.fram_fault, dev.state().memory_bad), (False, True, True))
        message = rng.randbytes(32)
        self.check_signature(dev.sign(message), made, message, 1)
        ident = dev.identity()
        self.assertEqual((ident.healthy, ident.fram_fault), (True, False))

    def test_the_seed_is_shown_once(self):
        rng = random.Random(0x53484F57)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 4, height=SMALL)
        mem, dev = self.card()
        self.assertEqual(dev.make_key(depth=4, export=True, seed=seed), seed)
        self.assertFalse(dev.state().seed_open)
        self.assertEqual(mem.read(dev.reg("SEED"), 12), [0] * 12)
        self.assertEqual(dev.public_key(), made.pubkey)

    def test_a_build_that_is_not_a_test_build(self):
        rng = random.Random(0x52454C)
        mem, dev = self.card(test=0)
        self.assertFalse(dev.state().test)
        for action in (lambda: dev.make_key(depth=3, seed=rng.randbytes(48)), dev.wipe, lambda: dev.samples(1)):
            with self.assertRaises(regio.RegioError) as err:
                action()
            self.assertEqual(err.exception.code, regio.DEVICE_FAIL)
        with self.assertRaises(signer.Refused):
            dev.sign(rng.randbytes(32))
        # It makes its key itself, once, and shows the seed if asked then.
        seed = dev.make_key(depth=5, export=True)
        made = keygen.keygen(seed, 0, 5, height=SMALL)
        self.assertEqual(dev.public_key(), made.pubkey)
        self.assertEqual((mem.read(dev.reg("SEED"), 12), mem.read(dev.reg("SOURCE_RAW"))), ([0] * 12, [0]))
        message = rng.randbytes(32)
        self.check_signature(dev.sign(message), made, message, 0)
        with self.assertRaises(regio.RegioError):           # a key is there: no other is made
            dev.make_key(depth=5)
        self.assertEqual((dev.public_key(), dev.counter()), (made.pubkey, 1))

    def test_the_device_s_own_seed_and_a_source_that_has_stopped(self):
        rng = random.Random(0x4F534343)
        mem, dev = self.card()
        mem.stuck(True)
        with self.assertRaises(RuntimeError) as stopped:
            dev.make_key(depth=4, export=True)
        self.assertIn("seed source", str(stopped.exception))
        state = dev.state()
        self.assertEqual((state.key, state.last_make, state.seed_open), (signer.NO_KEY, 3, False))
        mem.stuck(False)
        seed = dev.make_key(depth=4, export=True)
        made = keygen.keygen(seed, 0, 4, height=SMALL)
        self.assertEqual(dev.public_key(), made.pubkey)
        message = rng.randbytes(32)
        self.check_signature(dev.sign(message), made, message, 0)
        raw = dev.samples(6)
        self.assertGreater(len(set(raw)), 4, raw)           # the bit can be watched in a test build
        self.assertEqual(len(set(mem.read(dev.reg("SOURCE_RAW")) * 1 + mem.read(dev.reg("SOURCE_RAW")))), 1)   # and rests after

    def test_two_cores(self):
        rng = random.Random(0x4C32)
        seed = rng.randbytes(48)
        made = keygen.keygen(seed, 0, 5, height=SMALL)
        mem, dev = self.card(cores=2)
        dev.make_key(depth=5, seed=seed)
        self.assertEqual(dev.public_key(), made.pubkey)
        for counter in range(2):
            message = rng.randbytes(32)
            self.check_signature(dev.sign(message), made, message, counter)
        message = rng.randbytes(32)
        self.check_stateless(dev.sign(message, stateless=True), made, message)


if __name__ == "__main__":
    unittest.main()

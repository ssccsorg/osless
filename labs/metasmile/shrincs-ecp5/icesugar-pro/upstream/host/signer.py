"""
The signer through its register plane: what a host does with it.

    signer = Signer(memory)             # memory: host/regio.py's Memory
    signer.state()                      # what it holds
    signer.public_key()
    signer.make_key(depth=255, export=True)     # once in a device's life
    signer.sign(message)                # -> Response (host/records.py)

Where things are on the plane: the card's common page at 0, the
signer's page at 0x100 (docs/regmap.md), the record window at 0x1000
(rtl/rec_window.v).
"""
import time
from collections import namedtuple

from host import records, regio, regmap

CARD, PAGE, WINDOW = 0x0000, 0x0100, 0x1000
W_NAME, W_STATUS, W_REQUEST, W_RESPONSE = WINDOW + 0x000, WINDOW + 0x004, WINDOW + 0x100, WINDOW + 0x800
WINDOW_NAME = 0x72656331            # "rec1"

State = namedtuple("State", "busy key prepared memory_bad seed_open test last_make")
Identity = namedtuple("Identity", "build_hash hardware product abi substrate healthy dirty fram_fault "
                                  "fram_bytes queue application version")
NO_KEY, NO_COUNTER, USED_UP, READY = 0, 1, 2, 3
KEY = {NO_KEY: "no key", NO_COUNTER: "a key but no readable counter", USED_UP: "no one-time leaf left", READY: "ready"}


class Refused(Exception):
    """The device answered a request to sign with a refusal."""

    def __init__(self, response):
        self.response = response
        super().__init__("; ".join(records.CAUSES[c] for c in sorted(response.causes)) or "refused")


class Signer:
    def __init__(self, memory, poll=0.001, sleep=time.sleep, patience=30.0, clock=time.monotonic):
        """`patience`: seconds to wait for the device before giving up (a
        stateless signature with one core on a slow clock takes about one).
        `sleep` and `clock` are the world's; a simulated device brings its own."""
        self.mem, self.poll, self.sleep, self.patience, self.clock = memory, poll, sleep, patience, clock
        self.tag = 0

    def reg(self, name, word=0):
        return PAGE + regmap.REG[name] + 4 * word

    # ---- what it is and what it holds -------------------------------------------------
    def identity(self):
        w = self.mem.read(CARD, 16)
        app = self.mem.read(self.reg("APP_ID"), 2)
        ident, status = w[2], w[8]
        return Identity(build_hash=f"{w[1]:08x}{w[0]:08x}", hardware=ident & 0xFF, product=(ident >> 8) & 0xFF,
                        abi=(ident >> 16) & 0xFF, substrate=ident >> 24, healthy=status == 1,
                        dirty=bool(status & 2), fram_fault=bool(status & 0x40), fram_bytes=w[14], queue=w[15],
                        application=app[0], version=app[1])

    def state(self):
        w = self.mem.read(self.reg("STATE"))[0]
        return State(busy=bool(w & 1), key=(w >> 1) & 3, prepared=bool(w & 8), memory_bad=bool(w & 16),
                     seed_open=bool(w & 32), test=bool(w & 64), last_make=(w >> 8) & 3)

    def counter(self):
        return self.mem.read(self.reg("COUNTER"))[0]

    def clocks(self):
        """Clocks the last key, the last tree, the last signature's hashing and the last
        request as a whole took, and the clock in Hz."""
        return tuple(self.mem.read(self.reg("CLOCKS_KEY"), 4)) + (self.mem.read(self.reg("CLOCK_HZ"))[0],)

    def idle(self, seconds=None):
        """Wait until the device is doing nothing; its state then."""
        end = self.clock() + (seconds or self.patience)
        while True:
            s = self.state()
            if not s.busy:
                return s
            if self.clock() > end:
                raise TimeoutError("the device is still busy")
            self.sleep(self.poll)

    def words(self, name, count):
        """Words read from the signer's key memory, which answers only while the device is idle."""
        end = self.clock() + self.patience
        while True:
            try:
                return self.mem.read(self.reg(name), count)
            except regio.RegioError as err:
                if err.code != regio.DEVICE_FAIL or self.clock() > end:
                    raise
                self.sleep(self.poll)

    def public_key(self):
        """The 48 bytes, or None if there is no key."""
        data = b"".join(w.to_bytes(4, "little") for w in self.words("PUBKEY", 12))
        return data if self.state().key != NO_KEY else None

    def tree(self):
        """(shape, depth) of the key's stateful tree."""
        w = self.words("TREE", 1)[0]
        return w & 0xFF, (w >> 8) & 0xFF

    # ---- making a key --------------------------------------------------------------------
    def make_key(self, depth=255, export=False, seed=None):
        """Have the device make its key, from a seed it makes itself. Returns
        the seed if `export` (and closes the seed window), else None.
        `seed` gives it one to use instead, which only a test build takes.
        Raises RegioError if it refuses (there is a key), RuntimeError if
        the key was not made."""
        if seed is not None:
            assert len(seed) == 48
            self.mem.write(self.reg("SEED_IN"), [int.from_bytes(seed[i:i + 4], "little") for i in range(0, 48, 4)])
        self.mem.write(self.reg("KEY_DEPTH"), [depth])
        self.mem.write(self.reg("MAKE_KEY"), [regmap.MAKE_KEY_MAGIC | (regmap.MAKE_KEY_EXPORT if export else 0)])
        state = self.idle()
        if state.last_make != 1:
            raise RuntimeError("the key was not made" + (": the seed source did not pass its check" if state.last_make == 3
                                                         else ": the memory failed" if state.memory_bad else ""))
        if not export:
            return None
        shown = b"".join(w.to_bytes(4, "little") for w in self.words("SEED", 12))
        self.mem.write(self.reg("SEED_TAKEN"), [1])
        return shown

    def samples(self, count):
        """`count` words of the seed source's bit, 32 samples each, the newest lowest: a
        test build only. The words are not one run of samples: time passes between them."""
        self.mem.write(self.reg("SOURCE_RUN"), [1])
        try:
            return [self.mem.read(self.reg("SOURCE_RAW"))[0] for _ in range(count)]
        finally:
            self.mem.write(self.reg("SOURCE_RUN"), [0])

    def wipe(self):
        """Destroy the key and its counter: a test build only."""
        self.mem.write(self.reg("WIPE"), [regmap.WIPE_MAGIC])
        return self.idle()

    # ---- signing ---------------------------------------------------------------------------
    def send(self, message, stateless=False, key=0, tag=None):
        """Hand a request to the device: one write. Returns its tag. Raises
        RegioError (DEVICE_FAIL) if the device's queue is full."""
        if tag is None:
            self.tag = tag = (self.tag + 1) & 0xFFFF
        data = records.request(message, tag, stateless, key)
        self.mem.write(W_REQUEST, [int.from_bytes(data[i:i + 4], "little") for i in range(0, len(data), 4)])
        return tag

    def waiting(self):
        """(a request can be taken, bytes of a response waiting to be read or 0, requests waiting)."""
        w = self.mem.read(W_STATUS)[0]
        return bool(w & 1), (w >> 16) if w & 2 else 0, (w >> 8) & 0xFF

    def take(self, count):
        """The next `count` words of the response. Every word of the window's
        response page is "the next four bytes", so each frame reads from the
        page's start: a response can be longer than the page."""
        words = []
        while count:
            n = min(count, regio.MAX_WORDS)
            words += self.mem.read(W_RESPONSE, n)
            count -= n
        return words

    def discard(self):
        """Read away what is left of the response in the window, if any. True if there was one."""
        left = self.waiting()[1]
        if left:
            self.take((left + 3) // 4)
        return bool(left)

    def settle(self, seconds=None):
        """Wait until the device has nothing of an earlier host's in hand: no
        request waiting, nothing being made, no response to read. Responses
        found are read away. For a host that starts and does not know what
        was going on before it."""
        end = self.clock() + (seconds or self.patience)
        while True:
            if not self.discard() and not self.waiting()[2] and not self.state().busy and not self.waiting()[1]:
                return
            if self.clock() > end:
                raise TimeoutError("the device does not come to rest")
            self.sleep(self.poll)

    def collect(self, seconds=None):
        """The next response, waited for. None if what came is not a response.
        If the bus fails while it is read, what is left of it is read away
        (the device keeps no copy: that response is lost) and the failure
        raised."""
        end = self.clock() + (seconds or self.patience)
        while True:
            length = self.waiting()[1]
            if length:
                break
            if self.clock() > end:
                raise TimeoutError("no response")
            self.sleep(self.poll)
        try:
            words = self.take((length + 3) // 4)
        except (regio.RegioError, TimeoutError):
            try:
                self.discard()
            except (regio.RegioError, TimeoutError):
                pass
            raise
        return records.response(b"".join(w.to_bytes(4, "little") for w in words)[:length])

    def sign(self, message, stateless=False, seconds=None):
        """A signature of `message` (32 bytes): the Response. Raises Refused."""
        tag = self.send(message, stateless)
        response = self.collect(seconds)
        if response is None or response.tag != tag:
            raise RuntimeError("what came back is not the response to this request")
        if response.refused:
            raise Refused(response)
        return response

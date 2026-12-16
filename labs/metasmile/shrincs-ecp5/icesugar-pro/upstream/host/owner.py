"""
The signing device, for a program an owner uses: what it holds, its key
made, 32 bytes signed. It sits on the register plane's library
(`host/signer.py`) and adds what an owner's tool wants of it.

    from host import owner

    with owner.Device.open() as device:     # or open(port, baud)
        info = device.info()                # what the device holds
        if info.public_key is None:
            info, seed = device.make_key(export=True)   # once in the device's life
        made = device.sign(digest)          # a small, stateful signature
        big = device.sign_stateless(digest) # 5,777 bytes, spends nothing
    assert owner.verify(info.public_key, digest, made.signature)

What the device does, it does itself: it makes its key from its own
seed, keeps it, and counts its one-time signatures in its own memory.
Nothing here holds a counter and nothing here can set one.

- A stateful signature uses up one of the key's one-time leaves, for
  good. If no answer comes back (`NoAnswer`) the leaf may be used up all
  the same; nothing here asks again by itself.
- `sign` asks for a stateful signature only, and refuses when the
  device has none to give; the stateless path is asked for by name. If
  the device answers `sign` with a stateless signature all the same (it
  does when its counter turns out to be spent or unreadable), that
  signature is returned, marked `stateless`.
- Every signature is checked with the draft's reference verifier against
  the device's public key before it is returned (`BadSignature`).
- A device makes its key once. Only a test image can destroy it, or take
  a seed from outside.
"""
import glob
import os
import termios
import time
from collections import namedtuple

import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

from host import regio, regmap, signer                   # noqa: E402

UNBALANCED = 0
MESSAGE_SIZE = 32
SEED_SIZE = 48
STATELESS_MARK = 0xFF           # the first byte of a stateless signature


class SignerError(Exception):
    """The device could not be used as asked."""


class NoAnswer(SignerError):
    """Nothing, or nothing readable, came back."""


class Refused(SignerError):
    """The device answered, and the answer was no."""


class BadSignature(SignerError):
    """The device sent a signature that the reference verifier does not accept."""


def reference():
    """The draft's reference implementation, vendored in this repository."""
    path = os.path.join(ROOT, "ref", "shrincs-bip")
    if path not in sys.path:
        sys.path.insert(0, path)
    from impl import shrincs
    return shrincs


def verify(public_key, digest, signature):
    """Whether the draft's reference verifier accepts `signature` on the 32 bytes `digest`. Needs no device."""
    if len(public_key) != 48 or len(digest) != MESSAGE_SIZE:
        return False
    return reference().shrincs_verify(digest, bytes(signature), b"", bytes(public_key)) is True


KNOWN_PORTS = ("/dev/serial/by-id/usb-Efinix_Titanium_Ti375N1156_Dev_Board-if02-port0",)
PORT_VARIABLE = "SHRINCS_SIGNER_PORT"
BAUD = 2000000                  # the card image's line

# state: "no key", "a key but no readable counter", "no one-time leaf left" or "ready".
# public_key: 48 bytes, or None. signatures: one-time signatures the key has in all.
# used: how many are spent (None if the counter cannot be read). left: how many can still be made.
# test: a test image, which can destroy its key and take a seed. seed_open: the key's seed can still be read.
# key_clocks, tree_clocks: clocks of the device the last key and the last tree took; clock_hz: its clock.
Info = namedtuple("Info", "state public_key signatures used left prepared memory_bad test seed_open "
                          "key_clocks tree_clocks clock_hz")

# stateless: made on the stateless path, which uses up nothing. For a stateful signature, number: which of
# the key's one-time signatures this is, from 0; leaf_depth: how deep its leaf lies. sign_clocks: clocks
# of the device spent hashing; total_clocks: the whole request, with the counter advanced in memory first.
Signature = namedtuple("Signature", "signature stateless number leaf_depth sign_clocks total_clocks")


def find_port():
    """The device's serial port: the one named in SHRINCS_SIGNER_PORT, else a port only a signer board has."""
    named = os.environ.get(PORT_VARIABLE)
    if named:
        return named
    found = [p for pattern in KNOWN_PORTS for p in glob.glob(pattern)]
    if len(found) == 1:
        return found[0]
    raise SignerError("the device's serial port was not found: name it with --port or " + PORT_VARIABLE
                      if not found else "more than one signer board is connected: name one with --port")


class Device:
    """The device behind a register plane (`memory`: host/regio.py's Memory). `sleep` and `clock`
    are the world's; a simulated device brings its own."""

    def __init__(self, memory, sleep=time.sleep, clock=time.monotonic, poll=0.001, patience=30.0):
        self.mem, self.clock = memory, clock
        self.dev = signer.Signer(memory, poll=poll, sleep=sleep, patience=patience, clock=clock)
        self.waited = None              # seconds the last signing took, as the host saw it
        self.key_waited = None          # and the making of the last key
        self.begin()

    @classmethod
    def open(cls, port=None, baud=BAUD):
        if not hasattr(termios, f"B{baud}"):
            raise SignerError(f"{baud} baud is not a rate this system's serial ports can be set to")
        port = port or find_port()
        try:
            memory = regio.SerialMemory(port, baud)
        except OSError as e:
            raise SignerError(f"cannot open {port}: {e.strerror}") from None
        except termios.error:
            raise SignerError(f"{port} is not a serial port") from None
        return cls(memory)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def close(self):
        if hasattr(self.mem, "close"):
            self.mem.close()
        elif getattr(self.mem, "fd", None) is not None:
            os.close(self.mem.fd)
            self.mem.fd = None

    def begin(self):
        """Find the device to be a signer, and at rest."""
        ident = None
        # Asked twice if need be: the first byte sent after the device has
        # been loaded can be lost on the way, and asking again does no harm.
        for _ in range(2):
            try:
                ident = self.dev.identity()
                break
            except (TimeoutError, regio.RegioError):
                pass
        if ident is None:
            raise NoAnswer("no answer from the device: is the signer loaded, and is this its port and its rate?")
        if ident.application != regmap.APP_ID:
            raise SignerError("the image on the device is not the signer")
        if ident.version != regmap.APP_VER:
            raise SignerError(f"the signer's registers are version {ident.version}; this tool knows {regmap.APP_VER}")
        try:
            self.dev.settle()
        except (TimeoutError, regio.RegioError):
            raise NoAnswer("the device does not come to rest") from None

    def info(self):
        """What the device holds."""
        try:
            state, clocks = self.dev.idle(), self.dev.clocks()
            if state.key == signer.NO_KEY:
                return Info(signer.KEY[state.key], None, None, None, 0, False, state.memory_bad, state.test,
                            state.seed_open, clocks[0], clocks[1], clocks[4])
            public_key, (shape, depth), counter = self.dev.public_key(), self.dev.tree(), self.dev.counter()
        except (TimeoutError, regio.RegioError) as e:
            raise NoAnswer(f"the device stopped answering ({e})") from None
        # The unbalanced tree: a leaf at every depth, and two at the last.
        signatures = depth + 1 if (shape == UNBALANCED and depth) else 0
        used = counter if state.key in (signer.READY, signer.USED_UP) else None
        left = signatures - used if (state.key == signer.READY and state.prepared) else 0
        return Info(signer.KEY[state.key], public_key, signatures, used, left, state.prepared, state.memory_bad,
                    state.test, state.seed_open, clocks[0], clocks[1], clocks[4])

    def public_key(self):
        info = self.info()
        if info.public_key is None:
            raise Refused("the device holds no key")
        return info.public_key

    def remaining(self):
        """How many stateful signatures the device can still make."""
        return self.info().left

    def make_key(self, signatures=256, export=False, seed=None):
        """Have the device make its key, with that many one-time signatures (2 to 256), from a seed
        it makes itself. With `export` the seed is handed over, this once. Returns (info, seed or None).

        A device does this once. `seed`, 48 bytes, is taken only by a test image."""
        if not 2 <= signatures <= 256:
            raise ValueError("a key has 2 to 256 one-time signatures")
        if seed is not None and len(seed) != SEED_SIZE:
            raise ValueError("a seed is 48 bytes")
        before = self.info()
        if before.public_key is not None or before.state != signer.KEY[signer.NO_KEY]:
            raise Refused("the device holds a key, and makes one only once"
                          + (" (a test image: destroy that one first)" if before.test else ""))
        if seed is not None and not before.test:
            raise Refused("this image takes no seed from outside: it is not a test image")
        started = self.clock()
        try:
            shown = self.dev.make_key(signatures - 1, export=export, seed=seed)
        except regio.RegioError:
            raise Refused("the device refused to make a key") from None
        except TimeoutError:
            raise NoAnswer("no answer to the command to make a key") from None
        except RuntimeError as e:
            raise SignerError(str(e)) from None
        self.key_waited = self.clock() - started
        info = self.info()
        if (info.public_key is None or info.state != signer.KEY[signer.READY] or info.used != 0
                or info.signatures != signatures or not info.prepared):
            raise SignerError("the device does not report the key it was asked to make, ready and unused")
        return info, shown

    def _sign(self, digest, stateless, public_key):
        started = self.clock()
        try:
            answer = self.dev.sign(digest, stateless)
            clocks = self.dev.clocks()
        except signer.Refused as no:
            raise Refused(f"no signature: {no}") from None
        except TimeoutError:
            raise NoAnswer("no answer to the request to sign"
                           + ("; it uses up nothing, so ask again" if stateless
                              else "; one of the key's signatures may be used up")) from None
        except (regio.RegioError, RuntimeError) as e:
            raise NoAnswer(f"the answer to the request to sign could not be read ({e})"
                           + ("" if stateless else "; one of the key's signatures may be used up")) from None
        self.waited = self.clock() - started
        if not verify(public_key, digest, answer.signature):
            raise BadSignature("the device's signature is not accepted by the reference verifier")
        if answer.stateless:
            return Signature(answer.signature, True, None, None, clocks[2], clocks[3])
        return Signature(answer.signature, False, answer.counter, STATELESS_MARK - answer.signature[0],
                         clocks[2], clocks[3])

    def sign(self, digest):
        """A stateful signature on 32 bytes. Uses up one of the key's one-time signatures.

        Refused if the device has none to give. If the device answers with a stateless signature
        all the same, that is what is returned: look at `stateless`."""
        if len(digest) != MESSAGE_SIZE:
            raise ValueError("the device signs 32 bytes: hash the message first")
        info = self.info()
        if info.public_key is None:
            raise Refused("no signature: the device holds no key")
        if info.left == 0:
            why = ("its memory did not answer or did not read back" if info.memory_bad
                   else "every one-time signature of the key is used" if info.state == signer.KEY[signer.USED_UP]
                   else "the key's counter cannot be read" if info.state == signer.KEY[signer.NO_COUNTER]
                   else "the key's tree could not be prepared")
            raise Refused(f"no stateful signature: {why}; it can make a stateless one")
        return self._sign(digest, False, info.public_key)

    def sign_stateless(self, digest):
        """A stateless signature on 32 bytes: large, and it uses up nothing."""
        if len(digest) != MESSAGE_SIZE:
            raise ValueError("the device signs 32 bytes: hash the message first")
        info = self.info()
        if info.public_key is None:
            raise Refused("no signature: the device holds no key")
        made = self._sign(digest, True, info.public_key)
        if not made.stateless:
            raise SignerError("the device answered with a stateful signature where a stateless one was asked for")
        return made

    def wipe(self):
        """Destroy the key and its counter: a test image only. There is no way back."""
        if not self.info().test:
            raise Refused("this device keeps its key for good: only a test image can destroy one")
        try:
            self.dev.wipe()
        except (TimeoutError, regio.RegioError) as e:
            raise NoAnswer(f"no answer to the command to destroy the key ({e})") from None
        if self.info().public_key is not None:
            raise SignerError("the device did not destroy its key")

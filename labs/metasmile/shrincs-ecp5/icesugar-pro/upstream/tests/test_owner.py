"""
Checks the owner's programs for the card image: the module
`host/owner.py` and the command line `host/cli.py`.

They are run against the device's own logic: the card image in
simulation (`tests/test_card.py`'s CardSim), driven through its UART
pins by the same host libraries that drive a board. Nothing stands in
for the device.

The stateless path's trees have height 3 here, and the draft's reference
code is turned down to that size for as long as a test runs, so that it
can make the same keys and check the same signatures.
"""
import contextlib
import hashlib
import io
import os
import tempfile
import unittest
from unittest import mock

from host import cli, owner, recover, regio
from tests import test_card
from tests import test_sl_model as tsl

SIZES = test_card.SIZES


def simulated(case, test=0):
    """A device in simulation: a release image unless `test`."""
    mem = test_card.CardSim(test)
    case.addCleanup(mem.close)
    # It waits in the device's time, not this machine's.
    return owner.Device(mem, sleep=lambda seconds: mem.wait(2000), clock=mem.now, patience=1.0)


def run(argv, device, typed=None, secret=""):
    """One command line; returns (exit code, what it printed, what it complained of).
    `typed` answers its questions; `secret` is what is typed where nothing is shown."""
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stderr(err), mock.patch("builtins.input", side_effect=typed or EOFError), \
            mock.patch.object(cli, "read_secret", return_value=secret):
        code = cli.main(argv, device=device, out=out)
    return code, out.getvalue(), err.getvalue()


class Owner(unittest.TestCase):
    def setUp(self):
        sized = tsl.reference_sized(SIZES)
        sized.__enter__()
        self.addCleanup(sized.__exit__, None, None, None)
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.file = os.path.join(self.dir.name, "payment.txt")
        with open(self.file, "wb") as fh:
            fh.write(b"pay the bearer\n")
        self.digest = hashlib.sha256(b"pay the bearer\n").digest()

    def path(self, name):
        return os.path.join(self.dir.name, name)

    def ok(self, *argv, typed=None, secret=""):
        code, out, err = run(list(argv), self.device, typed, secret)
        self.assertEqual((code, err), (0, ""), out)
        return out

    def fails(self, *argv, typed=None, secret=""):
        code, out, err = run(list(argv), self.device, typed, secret)
        self.assertEqual(code, 1, out)
        return err

    def test_a_key_s_life_on_a_device_that_is_not_a_test_image(self):
        self.device = simulated(self)
        self.assertIn("device: no key", self.ok("info"))
        self.assertIn("holds no key", self.fails("pubkey"))
        for argv in (["sign", self.file], ["sign", "--stateless", self.file]):
            self.assertIn("holds no key", self.fails(*argv))
            self.assertFalse(os.path.exists(self.file + ".sig"))          # nothing is left behind

        # The key, made once, from the device's own seed; the seed shown once.
        made = self.ok("init", "--signatures", "4", "--export").splitlines()
        self.assertIn("one-time signatures: 4, 0 used, 4 left", made)
        self.assertIn("it is the key the draft's reference code makes from the same seed", made)
        backup = made[[n for n, line in enumerate(made) if line.startswith("BACKUP")][0] + 1]
        pubkey = self.ok("pubkey").strip()
        self.assertIn(f"public key: {pubkey}", made)
        seed, shape, depth = recover.parse_backup(backup)
        self.assertEqual((shape, depth, recover.recover_key(seed, shape, depth)[1].hex()), (0, 3, pubkey))
        info = self.ok("info")
        self.assertNotIn("test image", info)
        self.assertNotIn("SEED CAN STILL BE READ", info)                   # the window is closed once it is read
        self.assertNotIn(backup.replace(" ", "")[:32], info)
        self.assertIn("makes one only once", self.fails("init"))
        self.assertIn("keeps its key for good", self.fails("wipe", "--yes"))
        self.assertEqual(self.ok("pubkey").strip(), pubkey)

        # A small signature, to a file, verified with and without the device.
        signed = self.ok("sign", self.file)
        self.assertIn("signature 1 of the key: 548 bytes", signed)
        self.assertIn("the reference verifier accepts it", signed)
        self.assertIn("3 one-time signatures left", signed)
        with open(self.file + ".sig", "rb") as fh:
            signature = fh.read()
        self.assertTrue(owner.verify(bytes.fromhex(pubkey), self.digest, signature))
        self.assertIn("ACCEPTED", self.ok("verify", self.file, self.file + ".sig"))
        code, out, err = run(["verify", self.file, self.file + ".sig", "--pubkey", pubkey], device=None)
        self.assertEqual((code, err), (0, ""), out)
        changed = self.path("changed.txt")
        with open(changed, "wb") as fh:
            fh.write(b"pay the bearer twice\n")
        code, out, _ = run(["verify", changed, self.file + ".sig", "--pubkey", pubkey], device=None)
        self.assertEqual((code, "REFUSED" in out), (1, True))

        # A signature is not made if it has nowhere to go: no leaf is spent on it.
        self.assertIn("exists", self.fails("sign", self.file))
        self.assertIn("cannot write", self.fails("sign", self.file, "-o", self.path("no/x")))
        self.assertIn("cannot read", self.fails("sign", self.file + ".absent"))
        self.assertIn("-o goes with a file", self.fails("sign", "--digest", self.digest.hex(), "-o", "x"))
        self.assertIn("4, 1 used, 3 left", self.ok("info"))

        # A stateless one spends nothing, and a key recovered from the backup makes the very same.
        said = self.ok("sign", "--stateless", self.file, "-o", self.path("big.sig"))
        self.assertIn(f"stateless signature: {SIZES.signature_bytes} bytes", said)
        self.assertIn("3 one-time signatures left", said)
        code, out, err = run(["recover", self.file, "-o", self.path("recovered.sig"), "--pubkey", pubkey],
                             device=None, secret=backup)
        self.assertEqual((code, err), (0, ""), out)
        with open(self.path("big.sig"), "rb") as a, open(self.path("recovered.sig"), "rb") as b:
            self.assertEqual(a.read(), b.read())
        self.assertIn("ACCEPTED", self.ok("verify", self.file, self.path("big.sig")))

        # Used up: no small signature, and the tool says how to get a large one.
        self.ok("sign", self.file, "-o", self.path("second.sig"))
        with open(self.path("second.sig"), "rb") as fh:
            self.assertNotEqual(fh.read(), signature)                      # the next leaf, not the same one again
        printed = self.ok("sign", "--digest", self.digest.hex()).splitlines()
        self.assertTrue(owner.verify(bytes.fromhex(pubkey), self.digest, bytes.fromhex(printed[2])))
        self.ok("sign", "--digest", "11" * 32)
        self.assertIn("4, 4 used, 0 left", self.ok("info"))
        self.assertIn("every one-time signature of the key is used; it can make a stateless one: sign --stateless",
                      self.fails("sign", self.file, "-o", self.path("last.sig")))
        self.assertFalse(os.path.exists(self.path("last.sig")))
        self.assertIn("stateless signature", self.ok("sign", "--stateless", "--digest", "22" * 32))

        # What the device does by itself when asked for a small signature it cannot make: a large one, named.
        made = self.device._sign(self.digest, False, bytes.fromhex(pubkey))
        self.assertEqual((made.stateless, made.number, len(made.signature)), (True, None, SIZES.signature_bytes))

    def test_a_key_without_a_backup(self):
        self.device = simulated(self)
        made = self.ok("init", "--signatures", "2")
        self.assertIn("There is no backup of this key", made)
        self.assertNotIn("BACKUP", made)
        self.assertNotIn("SEED CAN STILL BE READ", self.ok("info"))
        self.assertIn("signature 1 of the key", self.ok("sign", self.file))

    def test_a_test_image_can_destroy_its_key(self):
        self.device = simulated(self, test=1)
        self.assertIn("(a test image)", self.ok("init", "--signatures", "2"))
        first = self.ok("pubkey").strip()
        self.assertIn("nothing was destroyed", self.fails("wipe"))                     # nobody at the keyboard
        self.assertIn("nothing was destroyed", self.fails("wipe", typed=["yes"]))
        self.assertEqual(self.ok("pubkey").strip(), first)
        self.assertIn("destroyed", self.ok("wipe", typed=["destroy"]))
        self.assertIn("device: no key", self.ok("info"))
        self.assertIn("holds no key", self.ok("wipe", "--yes"))
        self.ok("init", "--signatures", "2")
        self.assertNotEqual(self.ok("pubkey").strip(), first)                          # its own seed, another key

    def test_what_is_refused_before_the_device_is_asked(self):
        device = simulated(self)
        for bad in (lambda: device.sign(bytes(31)), lambda: device.sign_stateless(bytes(33)),
                    lambda: device.make_key(1), lambda: device.make_key(257), lambda: device.make_key(4, seed=bytes(47))):
            with self.assertRaises(ValueError):
                bad()
        with self.assertRaisesRegex(owner.Refused, "takes no seed from outside"):
            device.make_key(4, seed=bytes(48))
        self.assertIsNone(device.info().public_key)

    def test_a_signature_that_does_not_verify_is_not_returned(self):
        device = simulated(self)
        device.make_key(4)
        with mock.patch.object(owner, "verify", return_value=False):
            for sign in (device.sign, device.sign_stateless):
                with self.assertRaises(owner.BadSignature):
                    sign(self.digest)
        self.assertEqual(device.sign(self.digest).number, 1)                # the first leaf went on the one refused

    def test_no_device(self):
        class Silent(regio.Memory):
            def transact(self, request, most):
                raise TimeoutError("nothing")

        with self.assertRaisesRegex(owner.NoAnswer, "is the signer loaded"):
            owner.Device(Silent())
        with mock.patch.object(owner.Device, "open", side_effect=owner.NoAnswer("no answer from the device")):
            for argv in (["info"], ["init"], ["pubkey"], ["sign", self.file], ["wipe", "--yes"],
                         ["verify", self.file, self.file]):
                code, out, err = run(argv, device=None)
                self.assertEqual(code, 1)
                self.assertIn("no answer from the device", err)
        self.assertFalse(os.path.exists(self.file + ".sig"))
        code, _, err = run(["--baud", "123", "--port", os.devnull, "info"], device=None)
        self.assertEqual(code, 1)
        self.assertIn("123 baud is not a rate", err)


class Simulated(unittest.TestCase):
    """`sim`: the session a reader with no board can run. Nothing here turns the reference's
    heights down: with --quick the command must do that itself, and put them back."""

    def test_the_quick_session(self):
        before = (owner.reference().SHRINCS_SL_SIGNATURE_SIZE, os.getcwd())
        code, out, err = run(["sim", "--quick", "--cores", "1"], device=None)
        self.assertEqual((code, err), (0, ""), out)
        self.assertEqual((owner.reference().SHRINCS_SL_SIGNATURE_SIZE, os.getcwd()), before)
        self.assertIn("TREES ARE SMALL", out)
        key = [line for line in out.splitlines() if line.startswith("public key: ")][0].split()[-1]
        # Both signatures were checked, each as its own command, and the stateless one is the small trees' size.
        self.assertIn(f"ACCEPTED: a signature of 548 bytes by {key}", out)
        self.assertIn(f"ACCEPTED: a signature of {SIZES.signature_bytes} bytes by {key}", out)
        # What the key's state is at the end: one of its one-time signatures used, by the last `info`.
        last = out[out.rindex("$ ./shrincs-wallet info"):].splitlines()
        self.assertEqual(last[1:4], ["device: ready", f"public key: {key}", "one-time signatures: 256, 1 used, 255 left"])
        self.assertIn("its memory is lost", out)


if __name__ == "__main__":
    unittest.main()


class NoDevice(unittest.TestCase):
    """What is wrong with a command's arguments is said before any port is opened: a port that
    cannot be opened is named here, and must not be what the command complains of."""

    def said(self, argv):
        err = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            rc = cli.main(["--port", "/nonexistent/port"] + argv)
        return rc, err.getvalue()

    def test_arguments_are_checked_before_the_port(self):
        for argv, want in ((["sign"], "give a file"), (["sign", "--digest", "12"], "64 hexadecimal digits"),
                           (["sign", "/nonexistent/file"], "cannot read /nonexistent/file"),
                           (["verify", "/nonexistent/file", "/nonexistent/sig"], "cannot read /nonexistent/file")):
            rc, err = self.said(argv)
            self.assertEqual(rc, 1, argv)
            self.assertIn(want, err, argv)
            self.assertNotIn("cannot open", err, argv)

    def test_a_good_command_still_goes_to_the_port(self):
        rc, err = self.said(["info"])
        self.assertEqual(rc, 1)
        self.assertIn("cannot open /nonexistent/port", err)

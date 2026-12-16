"""
shrincs-wallet: the signing device from a command line.

    shrincs-wallet info                     what the device holds, and how many signatures are left
    shrincs-wallet init [--signatures N]    the device makes its key, which it does once
    shrincs-wallet init --export            the same, and the key's backup is shown, this once
    shrincs-wallet pubkey                   the public key, 96 hexadecimal digits
    shrincs-wallet sign FILE [-o OUT]       sign the file's SHA-256; the signature goes to FILE.sig
    shrincs-wallet sign --digest HEX        sign 32 bytes as given; the signature is printed
    shrincs-wallet sign --stateless ...     a stateless signature: 5,777 bytes, and it uses up nothing
    shrincs-wallet verify FILE SIG          check a signature; --pubkey HEX checks without a device
    shrincs-wallet verify --digest HEX SIG
    shrincs-wallet recover FILE [-o OUT]    without the device: a stateless signature from a key's backup
    shrincs-wallet recover --digest HEX
    shrincs-wallet wipe                     destroy the key and its counter: a test image only
    shrincs-wallet sim [--quick]            no board: a session of the commands above on the simulated card

--port names the device's serial port (or SHRINCS_SIGNER_PORT does);
--baud the line's rate, if the image was built for one other than
2,000,000 (or SHRINCS_SIGNER_BAUD). Times are the device's own count of
its clocks, at the clock it reports, and beside them what this computer
waited.

What is signed is 32 bytes: a file's SHA-256, or the digest given, with
an empty context. `sign` makes the draft's stateful signature, small,
which uses up one of the key's one-time signatures; when they are used
up, or with --stateless, the signature is the stateless one.

The device makes its key from a seed of its own and takes none from
outside. That seed can be had once, when the key is made (`--export`),
and whoever has it has the key: it is the backup. `recover` asks for it
at a prompt and signs with the draft's reference code, on the stateless
path only: a copy of a key outside the device does not know the
device's counter. The device takes no key back in, and keeps the one it
has for good.

`sim` needs no board: it builds the card's image as a simulation (which
needs Verilator 5) and runs one session on it, a key and a signature of
each kind. The simulated device's memory is lost when the command ends,
so the session is one command and not several.
"""
import argparse
import contextlib
import getpass
import hashlib
import os
import shutil
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

from host import recover                                 # noqa: E402
from host import owner as dev                            # noqa: E402

CLOCK_VARIABLE = "SHRINCS_SIGNER_MHZ"
BAUD_VARIABLE = "SHRINCS_SIGNER_BAUD"


class Failed(Exception):
    """A command that cannot be carried out; its text is for the user."""


def took(clocks, args, info):
    """A count of the device's clocks as a time, if its clock is known."""
    mhz = args.clk_mhz or (info.clock_hz or 0) / 1e6
    if not mhz or not clocks:
        return ""
    ms = clocks / (mhz * 1000.0)
    return f"{ms:.2f} ms" if ms < 10 else f"{ms:.0f} ms"


def digest_of(args):
    if (args.file is None) == (args.digest is None):
        raise Failed("give a file, or --digest with 64 hexadecimal digits")
    if args.digest is not None:
        try:
            digest = bytes.fromhex(args.digest)
        except ValueError:
            digest = b""
        if len(digest) != dev.MESSAGE_SIZE:
            raise Failed("a digest is 64 hexadecimal digits")
        return digest
    try:
        with open(args.file, "rb") as fh:
            return hashlib.file_digest(fh, "sha256").digest()
    except OSError as e:
        raise Failed(f"cannot read {args.file}: {e.strerror}") from None


def show_info(info, args, out):
    print(f"device: {info.state}" + (" (a test image)" if info.test else ""), file=out)
    if info.memory_bad:
        print("ITS MEMORY DID NOT ANSWER OR DID NOT READ BACK", file=out)
    if info.public_key is None:
        return
    print(f"public key: {info.public_key.hex()}", file=out)
    if info.used is None:
        print(f"one-time signatures: {info.signatures}; how many are used cannot be read, so none will be made",
              file=out)
    else:
        print(f"one-time signatures: {info.signatures}, {info.used} used, {info.left} left", file=out)
    if info.state == "ready" and not info.prepared:
        print("THE KEY'S TREE COULD NOT BE PREPARED (its root is not the key's): no stateful signature "
              "will be made", file=out)
    elif info.prepared and took(info.tree_clocks, args, info):
        print(f"the key's tree was prepared in {took(info.tree_clocks, args, info)}", file=out)
    if info.seed_open:
        print("THE KEY'S SEED CAN STILL BE READ from the device, until it signs or loses power", file=out)
    print(f"stateless signatures ({dev.reference().SHRINCS_SL_SIGNATURE_SIZE} bytes each): "
          "can be made, and use up nothing", file=out)


def cmd_info(args, signer, out):
    show_info(signer.info(), args, out)
    return 0


def cmd_init(args, signer, out):
    # The seed is the device's own. With --export the device hands it over, this once.
    info, seed = signer.make_key(args.signatures, export=args.export)
    made_in = took(info.key_clocks, args, info)
    print("the device made a key" + (f" in {made_in}" if made_in else ""), file=out)
    print(f"{signer.key_waited * 1000:.0f} ms from the command to the answer, as this computer saw it", file=out)
    show_info(info, args, out)
    if not args.export:
        print("There is no backup of this key: it exists only in this device, which keeps it for good.", file=out)
        return 0
    # With the seed, the reference says what the key must be: the device's public key is checked.
    _, pubkey = recover.recover_key(seed, dev.UNBALANCED, args.signatures - 1)
    if pubkey != info.public_key:
        raise Failed("THE DEVICE'S PUBLIC KEY IS NOT THE REFERENCE'S FOR THE SEED IT SHOWED: do not use this key")
    print("it is the key the draft's reference code makes from the same seed", file=out)
    print("", file=out)
    print("BACKUP, shown this once. Whoever has it has the key. Write it down; it is not saved anywhere.", file=out)
    print(recover.backup_string(seed, dev.UNBALANCED, args.signatures - 1), file=out)
    print("With it, `shrincs-wallet recover` signs without the device, stateless signatures only.", file=out)
    return 0


def cmd_pubkey(args, signer, out):
    print(signer.public_key().hex(), file=out)
    return 0


def read_secret(prompt):
    """A line typed at the keyboard without being shown; or read from standard input if that is not a keyboard."""
    try:
        return getpass.getpass(prompt) if sys.stdin.isatty() else input(prompt)
    except EOFError:
        return ""


def open_target(args):
    """The file a signature will go to, created now; None if it is to be printed."""
    if args.file is None and args.output:
        raise Failed("-o goes with a file; with --digest the signature is printed")
    if args.file is None:
        return None
    path = args.output or args.file + ".sig"
    try:
        return open(path, "xb")
    except FileExistsError:
        raise Failed(f"{path} exists; move it, or name another with -o") from None
    except OSError as e:
        raise Failed(f"cannot write {path}: {e.strerror}") from None


def discard(target):
    if target is not None:
        target.close()
        os.unlink(target.name)


def deliver(signature, target, out):
    if target is not None:
        with target:
            target.write(signature)
        print(f"written to {target.name}", file=out)
    else:
        print(signature.hex(), file=out)


def cmd_sign(args, signer, out):
    digest = digest_of(args)
    # The file for the signature is made before the device is asked: a
    # signature that cannot be saved would be a one-time signature lost.
    target = open_target(args)
    try:
        made = signer.sign_stateless(digest) if args.stateless else signer.sign(digest)
        waited = signer.waited
    except Exception as e:
        discard(target)
        if isinstance(e, dev.Refused) and "it can make a stateless one" in str(e):
            raise Failed(f"{e}: sign --stateless") from None
        raise
    info = signer.info()
    made_in = took(made.sign_clocks, args, info)
    if made.stateless:
        if not args.stateless:
            print("The device had no one-time signature it could use, and made a stateless signature instead.",
                  file=out)
        print(f"stateless signature: {len(made.signature)} bytes" + (f", made in {made_in}" if made_in else "")
              + "; it used up none of the key's one-time signatures", file=out)
    else:
        total = took(made.total_clocks, args, info)
        print(f"signature {made.number + 1} of the key: {len(made.signature)} bytes"
              + (f", made in {made_in} ({total} with the counter advanced in memory first)" if made_in else ""), file=out)
    print("the reference verifier accepts it", file=out)
    deliver(made.signature, target, out)
    print(f"{info.left} one-time signatures left", file=out)
    print(f"{waited * 1000:.1f} ms from the command to the signature in hand, as this computer saw it "
          "(the serial line included)", file=out)
    return 0


def cmd_recover(args, signer, out):
    digest = digest_of(args)
    target = open_target(args)
    try:
        text = read_secret("The key's backup (108 hexadecimal digits; spaces do not matter): ")
        try:
            seed, shape, depth = recover.parse_backup(text)
            seckey, pubkey = recover.recover_key(seed, shape, depth)
        except recover.BadBackup as e:
            raise Failed(str(e)) from None
        print(f"public key: {pubkey.hex()}", file=out)
        if args.pubkey is not None and args.pubkey.lower() != pubkey.hex():
            raise Failed("that is not the public key given with --pubkey: this is another key's backup")
        started = time.monotonic()
        signature = recover.sign_stateless(seckey, digest)
        if not dev.verify(pubkey, digest, signature):
            raise Failed("the signature made is not accepted by the reference verifier")
    except Exception:
        discard(target)
        raise
    print(f"stateless signature: {len(signature)} bytes, made in software from the backup "
          f"in {time.monotonic() - started:.1f} s", file=out)
    print("the reference verifier accepts it", file=out)
    deliver(signature, target, out)
    return 0


def cmd_verify(args, signer, out):
    digest = digest_of(args)
    try:
        with open(args.signature, "rb") as fh:
            signature = fh.read()
    except OSError as e:
        raise Failed(f"cannot read {args.signature}: {e.strerror}") from None
    if args.pubkey is not None:
        try:
            public_key = bytes.fromhex(args.pubkey)
        except ValueError:
            public_key = b""
        if len(public_key) != 48:
            raise Failed("a public key is 96 hexadecimal digits")
    else:
        public_key = signer.public_key()
    if dev.verify(public_key, digest, signature):
        print(f"ACCEPTED: a signature of {len(signature)} bytes by {public_key.hex()}", file=out)
        return 0
    print("REFUSED: this is not a signature on that by that key", file=out)
    return 1


def cmd_wipe(args, signer, out):
    info = signer.info()
    if not info.test:
        raise Failed("this device keeps its key for good: only a test image can destroy one")
    if info.public_key is None:
        print("the device holds no key", file=out)
        return 0
    if not args.yes:
        show_info(info, args, out)
        print("This destroys the key. Nothing can be signed with it again, and there is no backup.",
              file=out)
        try:
            answer = input('Type "destroy" to go on: ')
        except EOFError:
            answer = ""
        if answer.strip() != "destroy":
            raise Failed("nothing was destroyed")
    signer.wipe()
    print("the key and its counter are destroyed", file=out)
    return 0


SIM_HELP = """\
A session on the card's image in simulation: no board is needed, only
Verilator 5 (VERILATOR names the binary). The image is the release
image, rtl/signer_card.v, driven through its serial pins by the
libraries that drive a board. The session is info, init, info, a
signature of each kind on a small file, both verified, and info again.

The simulated device's memory is lost when the command ends, key and
counter with it. That is why this is one session in one command, and
not commands given one at a time.

The stateless path's trees are the draft's real sizes unless --quick
makes them small. Times shown are the simulated device's own: what the
circuit takes at its clock. The simulation itself takes minutes."""

SIM_FILE, SIM_LINE = "payment.txt", "pay the bearer"
SIM_SESSION = (["info"], ["init"], ["info"], ["sign", SIM_FILE],
               ["sign", "--stateless", SIM_FILE, "-o", "payment.big.sig"],
               ["verify", SIM_FILE, SIM_FILE + ".sig"], ["verify", SIM_FILE, "payment.big.sig"], ["info"])


def cmd_sim(args, signer, out):
    # The tests' own means, brought in only here: no other command needs them.
    from model import sl_sign
    from tests import sim, test_card, test_sl_model

    def say(*lines):
        for line in lines:
            print(line, file=out)
        out.flush()

    if shutil.which(sim.VERILATOR) is None:
        raise Failed(f"the simulation needs Verilator 5, and `{sim.VERILATOR}` was not found: "
                     "install it, or name the binary with VERILATOR")
    say(f"The card's release image (rtl/signer_card.v, {args.cores} SHA-256 core{'s' if args.cores > 1 else ''}) "
        "in simulation, and this tool driving it", "through its serial pins. No board is used.")
    if args.quick:
        sizes = test_card.SIZES
        say("--quick: THE STATELESS PATH'S TREES ARE SMALL HERE, height 3 for both where the draft has 9 and 13.",
            "Its signatures are therefore not the draft's size; they are checked by the reference with its",
            "heights turned down the same way. Without --quick the trees are the draft's.")
    else:
        sizes = sl_sign.Sizes()
        say("The stateless path's trees are the draft's sizes, and the reference that checks its signatures",
            "is unmodified. (--quick makes the trees small, and the session short.)")
    say("The simulated device's seed comes from a stand-in for the ring oscillators, a shift register:",
        "its key is the same every time, and is nobody's key.",
        "Its memory is a block RAM where a card has FRAM: advancing the counter takes almost no time here.",
        "Building the simulation with Verilator...")
    started, here = time.monotonic(), os.getcwd()
    with contextlib.ExitStack() as stack:
        try:
            card = test_card.CardSim(0, args.cores, xmss_height=sizes.xmss_height, fors_height=sizes.fors_height)
        except AssertionError as e:
            raise Failed(f"the simulation could not be built: {str(e).strip().splitlines()[-1]}") from None
        stack.callback(card.close)
        built = time.monotonic() - started
        if args.quick:
            stack.enter_context(test_sl_model.reference_sized(sizes))
        # The file and the signatures go to a directory of their own, which is removed afterwards.
        kept = stack.enter_context(tempfile.TemporaryDirectory())
        stack.callback(os.chdir, here)
        os.chdir(kept)
        with open(SIM_FILE, "w") as fh:
            fh.write(SIM_LINE + "\n")
        try:
            # The device's time is the clock: the session waits for the circuit, not for this computer.
            device = dev.Device(card, sleep=lambda seconds: card.wait(2000), clock=card.now,
                                patience=1.0 if args.quick else 10.0)
            mhz = device.info().clock_hz / 1e6
            say("Every time shown below is the simulated device's own: what the circuit takes at its clock, "
                f"{mhz:g} MHz.",
                "(\"As this computer saw it\" is simulated time as well, counted roughly by the simulation's driver.)",
                "What this computer took to simulate it is said at the end.", "",
                f"{SIM_FILE} is one line of text, \"{SIM_LINE}\", in a temporary directory.")
            for argv in SIM_SESSION:
                say("", "$ ./shrincs-wallet " + " ".join(argv))
                if main(argv, device=device, out=out) != 0:
                    raise Failed("the simulated session stopped at `" + " ".join(argv) + "`")
        except AssertionError as e:
            raise Failed(f"the simulation failed: {e}") from None
        ran = time.monotonic() - started - built
    say("", "That was one session on a simulated device. The simulation ends here and its memory is lost,",
        "key and counter with it: the next `sim` begins with a device that holds no key.",
        f"The times above are the simulated device's own, at {mhz:g} MHz. This computer took {built:.0f} s to build",
        f"the simulation and {ran:.0f} s to run the session: {built + ran:.0f} s in all.")
    return 0


def parser():
    ap = argparse.ArgumentParser(prog="shrincs-wallet", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter,
                                 epilog="A proof of concept: read the README before trusting it with anything.")
    ap.add_argument("--port", help="the device's serial port")
    ap.add_argument("--baud", type=int, default=int(os.environ.get(BAUD_VARIABLE, dev.BAUD)),
                    help="the serial line's rate, if not 2000000")
    ap.add_argument("--clk-mhz", type=float, default=float(os.environ.get(CLOCK_VARIABLE, 0)) or None,
                    help="the device's clock, if not the one it reports")
    sub = ap.add_subparsers(dest="command", required=True)
    sub.add_parser("info").set_defaults(run=cmd_info, device=True)
    p = sub.add_parser("init")
    p.add_argument("--signatures", type=int, default=256, help="one-time signatures the key has, 2 to 256")
    p.add_argument("--export", action="store_true", help="show the key's backup, this once")
    p.set_defaults(run=cmd_init, device=True)
    sub.add_parser("pubkey").set_defaults(run=cmd_pubkey, device=True)
    p = sub.add_parser("sign")
    p.add_argument("file", nargs="?")
    p.add_argument("--digest")
    p.add_argument("-o", "--output", help="where the signature goes (default: FILE.sig)")
    p.add_argument("--stateless", action="store_true", help="a stateless signature: large, and it uses up nothing")
    p.set_defaults(run=cmd_sign, device=True)
    p = sub.add_parser("verify")
    p.add_argument("file", nargs="?", help="the file that was signed (leave out with --digest)")
    p.add_argument("signature", help="the signature's file")
    p.add_argument("--digest")
    p.add_argument("--pubkey", help="96 hexadecimal digits; without it the device is asked for its own")
    p.set_defaults(run=cmd_verify, device=False)
    p = sub.add_parser("wipe")
    p.add_argument("--yes", action="store_true", help="do not ask")
    p.set_defaults(run=cmd_wipe, device=True)
    p = sub.add_parser("recover")
    p.add_argument("file", nargs="?")
    p.add_argument("--digest")
    p.add_argument("-o", "--output", help="where the signature goes (default: FILE.sig)")
    p.add_argument("--pubkey", help="the key's public key, to be sure the backup is this key's")
    p.set_defaults(run=cmd_recover, device=False)
    p = sub.add_parser("sim", description=SIM_HELP, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--quick", action="store_true",
                   help="small trees on the stateless path (height 3): quicker, and its signatures are not "
                        "the draft's size")
    p.add_argument("--cores", type=int, choices=(1, 2, 4), default=4,
                   help="SHA-256 cores in the simulated device (default 4: fewer clocks to simulate)")
    p.set_defaults(run=cmd_sim, device=False)
    return ap


def main(argv=None, device=None, out=None):
    """Run one command. `device` stands in for the one on the serial port (the tests give a simulated one)."""
    out = out or sys.stdout
    args = parser().parse_args(argv)
    signer, link = device, device
    try:
        if args.command in ("sign", "verify", "recover"):
            digest_of(args)                 # what is wrong with the arguments is said before any port is opened
        if signer is None and (args.device or (args.command == "verify" and args.pubkey is None)):
            signer = dev.Device.open(args.port, args.baud)
        return args.run(args, signer, out)
    except (Failed, dev.SignerError, ValueError) as e:
        print(f"shrincs-wallet: {e}", file=sys.stderr)
        return 1
    finally:
        if signer is not None and link is None:
            signer.close()


if __name__ == "__main__":
    sys.exit(main())

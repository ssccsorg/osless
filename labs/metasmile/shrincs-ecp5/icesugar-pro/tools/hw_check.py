#!/usr/bin/env python3
"""Drive the ECP5 SHRINCS signer over the iCELink UART and check the reference vectors.

The board is expected to have a blank store. The key and counter now live in
the board SPI flash and survive reconfiguration, so wipe them with a TEST image
first (persist_check.py --wipe-only) and program the normal image again. The
script makes a key, checks the exported seed against the draft reference, signs
a 32-byte digest in both modes, and compares both signatures byte for byte.

    python3 tools/hw_check.py --port /dev/cu.usbmodem...
"""

import argparse
import fcntl
import hashlib
import os
import struct
import sys
import termios
import time
import tty

HERE = os.path.dirname(os.path.abspath(__file__))
UPSTREAM = os.path.abspath(os.path.join(HERE, "..", "upstream"))
sys.dont_write_bytecode = True
if UPSTREAM not in sys.path:
    sys.path.insert(0, UPSTREAM)

from host import owner, recover, regio, serial_port  # noqa: E402

DIGEST = hashlib.sha256(b"shrincs ecp5 hardware check").digest()
BOARD = "icesugar-pro"
BAUDRATE = 115200


def gate_path():
    here = HERE
    while True:
        candidate = os.path.join(here, "tools", "gates", "bench.py")
        if os.path.isfile(candidate):
            return candidate
        parent = os.path.dirname(here)
        if parent == here:
            return None
        here = parent


def resolve_port(port):
    if port:
        return port
    gate = gate_path()
    if gate is None:
        raise SystemExit("hw_check: pass --port or run from an osless checkout with tools/gates/bench.py")
    import subprocess

    result = subprocess.run([sys.executable, gate, "port", BOARD], capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit(result.stderr.strip() or "hw_check: the gate could not resolve the board port")
    return result.stdout.strip()


def open_serial(path, baud=BAUDRATE):
    """Raw serial open for macOS and Linux USB CDC ports."""
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    tty.setraw(fd)
    attrs = termios.tcgetattr(fd)
    attrs[2] &= ~termios.HUPCL
    attrs[2] |= termios.CLOCAL
    rate = getattr(termios, f"B{baud}")
    attrs[4] = attrs[5] = rate
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    try:
        fcntl.ioctl(fd, termios.TIOCMBIC, struct.pack("i", termios.TIOCM_DTR | termios.TIOCM_RTS))
    except OSError:
        pass
    return fd


def ms(clocks, clock_hz):
    return clocks / (clock_hz / 1000.0) if clock_hz else 0.0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", help="serial port; resolved through the gate when omitted")
    parser.add_argument("--baud", type=int, default=BAUDRATE)
    parser.add_argument("--signatures", type=int, default=256)
    parser.add_argument("--timeout", type=float, default=120.0)
    args = parser.parse_args()

    port = resolve_port(args.port)
    serial_port.open_serial = open_serial
    memory = regio.SerialMemory(port, args.baud, timeout=2.0)
    device = owner.Device(memory, patience=args.timeout)
    failures = []

    def check(name, condition, detail=""):
        mark = "ok" if condition else "FAIL"
        print(f"{name}: {mark}{(' ' + detail) if detail else ''}")
        if not condition:
            failures.append(name)

    try:
        info = device.info()
        print(f"port: {port} baud={args.baud} clock_hz={info.clock_hz}")
        print(f"initial: state={info.state} public_key={'yes' if info.public_key else 'no'} "
              f"test={info.test} memory_bad={info.memory_bad}")
        if info.public_key is not None:
            raise SystemExit("hw_check: the device already holds a key; wipe the flash store with the TEST image first")

        started = time.monotonic()
        info, seed = device.make_key(args.signatures, export=True)
        key_wait = time.monotonic() - started
        seckey, reference_pubkey = recover.recover_key(seed, owner.UNBALANCED, args.signatures - 1)
        check("keygen-reference", reference_pubkey == info.public_key)
        print(f"keygen: len=48 seed_exported=yes clocks={info.key_clocks} "
              f"device_ms={ms(info.key_clocks, info.clock_hz):.1f} host_ms={key_wait * 1000:.1f} "
              f"state={info.state} left={info.left}")

        stateful = device.sign(DIGEST)
        reference_stateful = owner.reference().shrincs_sign(DIGEST, b"", seckey, 0, None)
        check("stateful-reference", stateful.signature == reference_stateful)
        print(f"stateful: len={len(stateful.signature)} counter={stateful.number} "
              f"sign_clks={stateful.sign_clocks} total_clks={stateful.total_clocks} "
              f"device_ms={ms(stateful.sign_clocks, info.clock_hz):.1f} host_ms={device.waited * 1000:.1f}")

        after_stateful = device.info()
        print(f"after-stateful: state={after_stateful.state} used={after_stateful.used} "
              f"left={after_stateful.left} prepared={after_stateful.prepared}")
        check("counter-advanced", after_stateful.used == 1 and after_stateful.left == args.signatures - 1)

        stateless = device.sign_stateless(DIGEST)
        reference_stateless = owner.reference().shrincs_sign(DIGEST, b"", seckey, None, None)
        check("stateless-reference", stateless.signature == reference_stateless)
        print(f"stateless: len={len(stateless.signature)} "
              f"sign_clks={stateless.sign_clocks} total_clks={stateless.total_clocks} "
              f"device_ms={ms(stateless.sign_clocks, info.clock_hz):.1f} host_ms={device.waited * 1000:.1f}")

        final = device.info()
        check("stateless-left-counter", final.used == after_stateful.used and final.left == after_stateful.left)
        print(f"final: state={final.state} used={final.used} left={final.left}")
    finally:
        device.close()

    print("hw_check:", "PASS" if not failures else "FAIL " + ",".join(failures))
    return 0 if not failures else 1


if __name__ == "__main__":
    raise SystemExit(main())

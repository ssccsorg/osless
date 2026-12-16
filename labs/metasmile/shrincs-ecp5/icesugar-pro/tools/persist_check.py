#!/usr/bin/env python3
"""Check that the ECP5 signer's key and counter survive reconfiguration.

The board must start with a blank store (a normal image after a TEST-image wipe).
The script makes a key, signs 45 stateful messages so the journal crosses
sector compactions, reloads the bitstream through the gate so the FPGA
reconfigures, and checks that the same public key and counter come back and
that the next stateful signature still matches the draft reference. The seed
stays in memory and is never printed.

    python3 tools/persist_check.py --bitstream build/shrincs_icesugar_pro_c4.bit

With --wipe-only it wipes the store on a running TEST image and exits.
"""

import argparse
import hashlib
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from hw_check import BAUDRATE, BOARD, gate_path, ms, open_serial, resolve_port  # noqa: E402

from host import owner, recover, regio, serial_port  # noqa: E402

SIGNATURES = 256
SIGNS_BEFORE_RECONFIG = 45     # provision and 45 reserves use 1,658 entries, crossing sector compactions


def open_device(port, baud, timeout):
    serial_port.open_serial = open_serial
    memory = regio.SerialMemory(port, baud, timeout=2.0)
    return owner.Device(memory, patience=timeout)


def reconfigure(gate, bitstream):
    subprocess.run([sys.executable, gate, "flash", BOARD, "--bitstream", bitstream], check=True)


def wipe_only(port, baud, timeout, check):
    device = open_device(port, baud, timeout)
    try:
        info = device.info()
        if not info.test:
            check("wipe-test-image", False, "not a TEST image")
            return
        device.wipe()
        after = device.info()
        print(f"wipe: state={after.state} public_key={'yes' if after.public_key else 'no'}")
        check("wipe-cleared", after.public_key is None and after.state == "no key")
    finally:
        device.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", help="serial port; resolved through the gate when omitted")
    parser.add_argument("--baud", type=int, default=BAUDRATE)
    parser.add_argument("--timeout", type=float, default=120.0)
    parser.add_argument("--bitstream", help="bitstream passed to the gate for the reconfiguration")
    parser.add_argument("--wipe-only", action="store_true", help="wipe the store on a TEST image and exit")
    args = parser.parse_args()

    port = resolve_port(args.port)
    gate = gate_path()
    failures = []

    def check(name, condition, detail=""):
        mark = "ok" if condition else "FAIL"
        print(f"{name}: {mark}{(' ' + detail) if detail else ''}")
        if not condition:
            failures.append(name)

    if args.wipe_only:
        wipe_only(port, args.baud, args.timeout, check)
        print("persist_check:", "PASS" if not failures else "FAIL " + ",".join(failures))
        return 0 if not failures else 1

    if not args.bitstream:
        raise SystemExit("persist_check: --bitstream is required for the reconfiguration")
    if gate is None:
        raise SystemExit("persist_check: run from an osless checkout with tools/gates/bench.py")

    device = open_device(port, args.baud, args.timeout)
    try:
        info = device.info()
        print(f"port: {port} baud={args.baud} clock_hz={info.clock_hz}")
        print(f"initial: state={info.state} public_key={'yes' if info.public_key else 'no'} "
              f"test={info.test} memory_bad={info.memory_bad}")
        if info.public_key is not None or info.state != "no key":
            raise SystemExit("persist_check: the device already holds a key; wipe it with a TEST image")

        started = time.monotonic()
        made, seed = device.make_key(SIGNATURES, export=True)
        key_wait = time.monotonic() - started
        seckey, reference_pubkey = recover.recover_key(seed, owner.UNBALANCED, SIGNATURES - 1)
        check("keygen-reference", reference_pubkey == made.public_key)
        print(f"keygen: len=48 seed_exported=yes clocks={made.key_clocks} "
              f"device_ms={ms(made.key_clocks, made.clock_hz):.1f} host_ms={key_wait * 1000:.1f} "
              f"state={made.state} left={made.left}")

        reference = owner.reference()
        checked = 0
        count_before = SIGNS_BEFORE_RECONFIG
        first_total = 0
        max_total = 0
        max_index = 0
        host_total = 0.0
        for index in range(count_before):
            digest = hashlib.sha256(f"shrincs ecp5 persistence {index}".encode()).digest()
            made_sig = device.sign(digest)
            expected = reference.shrincs_sign(digest, b"", seckey, index, None)
            if made_sig.signature != expected or made_sig.number != index or made_sig.stateless:
                check("stateful-reference", False, f"index={index} counter={made_sig.number}")
                break
            checked += 1
            host_total += device.waited
            if index == 0:
                first_total = made_sig.total_clocks
            if made_sig.total_clocks > max_total:
                max_total = made_sig.total_clocks
                max_index = index
        check("stateful-loop-reference", checked == count_before,
              f"checked={checked} counter={checked - 1} used={device.info().used} "
              f"host_ms_total={host_total * 1000:.1f}")
        print(f"stateful-timing: first_total_clks={first_total} first_ms={ms(first_total, made.clock_hz):.2f} "
              f"max_total_clks={max_total} max_ms={ms(max_total, made.clock_hz):.2f} max_index={max_index}")
        before = device.info()
        check("stateful-loop-counter", before.used == count_before and before.left == SIGNATURES - count_before,
              f"used={before.used} left={before.left}")
        public_key = before.public_key
    finally:
        device.close()

    # Reload the same bitstream: the FPGA reconfigures and the journal stays in flash.
    reconfigure(gate, args.bitstream)
    device = open_device(port, args.baud, args.timeout)
    try:
        after = device.info()
        check("public-key-persisted", after.public_key == public_key)
        check("state-persisted", after.state == "ready" and after.used == count_before, f"state={after.state} "
              f"used={after.used} left={after.left} prepared={after.prepared}")
        print(f"after-reconfigure: state={after.state} public_key=same used={after.used} left={after.left} "
              f"prepared={after.prepared} memory_bad={after.memory_bad}")

        digest = hashlib.sha256(b"shrincs ecp5 persistence after reconfigure").digest()
        made_sig = device.sign(digest)
        expected = owner.reference().shrincs_sign(digest, b"", seckey, count_before, None)
        check("persisted-signature-reference", made_sig.signature == expected and made_sig.number == count_before
              and not made_sig.stateless, f"counter={made_sig.number} host_ms={device.waited * 1000:.1f}")
        final = device.info()
        check("counter-continued", final.used == count_before + 1 and final.left == SIGNATURES - count_before - 1,
              f"used={final.used} left={final.left}")
        print(f"final: state={final.state} used={final.used} left={final.left}")
    finally:
        device.close()

    print("persist_check:", "PASS" if not failures else "FAIL " + ",".join(failures))
    return 0 if not failures else 1


if __name__ == "__main__":
    raise SystemExit(main())

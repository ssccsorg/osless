#!/usr/bin/env python3
"""Sample the ECP5 ring-oscillator seed source and print basic health statistics.

Needs a TEST image (built with TEST=1), because every sample wipes the key
and makes a new one. Seeds stay in memory; only the statistics are printed.

    python3 tools/seed_check.py --samples 64
"""

import argparse
import math
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
UPSTREAM = os.path.abspath(os.path.join(HERE, "..", "upstream"))
TOOLS = HERE
for directory in (UPSTREAM, TOOLS):
    if directory not in sys.path:
        sys.path.insert(0, directory)
sys.dont_write_bytecode = True

from host import owner, regio, serial_port  # noqa: E402
from hw_check import BAUDRATE, open_serial, resolve_port  # noqa: E402


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", help="serial port; resolved through the gate when omitted")
    parser.add_argument("--samples", type=int, default=64)
    parser.add_argument("--timeout", type=float, default=180.0)
    args = parser.parse_args()

    port = resolve_port(args.port)
    serial_port.open_serial = open_serial
    memory = regio.SerialMemory(port, BAUDRATE, timeout=2.0)
    device = owner.Device(memory, patience=args.timeout)
    if not device.info().test:
        device.close()
        raise SystemExit("seed_check: the device is not a TEST image; build with TEST=1 and flash it")

    seeds, public_keys = [], []
    started = time.monotonic()
    try:
        for index in range(args.samples):
            if device.info().state != "no key":
                device.wipe()
            info, seed = device.make_key(signatures=256, export=True)
            if seed is None or len(seed) != 48:
                raise SystemExit("seed_check: the device did not export a 48-byte seed")
            seeds.append(seed)
            public_keys.append(info.public_key)
            if index == 0 or (index + 1) % 16 == 0 or index + 1 == args.samples:
                print(f"  {index + 1} seeds, {time.monotonic() - started:.0f} s", flush=True)
        device.wipe()
        info, _ = device.make_key(signatures=256)
        print(f"left with: {info.state} used {info.used}")
    finally:
        device.close()

    # Statistics follow upstream/host/seed_check.py; a pass is a smoke test, not an entropy proof.
    count, width = len(seeds), 384
    bits = [[(seed[i // 8] >> (7 - i % 8)) & 1 for i in range(width)] for seed in seeds]
    print(f"seeds: {count}; distinct: {len(set(seeds))}; distinct public keys: {len(set(public_keys))}")
    ones = sum(map(sum, bits))
    total = count * width
    print(f"ones: {100 * ones / total:.3f} % of {total} bits (z = {(ones - total / 2) / math.sqrt(total / 4):+.2f})")
    column = [sum(bit[i] for bit in bits) for i in range(width)]
    zs = [(value - count / 2) / math.sqrt(count / 4) for value in column]
    print(f"per bit position, share of ones: least {100 * min(column) / count:.1f} %, most "
          f"{100 * max(column) / count:.1f} %; largest |z| {max(map(abs, zs)):.2f}; "
          f"positions beyond 4 sigma: {sum(abs(z) > 4 for z in zs)}")
    chi_positions = sum(z * z for z in zs)
    print(f"  sum of z^2 over positions: {chi_positions:.0f} (fair: 384 +- {math.sqrt(2 * 384):.0f})")
    hist = [0] * 256
    for seed in seeds:
        for value in seed:
            hist[value] += 1
    expected = count * 48 / 256
    chi_bytes = sum((value - expected) ** 2 / expected for value in hist)
    print(f"byte values: chi-square {chi_bytes:.0f} (fair: 255 +- {math.sqrt(2 * 255):.0f}); "
          f"rarest {min(hist)}, commonest {max(hist)} (expected {expected:.0f})")
    adjacent = sum(bit[i] == bit[i + 1] for bit in bits for i in range(width - 1))
    trials = count * (width - 1)
    print(f"a bit equals the next bit: {100 * adjacent / trials:.3f} % "
          f"(z = {(adjacent - trials / 2) / math.sqrt(trials / 4):+.2f})")
    ints = [int.from_bytes(seed, "big") for seed in seeds]
    distances = [bin(a ^ b).count("1") for a, b in zip(ints, ints[1:])]
    mean = sum(distances) / len(distances)
    print(f"bits differing between one seed and the next: mean {mean:.1f} "
          f"(fair: 192, standard error {math.sqrt(96 / len(distances)):.2f}), "
          f"least {min(distances)}, most {max(distances)}")
    low, high = width, 0
    for i in range(count):
        for j in range(i + 1, count):
            distance = bin(ints[i] ^ ints[j]).count("1")
            low = min(low, distance)
            high = max(high, distance)
    pairs = count * (count - 1) // 2
    print(f"over all {pairs} pairs: least bits differing {low}, most {high}")
    flat = [value for bit in bits for value in bit]
    run = longest = 1
    for previous, current in zip(flat, flat[1:]):
        run = run + 1 if previous == current else 1
        longest = max(longest, run)
    print(f"longest run of one value: {longest} (fair: about {math.log2(total):.0f})")
    thirds = [sum(sum(bit[i:i + 128]) for bit in bits) / (count * 128) for i in (0, 128, 256)]
    print("ones in each third of the seed: " + ", ".join(f"{100 * third:.2f} %" for third in thirds))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

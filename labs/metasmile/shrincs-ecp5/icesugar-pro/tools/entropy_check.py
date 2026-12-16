#!/usr/bin/env python3
"""Sample the ECP5 ring-oscillator bit and measure its bias and entropy.

Needs a TEST image (built with TEST=1), because SOURCE_RAW and SOURCE_RUN are
test-only. SOURCE_RAW returns the 32 newest samples of the bit the seed source
folds into each seed bit, the newest lowest. UART reads are spaced by more than
32 clocks, so the words are disjoint in time and every adjacency check runs
inside a 32-bit word.

Acceptance: bit balance and adjacent-sample equality within 1 percentage point
of 50 %, every within-word lag equality within 2 points, longest run at most
log2(bits) + 20, and IID, lag, and Markov min-entropy estimates at least 0.9 bits
per raw sample. Passing is evidence about the sampled source; it does not prove
that the source or its conditioning is cryptographically sound.

    python3 tools/entropy_check.py --words 32768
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

WIDTH = 32
MASK = (1 << (WIDTH - 1)) - 1
BIAS_LIMIT = 0.01
LAG_LIMIT = 0.02
POSITION_Z = 5.0
MIN_ENTROPY_LIMIT = 0.9


def z_score(count, trials):
    return (count - trials / 2) / math.sqrt(trials / 4)


def read_words(device, count):
    words = []
    started = time.monotonic()
    device.dev.mem.write(device.dev.reg("SOURCE_RUN"), [1])
    try:
        for index in range(count):
            words.append(device.dev.mem.read(device.dev.reg("SOURCE_RAW"))[0])
            if (index + 1) % 4096 == 0 or index + 1 == count:
                print(f"  {index + 1} words, {time.monotonic() - started:.0f} s", flush=True)
    finally:
        device.dev.mem.write(device.dev.reg("SOURCE_RUN"), [0])
    return words, time.monotonic() - started


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", help="serial port; resolved through the gate when omitted")
    parser.add_argument("--words", type=int, default=32768)
    parser.add_argument("--timeout", type=float, default=180.0)
    args = parser.parse_args()
    if args.words < 1:
        raise SystemExit("entropy_check: --words must be positive")

    port = resolve_port(args.port)
    serial_port.open_serial = open_serial
    memory = regio.SerialMemory(port, BAUDRATE, timeout=2.0)
    device = owner.Device(memory, patience=args.timeout)
    try:
        if not device.info().test:
            raise SystemExit("entropy_check: the device is not a TEST image; build with TEST=1 and flash it")
        device.dev.idle()
        words, elapsed = read_words(device, args.words)
    finally:
        device.close()

    total = args.words * WIDTH
    ones = sum(word.bit_count() for word in words)
    p_one = ones / total
    frequency_z = z_score(ones, total)

    columns = [sum((word >> bit) & 1 for word in words) for bit in range(WIDTH)]
    position_zs = [z_score(value, args.words) for value in columns]
    position_z = max(map(abs, position_zs))

    transitions = sum(((word ^ (word >> 1)) & MASK).bit_count() for word in words)
    transition_trials = args.words * (WIDTH - 1)
    p_equal = (transition_trials - transitions) / transition_trials
    transition_z = z_score(transition_trials - transitions, transition_trials)

    worst_lag, worst_deviation, worst_z = 0, 0.0, 0.0
    for lag in range(1, WIDTH):
        mask = (1 << (WIDTH - lag)) - 1
        equal = sum(((~(word ^ (word >> lag))) & mask).bit_count() for word in words)
        trials = args.words * (WIDTH - lag)
        deviation = equal / trials - 0.5
        if abs(deviation) > abs(worst_deviation):
            worst_lag, worst_deviation, worst_z = lag, deviation, z_score(equal, trials)

    flat = "".join(f"{word:0{WIDTH}b}" for word in words)
    longest = run = 1
    for previous, current in zip(flat, flat[1:]):
        run = run + 1 if previous == current else 1
        longest = max(longest, run)
    run_limit = math.ceil(math.log2(total)) + 20

    n00 = sum((~(word | (word >> 1)) & MASK).bit_count() for word in words)
    n01 = sum((~word & (word >> 1) & MASK).bit_count() for word in words)
    n10 = sum((word & ~(word >> 1) & MASK).bit_count() for word in words)
    n11 = sum((word & (word >> 1) & MASK).bit_count() for word in words)
    p_max = max(n00 / (n00 + n01), n01 / (n00 + n01), n10 / (n10 + n11), n11 / (n10 + n11))
    markov_bits = -math.log2(p_max)
    iid_bits = -math.log2(max(p_one, 1.0 - p_one))
    lag_bits = -math.log2(0.5 + abs(worst_deviation))

    print(f"port: {port} raw words: {len(words)} ({total} bits) in {elapsed:.0f} s")
    print(f"ones: {100 * p_one:.3f} % (deviation {100 * (p_one - 0.5):+.3f} points, z = {frequency_z:+.2f}; "
          f"limit {100 * BIAS_LIMIT:.0f} point)")
    print(f"per bit position in a word: least {100 * min(columns) / args.words:.2f} %, "
          f"most {100 * max(columns) / args.words:.2f} %, largest |z| {position_z:.2f} "
          f"(limit {POSITION_Z:.0f})")
    print(f"adjacent samples equal: {100 * p_equal:.3f} % "
          f"(deviation {100 * (p_equal - 0.5):+.3f} points, z = {transition_z:+.2f}; "
          f"limit {100 * BIAS_LIMIT:.0f} point)")
    print(f"within-word lag equality, lags 1 to {WIDTH - 1}: largest deviation "
          f"{100 * abs(worst_deviation):.3f} points at lag {worst_lag} (z = {worst_z:+.2f}; "
          f"limit {100 * LAG_LIMIT:.0f} points)")
    print(f"longest run of one value: {longest} (limit {run_limit})")
    print(f"min-entropy estimates: iid {iid_bits:.3f}, lag {lag_bits:.3f}, Markov {markov_bits:.3f} "
          f"bits per raw sample (limit {MIN_ENTROPY_LIMIT:.1f})")

    failures = []
    if abs(p_one - 0.5) > BIAS_LIMIT:
        failures.append("frequency")
    if abs(p_equal - 0.5) > BIAS_LIMIT:
        failures.append("transition")
    if abs(worst_deviation) > LAG_LIMIT:
        failures.append("lag")
    if position_z > POSITION_Z:
        failures.append("position")
    if longest > run_limit:
        failures.append("run")
    if min(iid_bits, lag_bits, markov_bits) < MIN_ENTROPY_LIMIT:
        failures.append("min-entropy")
    print("entropy_check:", "PASS" if not failures else "FAIL " + ",".join(failures))
    return 0 if not failures else 1


if __name__ == "__main__":
    raise SystemExit(main())

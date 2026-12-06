#!/usr/bin/env python3
"""Arm the observer, then let the MCU run one bounded scenario.

Two USB devices, and the order matters. The observer clears its counters on
arm, and the scenario's first event has to be phase 0, or the order and balance
contracts count a violation the pins never produced.

The run is fixed length, so the report's event total is the same every time and
the baseline gate has an exact figure to compare.
"""
import os
import select
import sys
import time

from serial_port import open_port, release_modem_lines

ARM_TIMEOUT = 1.0
READY_TIMEOUT = 2.0
RUN_TIMEOUT = 10.0


def read_for(fd, seconds):
    out = b""
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        ready, _, _ = select.select([fd], [], [], 0.05)
        if ready:
            try:
                out += os.read(fd, 4096)
            except BlockingIOError:
                pass
    return out


def read_until(fd, token, seconds):
    out = b""
    end = time.monotonic() + seconds
    while time.monotonic() < end and token not in out:
        ready, _, _ = select.select([fd], [], [], 0.05)
        if ready:
            try:
                out += os.read(fd, 4096)
            except BlockingIOError:
                pass
    return out


def main(argv):
    if len(argv) < 3:
        print("usage: run_scenario.py <observer-device> <mcu-device>", file=sys.stderr)
        return 2
    observer, mcu = argv[1], argv[2]

    fd = open_port(observer)
    try:
        os.write(fd, b"A")
        ack = read_for(fd, ARM_TIMEOUT)
    finally:
        os.close(fd)
    if b"\x06" not in ack:
        print("no arm acknowledgement: %s" % ack[:16].hex(), file=sys.stderr)
        return 1

    fd = open_port(mcu)
    try:
        release_modem_lines(fd)
        text = read_until(fd, b"probe ready", READY_TIMEOUT)
        os.write(fd, b"G")
        text += read_until(fd, b"run:", RUN_TIMEOUT)
    finally:
        os.close(fd)

    lines = text.decode("utf-8", "replace").splitlines()
    for line in lines:
        if line.startswith("probe ready"):
            print(line)
    runs = [l for l in lines if l.startswith("run:")]
    if not runs:
        print("the MCU did not finish a run", file=sys.stderr)
        return 1
    print(runs[-1])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

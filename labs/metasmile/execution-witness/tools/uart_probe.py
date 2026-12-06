#!/usr/bin/env python3
"""Read a UART for a fixed time and report what arrived.

Independent of the witness protocol: it answers whether the line carries
anything at all and which byte repeats, which is what a clock liveness probe
or a stuck transmitter needs to know.
"""
import collections
import os
import select
import sys
import termios
import time


def configure(fd, baud):
    speed = getattr(termios, "B%d" % baud)
    iflag, oflag, cflag, lflag, _, _, cc = termios.tcgetattr(fd)
    cflag &= ~(termios.CSIZE | termios.PARENB | termios.CSTOPB | termios.CRTSCTS)
    cflag |= termios.CS8 | termios.CREAD | termios.CLOCAL
    cc = list(cc)
    cc[termios.VMIN] = 0
    cc[termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, [0, 0, cflag, 0, speed, speed, cc])


def main(argv):
    if len(argv) < 2:
        print("usage: uart_probe.py <device> [seconds] [baud]", file=sys.stderr)
        return 2
    dev = argv[1]
    secs = float(argv[2]) if len(argv) > 2 else 3.0
    baud = int(argv[3]) if len(argv) > 3 else 115200

    fd = os.open(dev, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    try:
        configure(fd, baud)
        seen = collections.Counter()
        total = 0
        deadline = time.monotonic() + secs
        while time.monotonic() < deadline:
            ready, _, _ = select.select([fd], [], [], 0.1)
            if not ready:
                continue
            try:
                chunk = os.read(fd, 4096)
            except BlockingIOError:
                continue
            if not chunk:
                continue
            total += len(chunk)
            seen.update(chunk)
    finally:
        os.close(fd)

    if total == 0:
        print("bytes=0 verdict=constant-line")
        return 1
    top = seen.most_common(4)
    hist = " ".join("0x%02X:%d" % (b, n) for b, n in top)
    print("bytes=%d distinct=%d %s" % (total, len(seen), hist))
    dominant, count = top[0]
    share = count * 100.0 / total
    print("dominant=0x%02X share=%.1f%%" % (dominant, share))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

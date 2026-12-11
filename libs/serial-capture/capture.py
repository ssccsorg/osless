"""Read a board's console without disturbing the chip, across a reset.

The port is chosen by USB identity, so this takes whatever path the host assigned.

A USB-to-UART bridge drives the chip's reset and boot strap from DTR and RTS, so both are
released after open: an asserted line holds the chip in reset or arms the bootloader, and
the firmware only runs with both released. A debug probe's virtual COM port does not wire
those lines to the target, so the release is a no-op there and the same reader serves both.

A power cycle or a reset re-enumerates the device. On macOS the old handle then reads as
end of file rather than failing, so a zero-length read is treated as departure: the handle
is closed and the port reopened, and the reader follows the device across it.

    python3 capture.py /dev/cu.usbmodem0000 30 > report.txt

No third-party package is needed.
"""

import errno
import fcntl
import os
import struct
import sys
import termios
import time
import tty

port = sys.argv[1]
seconds = float(sys.argv[2])
deadline = time.time() + seconds
chunks = bytearray()


def say(message):
    sys.stderr.write(message + "\n")
    sys.stderr.flush()


def open_port():
    fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    tty.setraw(fd)
    attrs = termios.tcgetattr(fd)
    # Closing a tty with HUPCL lowers DTR, which is a reset on a bridge-wired board.
    attrs[2] &= ~termios.HUPCL
    attrs[2] |= termios.CLOCAL
    attrs[4] = termios.B115200
    attrs[5] = termios.B115200
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    fcntl.ioctl(
        fd,
        termios.TIOCMBIC,
        struct.pack("i", termios.TIOCM_DTR | termios.TIOCM_RTS),
    );
    return fd


def drop(fd):
    try:
        os.close(fd)
    except OSError:
        pass


fd = None
while time.time() < deadline:
    if fd is None:
        try:
            fd = open_port()
            say("opened")
        except OSError:
            time.sleep(0.02)
            continue
    try:
        data = os.read(fd, 4096)
    except OSError as error:
        if error.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
            time.sleep(0.005)
            continue
        say("gone; reopening")
        drop(fd)
        fd = None
        time.sleep(0.02)
        continue
    if not data:
        say("eof; reopening")
        drop(fd)
        fd = None
        time.sleep(0.02)
        continue
    chunks += data

if fd is not None:
    drop(fd)

sys.stdout.buffer.write(bytes(chunks))
sys.stdout.buffer.flush()

"""
The serial port to the signer, opened raw at a given rate. Linux only.
"""
import array
import fcntl
import os
import termios


def open_serial(path, baud=115200):
    """The port's file descriptor, non-blocking. The USB bridge is asked not
    to sit on what it has received (by default it waits 16 ms for more),
    where the system lets an ordinary user ask."""
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    attrs = termios.tcgetattr(fd)
    attrs[0] = attrs[1] = attrs[3] = 0
    attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
    attrs[4] = attrs[5] = getattr(termios, f"B{baud}")
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    try:
        info = array.array("i", [0] * 32)
        fcntl.ioctl(fd, termios.TIOCGSERIAL, info)
        info[4] |= 0x2000                                # ASYNC_LOW_LATENCY
        fcntl.ioctl(fd, termios.TIOCSSERIAL, info)
    except OSError:
        pass
    termios.tcflush(fd, termios.TCIOFLUSH)
    return fd

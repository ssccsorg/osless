"""A raw 115200 port for the bench tools.

Both boards are plain USB serial devices. The port is opened non blocking so a
silent device is an error the caller can report instead of a hang.
"""
import fcntl
import os
import struct
import termios

TIOCM_DTR = 0x002
TIOCM_RTS = 0x004


def open_port(device, baud=115200):
    fd = os.open(device, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    speed = getattr(termios, "B%d" % baud)
    _, _, cflag, _, _, _, cc = termios.tcgetattr(fd)
    cflag &= ~(termios.CSIZE | termios.PARENB | termios.CSTOPB | termios.CRTSCTS)
    cflag |= termios.CS8 | termios.CREAD | termios.CLOCAL
    cc = list(cc)
    cc[termios.VMIN] = 0
    cc[termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, [0, 0, cflag, 0, speed, speed, cc])
    return fd


def release_modem_lines(fd):
    """Opening a port asserts DTR and RTS, and an auto reset circuit reads that
    as reset plus boot select, so the chip never reaches its application."""
    fcntl.ioctl(fd, termios.TIOCMBIC, struct.pack("i", TIOCM_DTR | TIOCM_RTS))

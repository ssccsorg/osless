"""
The register bridge's protocol (regio), host side: reading and writing
32-bit words of the device's register plane over its UART.

A frame is a payload and a CRC-16 (the Modbus one, low byte first); the
device takes a frame as ended after 3.5 character times of silence.

    read request    0x41 | address (4, high byte first) | count (2)
    read response   0x41 | count (2) | count words (4 each, high byte first)
    write request   0x42 | address (4) | count (2) | count words
    write response  0x42 | address (4) | count (2)
    exception       function | 0x80, then a code

`Memory` is what everything above this file is written against:
`read(address, count)` and `write(address, words)`. `SerialMemory` is
the device on a serial port; the tests have one that is a simulation.
A write the device refuses (a bus error from the register it was for)
raises RegioError with code DEVICE_FAIL; no answer raises TimeoutError.
"""
import os
import struct
import termios
import time

from host import serial_port

READ, WRITE = 0x41, 0x42
ILLEGAL_FUNCTION, BAD_ADDRESS, BAD_COUNT, DEVICE_FAIL = 1, 2, 3, 4
MAX_WORDS = 128                     # words in one frame: as many as the device takes


class RegioError(Exception):
    """The device answered with an exception, or with something that is not an answer."""

    def __init__(self, function, code, message=""):
        self.function, self.code = function, code
        super().__init__(f"regio: function 0x{function:02x}, code {code}" + (f": {message}" if message else ""))


def crc16(data):
    """CRC-16/MODBUS: polynomial 0xA001 (reflected), started at 0xFFFF."""
    crc = 0xFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return crc


def framed(payload):
    return payload + struct.pack("<H", crc16(payload))


def read_request(address, count):
    assert address % 4 == 0 and 0 < count <= 0xFFFF
    return framed(struct.pack(">BIH", READ, address, count))


def write_request(address, words):
    assert address % 4 == 0 and 0 < len(words) <= 0xFFFF
    return framed(struct.pack(">BIH", WRITE, address, len(words)) + b"".join(struct.pack(">I", w & 0xFFFFFFFF) for w in words))


def payload_of(frame, function):
    """A response's payload: its CRC checked, an exception raised."""
    if len(frame) < 4:
        raise RegioError(function, 0, f"an answer of {len(frame)} bytes")
    if crc16(frame) != 0:
        raise RegioError(function, 0, "the answer's CRC is wrong")
    if frame[0] & 0x80:
        raise RegioError(frame[0] & 0x7F, frame[1])
    if frame[0] != function:
        raise RegioError(frame[0], 0, f"an answer to function 0x{frame[0]:02x}, not 0x{function:02x}")
    return frame[:-2]


def read_response(frame, count):
    payload = payload_of(frame, READ)
    if len(payload) != 3 + 4 * count or struct.unpack(">H", payload[1:3])[0] != count:
        raise RegioError(READ, 0, "not the words asked for")
    return list(struct.unpack(f">{count}I", payload[3:]))


def write_response(frame, address, count):
    payload = payload_of(frame, WRITE)
    if len(payload) != 7 or struct.unpack(">IH", payload[1:7]) != (address, count):
        raise RegioError(WRITE, 0, "not the write that was sent")


class Memory:
    """The register plane. A subclass gives `transact(request, most)`: send
    a frame, return the answer's bytes (`most` is the longest it can be)."""

    def transact(self, request, most):
        raise NotImplementedError

    def read(self, address, count=1):
        words = []
        while count:
            n = min(count, MAX_WORDS)
            words += read_response(self.transact(read_request(address, n), 5 + 4 * n), n)
            address, count = address + 4 * n, count - n
        return words

    def write(self, address, words):
        """One frame for up to MAX_WORDS words: what must arrive together is sent together."""
        words = list(words)
        while words:
            now, words = words[:MAX_WORDS], words[MAX_WORDS:]
            write_response(self.transact(write_request(address, now), 9), address, len(now))
            address += 4 * len(now)


class SerialMemory(Memory):
    """The device on a serial port."""

    def __init__(self, port, baud=2000000, timeout=1.0):
        self.fd = serial_port.open_serial(port, baud)
        self.timeout = timeout
        self.gap = 40.0 / baud                          # more than the 3.5 characters that end a frame
        time.sleep(0.05)
        termios.tcflush(self.fd, termios.TCIOFLUSH)

    def transact(self, request, most):
        termios.tcflush(self.fd, termios.TCIFLUSH)
        time.sleep(self.gap)
        while request:
            try:
                request = request[os.write(self.fd, request):]
            except BlockingIOError:
                time.sleep(0.0005)
        got, end = b"", time.monotonic() + self.timeout
        # An exception is four bytes; anything else is as long as it was asked to be.
        while len(got) < most and not (len(got) >= 4 and got[0] & 0x80):
            try:
                chunk = os.read(self.fd, 65536)
            except BlockingIOError:
                chunk = b""
            if chunk:
                got += chunk
            elif time.monotonic() > end:
                if not got:
                    raise TimeoutError("no answer from the device")
                break
            else:
                time.sleep(0.0002)
        return got[:4] if got and got[0] & 0x80 else got

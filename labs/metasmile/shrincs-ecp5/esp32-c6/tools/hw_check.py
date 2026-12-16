#!/usr/bin/env python3
"""Drive the ESP32-C6 SHRINCS firmware and check it against vendored vectors."""

import argparse
import csv
import errno
import fcntl
import os
import select
import struct
import subprocess
import sys
import termios
import time
import tty

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
REF = os.path.join(ROOT, "ref", "shrincs-bip")
sys.dont_write_bytecode = True
sys.path.insert(0, REF)
from impl import shrincs as reference  # noqa: E402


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


def resolve_port(explicit):
    if explicit:
        return explicit
    gate = gate_path()
    if gate is None:
        raise SystemExit("hw_check: pass --port or run from an osless checkout with tools/gates/bench.py")
    result = subprocess.run(
        [sys.executable, gate, "port", "esp32-c6"],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise SystemExit(result.stderr.strip() or "hw_check: the gate could not resolve the board port")
    return result.stdout.strip()


class Link:
    def __init__(self, port):
        self.port = port
        self.fd = None
        self.buffer = bytearray()
        self.log = []

    def open(self):
        fd = os.open(self.port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        tty.setraw(fd)
        attrs = termios.tcgetattr(fd)
        attrs[2] &= ~termios.HUPCL
        attrs[2] |= termios.CLOCAL
        attrs[4] = termios.B115200
        attrs[5] = termios.B115200
        termios.tcsetattr(fd, termios.TCSANOW, attrs)
        fcntl.ioctl(
            fd,
            termios.TIOCMBIC,
            struct.pack("i", termios.TIOCM_DTR | termios.TIOCM_RTS),
        )
        self.fd = fd

    def close(self):
        if self.fd is not None:
            try:
                os.close(self.fd)
            except OSError:
                pass
            self.fd = None

    def write_line(self, text):
        data = (text + "\n").encode()
        offset = 0
        deadline = time.time() + 10
        while offset < len(data):
            if time.time() > deadline:
                raise TimeoutError("serial write timeout")
            _, writable, _ = select.select([], [self.fd], [], 0.1)
            if not writable:
                continue
            try:
                offset += os.write(self.fd, data[offset:])
            except OSError as error:
                if error.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
                    continue
                raise

    def _pump(self, timeout):
        if self.buffer.find(b"\n") >= 0:
            return True
        readable, _, _ = select.select([self.fd], [], [], timeout)
        if not readable:
            return False
        try:
            chunk = os.read(self.fd, 4096)
        except OSError as error:
            if error.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
                return False
            raise
        if not chunk:
            return False
        self.buffer.extend(chunk)
        return True

    def read_line(self, timeout):
        deadline = time.time() + timeout
        while True:
            newline = self.buffer.find(b"\n")
            if newline >= 0:
                raw = bytes(self.buffer[:newline])
                del self.buffer[: newline + 1]
                if raw.endswith(b"\r"):
                    raw = raw[:-1]
                line = raw.decode("utf-8", errors="replace")
                self.log.append(line)
                print(line, flush=True)
                return line
            remaining = deadline - time.time()
            if remaining <= 0:
                raise TimeoutError(f"no line within {timeout}s on {self.port}")
            self._pump(min(remaining, 0.2))

    def wait_for(self, predicate, timeout):
        deadline = time.time() + timeout
        seen = []
        while True:
            remaining = deadline - time.time()
            if remaining <= 0:
                raise TimeoutError("timed out waiting for expected output")
            line = self.read_line(remaining)
            seen.append(line)
            if predicate(line):
                return line, seen


def kv(line):
    fields = {}
    for token in line.split():
        if "=" in token:
            key, value = token.split("=", 1)
            fields[key] = value
    return fields


def parse_sign(link, command, timeout=120):
    link.write_line(command)
    visible = command if len(command) < 120 else command[:100] + "..."
    print(f">>> {visible}", flush=True)
    first, _ = link.wait_for(
        lambda line: line.startswith("sign ok ") or line.startswith("error "),
        timeout,
    )
    if first.startswith("error "):
        raise AssertionError(f"sign failed: {first}")
    sig_line, _ = link.wait_for(lambda line: line.startswith("sig "), 5)
    fields = kv(first)
    signature = sig_line.split(" ", 1)[1].strip()
    return fields, signature


def parse_status(link, timeout=120):
    link.write_line("status")
    print(">>> status", flush=True)
    line, _ = link.wait_for(lambda item: item.startswith("status "), timeout)
    return kv(line)


def reboot_and_capture(link, timeout):
    link.write_line("reboot")
    print(">>> reboot", flush=True)
    saw_reboot = False
    fresh = []
    last_data = time.time()
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            line = link.read_line(min(0.5, max(0.05, deadline - time.time())))
        except TimeoutError:
            if not saw_reboot and time.time() - last_data > 3.0:
                link.write_line("reboot")
                last_data = time.time()
            continue
        last_data = time.time()
        if line.strip() == "rebooting":
            saw_reboot = True
            fresh = []
            continue
        if saw_reboot:
            fresh.append(line)
            if line.strip() == "ready":
                return fresh
    raise TimeoutError("timed out waiting for a reboot to ready")


def reference_verify(pubkey_hex, message_hex, signature_hex, ctx_hex=""):
    pubkey = bytes.fromhex(pubkey_hex)
    message = bytes.fromhex(message_hex)
    signature = bytes.fromhex(signature_hex)
    ctx = bytes.fromhex(ctx_hex)
    return reference.shrincs_verify(message, signature, ctx, pubkey)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", help="override the USB-identity resolver")
    parser.add_argument("--timeout", type=float, default=180.0)
    args = parser.parse_args()

    with open(os.path.join(REF, "test_vectors", "signatures_valid.csv"), newline="") as fh:
        sig_rows = list(csv.DictReader(fh))
    with open(os.path.join(REF, "test_vectors", "keygen.csv"), newline="") as fh:
        keygen_rows = list(csv.DictReader(fh))

    row = sig_rows[0]
    stateless_row = sig_rows[3]
    assert row["pubkey"] == stateless_row["pubkey"]
    seed = row["seckey"][:96]
    structure = row["seckey"][128:132]
    message_hex = row["message"]
    pubkey_hex = row["pubkey"]
    stateful_expected = row["signature"]
    stateless_expected = stateless_row["signature"]
    balanced_row = next(item for item in keygen_rows if item["structure"] == "0108")

    port = resolve_port(args.port)
    print(f"port: {port}", flush=True)
    link = Link(port)
    link.open()
    try:
        boot = reboot_and_capture(link, args.timeout)
        assert any("shrincs-c6 boot" in line for line in boot), "missing boot banner"
        assert any(line.startswith("part esp32c6 mac ") for line in boot), "missing MAC line"
        print("boot-capture: ok", flush=True)

        status = parse_status(link)
        print(f"status-before-init: {status}", flush=True)

        link.write_line(
            f"init-test {seed} {structure}"
        )
        print(f">>> init-test {seed} {structure}", flush=True)
        init_line, _ = link.wait_for(
            lambda line: line.startswith("init-test "), args.timeout
        )
        assert init_line.startswith("init-test ok "), init_line
        init_fields = kv(init_line)
        assert init_fields.get("pubkey") == pubkey_hex, "hardware pubkey differs from vector"
        print(f"init-test-vector: ok keygen_ms={init_fields.get('keygen_ms')}", flush=True)

        status = parse_status(link)
        assert status.get("state") == "ready", status
        assert status.get("next") == "0", status
        assert status.get("capacity") == "7", status
        assert status.get("pubkey") == pubkey_hex, status
        print("init-status: ok", flush=True)

        fields, signature = parse_sign(link, f"sign {message_hex}")
        assert fields.get("mode") == "stateful", fields
        assert fields.get("ctr") == "0", fields
        assert fields.get("len") == "548", fields
        assert signature == stateful_expected, "stateful signature differs from vector"
        assert reference_verify(pubkey_hex, message_hex, signature), "reference rejected stateful"
        print(
            f"stateful-vector: ok len={fields.get('len')} ms={fields.get('ms')} reference=ok",
            flush=True,
        )
        link.write_line(f"verify {message_hex} {signature}")
        print(">>> verify <stateful signature>", flush=True)
        verify_line, _ = link.wait_for(
            lambda line: line.startswith("verify ") or line.startswith("error "),
            10,
        )
        assert verify_line == "verify ok", verify_line
        print("verify-stateful-device: ok", flush=True)

        status = parse_status(link)
        assert status.get("next") == "1", status
        print("counter-after-first-sign: ok", flush=True)

        boot2 = reboot_and_capture(link, args.timeout)
        assert any("key source=flash structure=0006 " in line for line in boot2), boot2
        status = parse_status(link)
        assert status.get("next") == "1", status
        fields, signature2 = parse_sign(link, f"sign {message_hex}")
        assert fields.get("mode") == "stateful", fields
        assert fields.get("ctr") == "1", fields
        assert reference_verify(pubkey_hex, message_hex, signature2), "reference rejected counter 1"
        print(
            f"stateful-after-reboot: ok ctr=1 ms={fields.get('ms')} reference=ok",
            flush=True,
        )
        link.write_line(f"verify {message_hex} {signature2}")
        print(">>> verify <counter 1 signature>", flush=True)
        verify_line, _ = link.wait_for(
            lambda line: line.startswith("verify ") or line.startswith("error "),
            10,
        )
        assert verify_line == "verify ok", verify_line
        print("verify-counter1-device: ok", flush=True)

        fields, stateless_signature = parse_sign(
            link, f"sign-stateless {message_hex}", args.timeout
        )
        assert fields.get("mode") == "stateless", fields
        assert fields.get("reason") == "forced", fields
        assert fields.get("len") == "5777", fields
        assert stateless_signature == stateless_expected, "stateless signature differs from vector"
        assert reference_verify(pubkey_hex, message_hex, stateless_signature)
        print(
            f"stateless-vector: ok len={fields.get('len')} ms={fields.get('ms')} reference=ok",
            flush=True,
        )
        link.write_line(f"verify {message_hex} {stateless_signature}")
        print(">>> verify <stateless signature>", flush=True)
        verify_line, _ = link.wait_for(
            lambda line: line.startswith("verify ") or line.startswith("error "),
            10,
        )
        assert verify_line == "verify ok", verify_line
        print("verify-stateless-device: ok", flush=True)

        link.write_line(
            f"init-test {balanced_row['seed']} {balanced_row['structure']}"
        )
        print(
            f">>> init-test <keygen row structure 0108> {balanced_row['structure']}",
            flush=True,
        )
        balanced_line, _ = link.wait_for(
            lambda line: line.startswith("init-test "), args.timeout
        )
        assert balanced_line.startswith("init-test ok "), balanced_line
        balanced_fields = kv(balanced_line)
        assert balanced_fields.get("pubkey") == balanced_row["pubkey"], "keygen vector mismatch"
        print(
            f"keygen-balanced8-vector: ok keygen_ms={balanced_fields.get('keygen_ms')}",
            flush=True,
        )
        fields, balanced_signature = parse_sign(link, f"sign {message_hex}", args.timeout)
        assert fields.get("mode") == "stateful", fields
        assert fields.get("ctr") == "0", fields
        assert fields.get("len") == "660", fields
        assert reference_verify(
            balanced_row["pubkey"], message_hex, balanced_signature
        ), "reference rejected balanced signature"
        print(
            f"balanced8-stateful: ok len={fields.get('len')} ms={fields.get('ms')} reference=ok",
            flush=True,
        )
        link.write_line(
            f"verify {message_hex} {balanced_signature}"
        )
        verify_line, _ = link.wait_for(
            lambda line: line.startswith("verify ") or line.startswith("error "),
            10,
        )
        assert verify_line == "verify ok", verify_line
        print("verify-balanced8-device: ok", flush=True)

        print("hw_check: PASS", flush=True)
    finally:
        link.close()


if __name__ == "__main__":
    raise SystemExit(main())

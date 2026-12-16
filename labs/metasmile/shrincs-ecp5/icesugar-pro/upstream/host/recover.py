"""
A key recovered from its backup, in software: stateless signatures only.

The backup is the seed the key was made from, with the shape and depth
of its stateful tree, as handed over once when the key was made
(`shrincs-wallet init --export`). From it the draft's reference code
makes the same key again and signs with it.

There is no stateful signing here, and there must never be. A copy of a
key outside the device does not know how far the device's counter has
got; the draft's rule for a key restored from a backup is that it signs
on the stateless path only. A stateless signature needs no counter and
uses none up, so the device, if it still exists, is not disturbed by it.

    BACKUP = seed (48 bytes) | tree shape (1) | tree depth (1) | CRC-32 (4)

written as 108 hexadecimal digits, in groups of four for copying. The
checksum is against copying errors and nothing else.
"""
import zlib

from host import owner as signer

BACKUP_SIZE = signer.SEED_SIZE + 2
STATELESS_MARK = signer.STATELESS_MARK


class BadBackup(Exception):
    """What was given is not a backup: wrong length, not hexadecimal, or its checksum fails."""


def backup_string(seed, shape, depth):
    """The backup as text: 108 hexadecimal digits in groups of four."""
    if len(seed) != signer.SEED_SIZE:
        raise ValueError("a seed is 48 bytes")
    body = bytes(seed) + bytes([shape, depth])
    digits = (body + zlib.crc32(body).to_bytes(4, "big")).hex()
    return " ".join(digits[i:i + 4] for i in range(0, len(digits), 4))


def parse_backup(text):
    """(seed, shape, depth) from a backup as text; spaces and case do not matter."""
    digits = "".join(text.split())
    try:
        raw = bytes.fromhex(digits)
    except ValueError:
        raise BadBackup("a backup is hexadecimal digits") from None
    if len(raw) != BACKUP_SIZE + 4:
        raise BadBackup(f"a backup is {2 * (BACKUP_SIZE + 4)} hexadecimal digits; this is {len(digits)}")
    body = raw[:BACKUP_SIZE]
    if zlib.crc32(body).to_bytes(4, "big") != raw[BACKUP_SIZE:]:
        raise BadBackup("the backup's checksum fails: a digit was copied wrongly")
    return body[:signer.SEED_SIZE], body[-2], body[-1]


def recover_key(seed, shape, depth):
    """(secret key, public key) the draft's reference key generation makes from a backup."""
    made = signer.reference().shrincs_keygen(bytes(seed), bytes([shape, depth]))
    if not isinstance(made, tuple):
        raise BadBackup("the reference makes no key from this backup's tree shape and depth")
    return made


def sign_stateless(seckey, digest):
    """A stateless signature on 32 bytes, by the draft's reference signer: 5,777 bytes."""
    if len(digest) != signer.MESSAGE_SIZE:
        raise ValueError("32 bytes are signed: hash the message first")
    signature = signer.reference().shrincs_sign(bytes(digest), b"", bytes(seckey), None, None)
    if not isinstance(signature, bytes) or signature[0] != STATELESS_MARK:
        raise RuntimeError("the reference made no stateless signature")
    return signature

"""
The signer's request and response records: making the one and reading
the other. The formats are host/regmap.py's (docs/regmap.md); nothing
here knows what carries the bytes.
"""
from collections import namedtuple

from host import regmap

Response = namedtuple("Response", "tag signed refused stateless causes counter signature")
CAUSES = {regmap.NO_KEY: "no key", regmap.MEMORY: "the memory did not answer or read back",
          regmap.KEY_BAD: "the key's tree does not come to its root",
          regmap.CHECK: "the signature made did not pass its own check",
          regmap.NO_LEAF: "no one-time leaf can be used and signing stateless was not allowed"}
HEAD = sum(n for _, n in regmap.RESPONSE_HEAD)


def crc8(data, start):
    """CRC-8, polynomial 0x07, high bit first, no reflection, nothing XORed at the end."""
    c = start
    for b in data:
        c ^= b
        for _ in range(8):
            c = ((c << 1) ^ 0x07 if c & 0x80 else c << 1) & 0xFF
    return c


def request(message, tag, stateless=False, key=0):
    """The 40 bytes that ask for `message` (32 bytes) to be signed."""
    assert len(message) == 32 and 0 <= tag < 65536 and 0 <= key < 256
    body = bytes(message) + bytes([regmap.FLAG_STATELESS if stateless else 0, key]) + tag.to_bytes(2, "little") + bytes(3)
    return body + bytes([crc8(body, regmap.CRC_REQUEST)])


def response_length(head):
    """How many bytes a response is, from its first ten."""
    return HEAD + int.from_bytes(head[8:10], "little") + 1


def response(data):
    """A response as a Response, or None if it is not one: too short, not
    the length it says, or its CRC wrong. `causes` is the set of the
    refusal bits that are set (see CAUSES)."""
    if len(data) < HEAD + 1 or len(data) != response_length(data):
        return None
    if crc8(data[:-1], regmap.CRC_RESPONSE) != data[-1]:
        return None
    result = data[2]
    signed, refused = bool(result & regmap.SIGNED), bool(result & regmap.REFUSED)
    if signed == refused or (signed and len(data) == HEAD + 1):
        return None
    return Response(tag=int.from_bytes(data[0:2], "little"), signed=signed, refused=refused,
                    stateless=bool(result & regmap.STATELESS),
                    causes=frozenset(bit for bit in CAUSES if result & bit),
                    counter=int.from_bytes(data[4:8], "little"), signature=bytes(data[HEAD:-1]))

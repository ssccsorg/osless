"""
The signer's persistent state: where it lives in a byte-addressed
non-volatile memory, and the only operations allowed on it.

This is the model of the hardware's counter store. It is written against
the draft's section On Managing State: the counter is advanced in storage
and read back before a signature is given out, it never decreases, and if
it cannot be read with certainty the stateful path is refused.

Layout (addresses in bytes):

    0x000  key record    "SHRK" | version 1 | the 82-byte secret key | CRC-32      91 bytes
    0x080  counter slot  "C" | key id (4) | counter (8, big-endian) | CRC-32      17 bytes
    0x0A0  counter slot  the same

The counter in a slot is the number of the next unused one-time leaf:
the number of stateful signatures already reserved. The key id is the
CRC-32 of the secret key, so a slot left over from one key is never read
as the counter of another.

There are two slots, and at rest both hold the same counter. To advance
it, the slot that is behind or unreadable is written first (or the
second slot, if they are level), then the other. A write cut short by a
loss of power can spoil only the slot being written, and the other then
holds either the old counter, whose signature has not been given out, or
the new one. Reading takes the larger counter of the slots that check
out. If neither does, there is no counter, and no stateful signature.

Both, not one in turn: with the slots written alternately the older one
would hold the counter of a signature that HAS been given out, and
damage to the newer one, at any later time, would bring that counter
back.

`reserve` is the only way to get a counter to sign with. It writes the
next counter to both slots, reading each back, and only then returns the
current one. When the current one is the key's last, what it writes says
the key is used up, before that last signature is made.

What this does not do: stop someone who can write the memory from putting
an old counter back. That needs storage the outside cannot rewrite.
"""
import zlib
from dataclasses import dataclass

KEY_AT = 0x000
SLOTS_AT = (0x080, 0x0A0)
KEY_MAGIC = b"SHRK\x01"
SLOT_MAGIC = b"C"
SECKEY_SIZE = 82
KEY_RECORD_SIZE = len(KEY_MAGIC) + SECKEY_SIZE + 4
SLOT_SIZE = len(SLOT_MAGIC) + 4 + 8 + 4

NO_KEY, NO_COUNTER, USED_UP, READY = "no key", "no counter", "used up", "ready"


def crc(data):
    return zlib.crc32(data).to_bytes(4, "big")


def key_record(seckey):
    assert len(seckey) == SECKEY_SIZE
    body = KEY_MAGIC + seckey
    return body + crc(body)


def slot_record(seckey, counter):
    body = SLOT_MAGIC + crc(seckey) + counter.to_bytes(8, "big")
    return body + crc(body)


@dataclass(frozen=True)
class State:
    status: str                # NO_KEY, NO_COUNTER, USED_UP or READY
    seckey: bytes = b""
    counter: int = -1          # the next unused leaf, when there is one or the key is used up
    slot: int = -1             # a slot that holds it
    behind: int = -1           # the slot to write first: one that is unreadable or holds less (else 1)

    @property
    def depth(self):
        return self.seckey[65]


def read_state(nv):
    """What the memory says. `nv` is indexable bytes."""
    record = bytes(nv[KEY_AT:KEY_AT + KEY_RECORD_SIZE])
    if record[:len(KEY_MAGIC)] != KEY_MAGIC or crc(record[:-4]) != record[-4:]:
        return State(NO_KEY)
    seckey = record[len(KEY_MAGIC):-4]
    held = []
    for at in SLOTS_AT:
        slot = bytes(nv[at:at + SLOT_SIZE])
        ok = slot[:1] == SLOT_MAGIC and slot[1:5] == crc(seckey) and crc(slot[:-4]) == slot[-4:]
        held.append(int.from_bytes(slot[5:13], "big") if ok else -1)
    best = max(held)
    if best < 0:
        return State(NO_COUNTER, seckey)
    where = held.index(best)
    behind = 0 if held[0] < held[1] else 1
    # Shape 0 is the unbalanced tree: depth + 1 leaves, counters 0 to depth.
    last = seckey[65] if (seckey[64] == 0 and seckey[65] != 0) else -1
    return State(READY if best <= last else USED_UP, seckey, best, where, behind)


def writes_for_provision(seckey):
    """The byte writes, in order, that install a key with its counter at
    zero. The slots are spoiled first, so that at no point is there a
    readable key with a counter that is not its own. The key record is
    written without its first byte (a zero in its place, which makes it
    no record), then the slots, and that first byte last: with it the key
    is there, whole and with its counter. A cut anywhere before it leaves
    no key, never a key without a counter, which a device that cannot be
    wiped would keep for good."""
    record = key_record(seckey)
    out = [(at, 0) for at in SLOTS_AT]
    out += [(KEY_AT, 0)] + [(KEY_AT + i, b) for i, b in enumerate(record) if i]
    for at in SLOTS_AT:
        out += [(at + i, b) for i, b in enumerate(slot_record(seckey, 0))]
    out += [(KEY_AT, record[0])]
    return out


def writes_for_wipe():
    """The byte writes that destroy the key: its record first, then the slots."""
    return ([(KEY_AT + i, 0) for i in range(KEY_RECORD_SIZE)]
            + [(at + i, 0) for at in SLOTS_AT for i in range(SLOT_SIZE)])


def provision(nv, seckey):
    """Install a key. Refused (False) while the memory holds a readable key: wipe first."""
    if read_state(nv).status != NO_KEY:
        return False
    for at, b in writes_for_provision(seckey):
        nv[at] = b
    return read_state(nv) == State(READY if seckey[65] and not seckey[64] else USED_UP, seckey, 0, 0, 1)


def wipe(nv):
    for at, b in writes_for_wipe():
        nv[at] = b


def reserve(nv):
    """The counter to make the next stateful signature with, or None if
    there is to be none. Advances the stored counter first."""
    state = read_state(nv)
    if state.status != READY:
        return None
    record = slot_record(state.seckey, state.counter + 1)
    for which in (state.behind, 1 - state.behind):
        target = SLOTS_AT[which]
        for i, b in enumerate(record):
            nv[target + i] = b
        if bytes(nv[target:target + SLOT_SIZE]) != record:       # read back
            return None
    return state.counter

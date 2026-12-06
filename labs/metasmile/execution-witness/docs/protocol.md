# Wire protocol

One link, 115200 8N1, request and response. The observer accepts a command only
while idle, and the host sends one command at a time.

## Commands

| Byte | Meaning |
|---|---|
| `0x50` `P` | Send a report. |
| `0x41` `A` | Arm. Clears counters, intervals, contracts, the chain, and the ring. Answers `0x06`. |
| `0x52` `R` | Followed by four bytes: `start_hi start_lo count_hi count_lo`. Dumps `count` records starting at ring slot `start`. |

Any other byte answers `0x15`. A zero count is rejected with `0x15`.

A self-test bitstream also starts its event injector on `A`, which is how the
capture path is exercised without a board on the event pins.

## Reading the link

Opening a USB CDC puts a few stray bytes on the wire, and the observer answers
each one with `0x15`. A report is therefore found by its magic and its CRC
rather than by its position: the host discards bytes until a 160 byte candidate
starting at `W1TN` passes the CRC check. The dump frame follows the same rule,
and a host asks for one only when the reported window is non empty.

## Report

160 bytes. All multi byte fields are little endian. CRC32 covers bytes 0 to 151
and is stored at 152.

| Offset | Size | Field |
|---:|---:|---|
| 0 | 4 | `W1TN` |
| 4 | 1 | version, 1 |
| 5 | 1 | flags, bit 0 armed, bit 1 any violation |
| 8 | 8 | total events since arm |
| 16 | 8 | chain head |
| 24 | 8 | chain base |
| 32 | 4 | window head, the next ring slot |
| 36 | 4 | window length, at most 1024 |
| 40 | 2 | order violations |
| 42 | 2 | balance violations |
| 44 | 2 | open section mask, one bit per group |
| 48 | 4 | deadline misses |
| 56 | 8 | observer cycles since arm |
| 64 | 32 | event count per id, 16 fields of 2 bytes |
| 96 | 32 | per phase minimum, maximum, budget misses, warning hits, 8 bytes each |
| 128 | 8 | phase budgets, 4 fields of 2 bytes |
| 136 | 8 | enables, byte 0 deadline, 1 balance, 2 order |
| 144 | 8 | warning threshold per phase, 4 fields of 2 bytes |
| 152 | 4 | CRC32 |
| 156 | 4 | zero |

A phase with no measured interval reports minimum `0xFFFF` and maximum 0. The
warning threshold is below the budget and is what turns "still inside the
deadline but the tail moved" into a number the gate can compare.

## Dump

```
'D' version count_hi count_lo  record*count  crc32
```

The CRC covers the four byte header and every record byte, and is sent after
them. Each record is ten bytes:

| Offset | Size | Field |
|---:|---:|---|
| 0 | 8 | observer cycle, little endian |
| 8 | 1 | flags in the high nibble, id in the low nibble |
| 9 | 1 | tag |

Flags: bit 0 first occurrence of this id since arm, bit 1 deadline miss on this
event, bit 2 order violation on this event, bit 3 unbalanced exit on this event.

## Commitment

The chain is a 64 bit fold applied twice per event.

```
fold(h, x):
    t = h xor x
    t = rotate_left(t, 13)
    t = t + 0x9E3779B97F4A7C15
    return t xor (t >> 29)

chain = fold(fold(chain, cycle), (id << 12) | (tag << 4) | flags)
```

The seed is `0xCBF29CE484222325`.

The chain head covers every event since arm. The chain base covers every event
already evicted from the ring. Because the ring holds 1024 records and the base
advances by folding the record it replaces, the host can check that replaying
the window from the base reaches the head without ever seeing an evicted record.
Two readouts chain together when their windows overlap: the overlap has to agree
byte for byte, and the base of the later readout follows from the earlier one.

The firmware cannot compute a consistent base and head for a sequence it did not
produce, because it never sees the fold state. It can only influence the record
through the pins.

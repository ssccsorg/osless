#!/usr/bin/env python3
"""Pack flat binaries into the UF2 blocks a bootloader accepts.

A UF2 bootloader presents a mass-storage drive when it is entered and writes whatever `.uf2` is
copied onto it. A block is 512 bytes: eight 32-bit header words, 476 bytes of payload, and a
closing magic. The payload that matters is the first 256 bytes. Nothing here needs a third-party
package, so a machine with python3 can flash the board.

    python3 uf2.py --out firmware.uf2 0x26000:app.bin 0x70000:data.bin

Several parts go into one file on purpose: the bootloader reboots when the file it is given is
closed, so a second copy would find no drive. Every part in one file is written before that.

Each argument is `address:path`, with the addresses the target's memory map gives. A bootloader
that refuses a file carrying a family id accepts the same file without one, so `--no-family` drops
it.
"""

import argparse
import struct

MAGIC_START_0 = 0x0A324655
MAGIC_START_1 = 0x9E5D5157
MAGIC_END = 0x0AB16F30
FLAG_FAMILY_PRESENT = 0x00002000
FAMILY_NRF52840 = 0xADA52840
PAYLOAD = 256


def blocks(data: bytes, address: int, family: bool, first: int, count: int):
    here = (len(data) + PAYLOAD - 1) // PAYLOAD
    for index in range(here):
        chunk = data[index * PAYLOAD : (index + 1) * PAYLOAD]
        flags = FLAG_FAMILY_PRESENT if family else 0
        trailer = FAMILY_NRF52840 if family else len(data)
        header = struct.pack(
            "<8I",
            MAGIC_START_0,
            MAGIC_START_1,
            flags,
            address + index * PAYLOAD,
            PAYLOAD,
            first + index,
            count,
            trailer,
        )
        block = header + chunk.ljust(476, b"\x00") + struct.pack("<I", MAGIC_END)
        assert len(block) == 512, len(block)
        yield block


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True)
    parser.add_argument("--no-family", action="store_true")
    parser.add_argument("parts", nargs="+", help="ADDRESS:FILE, for example 0x26000:app.bin")
    args = parser.parse_args()

    parts = []
    for part in args.parts:
        address, path = part.split(":", 1)
        parts.append((int(address, 0), open(path, "rb").read()))

    # The block numbering has to cover the whole file, so the parts are counted first.
    total = sum((len(data) + PAYLOAD - 1) // PAYLOAD for _, data in parts)
    out = bytearray()
    first = 0
    for address, data in parts:
        for block in blocks(data, address, not args.no_family, first, total):
            out += block
        first += (len(data) + PAYLOAD - 1) // PAYLOAD

    with open(args.out, "wb") as file:
        file.write(out)
    for address, data in parts:
        print(f"uf2: {len(data)} bytes at 0x{address:08x}")
    print(f"uf2: {len(out) // 512} blocks to {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

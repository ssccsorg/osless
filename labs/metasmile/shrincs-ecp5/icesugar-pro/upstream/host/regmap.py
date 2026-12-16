#!/usr/bin/env python3
"""
The signer's register page and its record formats: the one definition.

    python3 host/regmap.py            # rewrite rtl/signer_regs.vh, signer_records.vh, signer_results.vh and docs/regmap.md
    python3 host/regmap.py --check    # exit 1 if either is not what this would write

The page is 256 bytes of 32-bit words. Where it sits on a board's
register plane is the board's business; addresses here are offsets
into it. Words that hold bytes (the public key, the seed) hold them in
order, the first byte in the low eight bits: read as bytes at rising
addresses, the page is the object.

tests/test_regmap.py fails if the generated files are not this file's.
"""
import os
import sys

APP_ID = 0x53485253                 # "SHRS"
APP_VER = 1                         # goes up when a host written for the old page would break
MAKE_KEY_MAGIC = 0x4D4B4500         # "MKE", then the flags in the low byte
MAKE_KEY_EXPORT = 1                 #   flag: open the seed window
WIPE_MAGIC = 0x57495045             # "WIPE"

# name, offset, words, access, test builds only, what it is
REGS = [
    ("APP_ID", 0x00, 1, "r", False, "the fixed word for this application, \"SHRS\""),
    ("APP_VER", 0x04, 1, "r", False, "the version of this page and of the records"),
    ("STATE", 0x08, 1, "r", False,
     "[0] busy; [2:1] key: 0 none, 1 no readable counter, 2 no one-time leaf left, 3 ready; "
     "[3] the key's tree is prepared; [4] the memory did not answer or read back; "
     "[5] the seed window is open; [6] a test build; "
     "[9:8] the last make-key: 0 none yet, 1 made, 2 not made (the memory failed, or the tree could not be made), "
     "3 not made: the seed source did not pass its check"),
    ("COUNTER", 0x0C, 1, "r", False, "the next unused one-time leaf"),
    ("TREE", 0x10, 1, "r", False, "[7:0] the stateful tree's shape, [15:8] its depth; 0 when there is no key"),
    ("CLOCKS_KEY", 0x14, 1, "r", False,
     "clocks the last key took to make: its hashing, and the stateless signature that checks it before it is kept"),
    ("CLOCKS_TREE", 0x18, 1, "r", False, "clocks the last preparing of a tree took"),
    ("CLOCKS_SIGN", 0x1C, 1, "r", False, "clocks the last signature's hashing took"),
    ("CLOCKS_TOTAL", 0x20, 1, "r", False,
     "clocks from the last request's last byte to its response being ready, the counter's update included"),
    ("PARAMS", 0x24, 1, "r", False, "[3:0] SHA-256 cores, [11:8] height of the stateless path's trees, [19:16] of its few-time trees"),
    ("CLOCK_HZ", 0x28, 1, "r", False, "the clock the image was built for, in Hz"),
    ("FALLBACK", 0x30, 1, "rw", False,
     "[0] a request without the stateless flag may be signed stateless when no one-time leaf can be used (default 1)"),
    ("KEY_DEPTH", 0x34, 1, "rw", False, "[7:0] the depth of the tree the next key is made with, 1 to 255 (default 255)"),
    ("MAKE_KEY", 0x38, 1, "w", False,
     "written with 0x4D4B45 in the upper three bytes: make a key, from a seed the device makes itself. "
     "[0] of the value: open the seed window. Refused (a bus error) while busy, or if there is a key"),
    ("SEED_TAKEN", 0x3C, 1, "w", False, "any value: close the seed window"),
    ("PUBKEY", 0x40, 12, "r", False, "pk_seed, the stateless root, the stateful root: 48 bytes; 0 when there is no key"),
    ("SEED", 0x80, 12, "r", False,
     "the 48-byte seed the key was made from, while the seed window is open; 0 otherwise"),
    ("SEED_IN", 0xC0, 12, "w", True,
     "a seed for the next make-key to use instead of the device's own, written in order from the first word; "
     "refused if there is a key. With a seed begun and not whole, make-key is refused"),
    ("WIPE", 0xF0, 1, "w", True, "written with \"WIPE\" (0x57495045): destroy the key and its counter"),
    ("SOURCE_RAW", 0xF4, 1, "r", True,
     "the 32 newest samples of the bit the seed source folds its seed from, the newest lowest"),
    ("SOURCE_RUN", 0xF8, 1, "w", True,
     "[0] keep the seed source's oscillators running, so that SOURCE_RAW moves (it runs by itself while a seed is made)"),
]
REG = {name: offset for name, offset, *_ in REGS}

# The records. Field: name, bytes.
REQUEST = [("message", 32), ("flags", 1), ("key", 1), ("tag", 2), ("reserved", 3), ("crc8", 1)]
RESPONSE_HEAD = [("tag", 2), ("result", 1), ("reserved", 1), ("counter", 4), ("length", 2)]
REQUEST_BYTES = sum(n for _, n in REQUEST)
FLAG_STATELESS = 1
CRC_REQUEST, CRC_RESPONSE = 0xC3, 0x5A      # where each direction's CRC-8 starts
# The result byte of a response.
SIGNED, REFUSED, STATELESS = 1 << 0, 1 << 1, 1 << 2
NO_KEY, MEMORY, KEY_BAD, CHECK, NO_LEAF = 1 << 3, 1 << 4, 1 << 5, 1 << 6, 1 << 7
RESULT_BITS = [
    (0, "SIGNED", "a signature follows"),
    (1, "REFUSED", "none does; never with SIGNED"),
    (2, "STATELESS", "the signature is a stateless one: no one-time leaf was spent"),
    (3, "NO_KEY", "refused: there is no key, or not the one asked for"),
    (4, "MEMORY", "refused: the memory did not answer or did not read back"),
    (5, "KEY_BAD", "refused: the key's tree does not come to the key's root"),
    (6, "CHECK", "refused: the signature made did not pass its own check (if a counter is given, that leaf is spent)"),
    (7, "NO_LEAF", "refused: no one-time leaf can be used and signing stateless was not allowed"),
]


def header():
    lines = ["// signer_regs.vh -- GENERATED by host/regmap.py: do not edit; change the generator.",
             "// Offsets of the signer's page, and its fixed values."]
    for name, offset, words, access, test, _ in REGS:
        lines.append("localparam [7:0]  R_%-12s = 8'h%02x;%s" % (name, offset, "     // %d words" % words if words > 1 else ""))
    lines += ["localparam [31:0] APP_ID_VAL     = 32'h%08x;" % APP_ID,
              "localparam [31:0] APP_VER_VAL    = 32'd%d;" % APP_VER,
              "localparam [23:0] MAKE_KEY_MAGIC = 24'h%06x;" % (MAKE_KEY_MAGIC >> 8),
              "localparam [31:0] WIPE_MAGIC     = 32'h%08x;" % WIPE_MAGIC]
    return "\n".join(lines) + "\n"


def records():
    lines = ["// signer_records.vh -- GENERATED by host/regmap.py: do not edit; change the generator.",
             "// The framing of the signer's request and response records.",
             "localparam [5:0]  REQUEST_LAST   = 6'd%d;       // a request's last byte" % (REQUEST_BYTES - 1),
             "localparam [7:0]  CRC_REQUEST    = 8'h%02x;" % CRC_REQUEST,
             "localparam [7:0]  CRC_RESPONSE   = 8'h%02x;" % CRC_RESPONSE]
    return "\n".join(lines) + "\n"


def results():
    lines = ["// signer_results.vh -- GENERATED by host/regmap.py: do not edit; change the generator.",
             "// The bits of a response's result byte."]
    for bit, name, _ in RESULT_BITS:
        lines.append("localparam integer RES_%-9s = %d;" % (name, bit))
    return "\n".join(lines) + "\n"


def document():
    out = ["# The signer's page and records", "",
           "Generated by `host/regmap.py`, the one definition. Offsets are into the page.", "",
           "## The page", "", "| Offset | Name | Words | Access | Contents |", "|---|---|---|---|---|"]
    access = {"r": "read", "rw": "read/write", "w": "write"}
    for name, offset, words, acc, test, what in REGS:
        out.append("| 0x%02X | %s | %d | %s%s | %s |" % (offset, name, words, access[acc],
                                                        ", test builds only" if test else "", what))
    out += ["", "A write to a word that is read-only or not there is answered with a bus error; a read of a",
            "word that is not there gives 0. The public key, the tree and the seed are read out of the",
            "signer's key memory, which is busy while the device works: a read of them then is answered",
            "with a bus error and is to be made again.", "",
            "## A request", "", "| Offset | Bytes | Field |", "|---|---|---|"]
    at = 0
    for name, n in REQUEST:
        out.append("| %d | %d | %s |" % (at, n, name))
        at += n
    out += ["", "`flags` bit 0: sign stateless. `tag` is the host's, low byte first. `crc8` is CRC-8 (polynomial",
            "0x07, high bit first, started at 0x%02X) over the bytes before it." % CRC_REQUEST, "",
            "## A response", "", "| Offset | Bytes | Field |", "|---|---|---|"]
    at = 0
    for name, n in RESPONSE_HEAD:
        out.append("| %d | %d | %s |" % (at, n, name))
        at += n
    out += ["| %d | length | signature |" % at, "| %d + length | 1 | crc8 |" % at, "",
            "`counter` and `length` low byte first. `crc8` as a request's, started at 0x%02X." % CRC_RESPONSE, "",
            "| Bit of `result` | Name | Meaning |", "|---|---|---|"]
    for bit, name, what in RESULT_BITS:
        out.append("| %d | %s | %s |" % (bit, name, what))
    return "\n".join(out) + "\n"


FILES = (("rtl/signer_regs.vh", header), ("rtl/signer_records.vh", records), ("rtl/signer_results.vh", results),
         ("docs/regmap.md", document))


def main():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    for path, make in FILES:
        full = os.path.join(root, path)
        if "--check" in sys.argv:
            with open(full) as fh:
                if fh.read() != make():
                    sys.exit("%s is not what host/regmap.py writes" % path)
        else:
            with open(full, "w") as fh:
                fh.write(make())


if __name__ == "__main__":
    main()

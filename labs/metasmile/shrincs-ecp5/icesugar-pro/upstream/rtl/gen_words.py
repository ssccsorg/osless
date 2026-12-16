#!/usr/bin/env python3
"""
Writes rtl/sf_words.v: the words of the message of every hash that
reads the message to sign (rtl/msg_hash.v): the few hashes of the
scheme that are not "an address and some values". (Those others are
made into blocks by rtl/msg_former.v.)

    python3 rtl/gen_words.py            # rewrite it
    python3 rtl/gen_words.py --check    # exit 1 if it is not what this would write

The SHA-256 core takes a block as sixteen 32-bit words, one a clock. The
messages the signer hashes are made of fields that do not sit on word
boundaries (a 9-byte leaf position, a 22-byte address), so "word 6 of
block 1 of the HMAC's inner hash" is a few bits of one field, a constant
and a few bits of the next. Writing those 200 slices by hand is asking
for a wrong one; here each message is written down once, as its fields
in order, and the slices follow. Every message has a fixed length, so
the padding and the length are part of the table.

What comes out is checked the hard way: tests/test_rtl.py compares every
block the hardware compresses with the model's.

The key and the message are not in registers either. They sit in a
memory of 32-bit words (MEMORY below: each field at a word of its own),
and where a message has their bytes the table gives, beside the word's
other bits:

    ma   the memory word to read for this message word
    ms   how many bytes this message word is shifted against the memory's
    mb   which of its four bytes are the memory's (first byte on top)

The bytes are those of {the word read for the message word before, the
word read for this one}, taken `ms` bytes up from the bottom, and are
XORed in: the table's word has zeros there, or the HMAC pad. For a
message word with nothing of the memory in it, a word that is not
secret is read (IDLE_WORD): the memory is read every clock whatever the
word, and what it gives is in a register for a clock, so it is not left
to be the key's secret seed, which is at word 0. A field
that does not start on a word boundary of the message therefore costs
nothing but the shift; the generator checks that every such byte is the
one the message wants.
"""
import os
import sys

# The hashes: the numbers must be msg_hash.v's (tests/test_words.py
# compares them).
STEPS = {"T_HI": 1, "T_HO": 2, "T_DI": 3, "T_DO": 4, "T_GRIND_H": 9,
         "T_SHI": 18, "T_SHO": 19, "T_SDI": 20, "T_SDO": 21}

# The fields kept in the key memory: name -> (its first word there, width
# in bits). The numbers must be the RTL's (tests/test_words.py compares
# them). The secret seed is there too, but none of these hashes has it.
MEMORY = {"sk_prf": (4, 128), "pk_seed": (8, 128), "sl_root": (12, 128), "sf_root": (17, 128), "msg": (24, 256),
          # msg_hash.v's own words there: an inner hash's result, then the message digest; the randomizer.
          "dg": (32, 256), "rnd": (40, 128)}

# The memory word read when a message word has nothing of the memory in it: the public seed's first.
IDLE_WORD = MEMORY["pk_seed"][0]

# Inputs of the module: name -> width in bits.
FIELDS = {
    "leafb": 72, "a_grind": 8, "gcount": 16,
}


def field(name, xor=None):
    if name in MEMORY:
        return ("mem", name, MEMORY[name][1], xor)
    return ("field", name, FIELDS[name], xor)


def const(value, bits):
    return ("const", value, bits, None)


def repeat(byte, count):
    return const(int.from_bytes(bytes([byte]) * count, "big"), 8 * count)


# step -> (the message's parts in order, bits already hashed before it (the
# per-key block of a tweaked hash), whether padding and length are added)
MESSAGES = {
    "T_HI": ([field("sk_prf", 0x36), repeat(0xC9, 48), field("pk_seed"), field("leafb"), const(0, 16),
              field("sl_root"), field("msg")], 0, True),
    "T_HO": ([field("sk_prf", 0x5C), repeat(0xA3, 48), field("dg")], 0, True),
    "T_DI": ([field("rnd"), field("pk_seed"), field("sf_root"), field("leafb"), const(0, 16),
              field("sl_root"), field("msg")], 0, True),
    "T_DO": ([field("rnd"), field("pk_seed"), field("dg"), field("leafb")], 0, True),
    "T_GRIND_H": ([field("leafb"), field("a_grind"), field("dg"), const(0, 64), field("gcount")], 512, True),
    # The stateless path's randomizer (HMAC keyed with sk_prf padded with
    # zeros, over pk_seed and the message bound to the stateful root) and digest.
    "T_SHI": ([field("sk_prf", 0x36), repeat(0x36, 48), field("pk_seed"), const(0, 16), field("sf_root"),
               field("msg")], 0, True),
    "T_SHO": ([field("sk_prf", 0x5C), repeat(0x5C, 48), field("dg")], 0, True),
    "T_SDI": ([field("rnd"), field("pk_seed"), field("sl_root"), const(0, 16), field("sf_root"), field("msg")],
              0, True),
    "T_SDO": ([field("rnd"), field("pk_seed"), field("dg"), const(0, 32)], 0, True),
}


def bits_of(parts):
    """The message as a list of single bits: ("field", name, bit index, xor bit), ("const", 0 or 1), or
    ("mem", xor bit, byte of the key memory): a bit of that byte, to be XORed with the bit given."""
    out = []
    for kind, what, width, xor in parts:
        for i in range(width - 1, -1, -1):
            flip = ((xor >> (i % 8)) & 1) if xor is not None else 0
            if kind == "const":
                out.append(("const", (what >> i) & 1))
            elif kind == "mem":
                out.append(("mem", flip, 4 * MEMORY[what][0] + (width - 1 - i) // 8))
            else:
                out.append(("field", what, i, flip))
    return out


def from_memory(words):
    """For each 32-bit word of a message: (ma, ms, mb), see the top of this
    file. Fails if some byte could not come out of the memory that way."""
    wants = []                              # per word: shift, the word to read for it, the word read before it
    for word in words:
        shift = cur = before = None
        mask = 0
        for core in range(4):
            bits = word[8 * core:8 * core + 8]
            if bits[0][0] != "mem":
                assert all(b[0] != "mem" for b in bits)
                continue
            at = bits[0][2]
            assert all(b[0] == "mem" and b[2] == at for b in bits)
            mask |= 8 >> core
            # This byte of the message word is byte (4 + core - shift) of {before, cur}.
            for s in range(4):
                if core - s == at % 4:
                    want = (s, at // 4, None)
                elif 4 + core - s == at % 4:
                    want = (s, None, at // 4)
                else:
                    continue
                assert shift in (None, want[0])
                shift = want[0]
                if want[1] is not None:
                    assert cur in (None, want[1])
                    cur = want[1]
                else:
                    assert before in (None, want[2])
                    before = want[2]
        assert shift != 1                   # msg_hash.v does the shifts the messages have: 0, 2 and 3
        wants.append([shift or 0, cur, before, mask])
    for n, (shift, cur, before, mask) in enumerate(wants):
        if before is not None:              # the word before must have read it
            assert n > 0 and wants[n - 1][1] in (None, before)
            wants[n - 1][1] = before
    return [(cur, shift, mask) for shift, cur, before, mask in wants]


def padded(step):
    parts, before, pad = MESSAGES[step]
    bits = bits_of(parts)
    if pad:
        length = before + len(bits)
        bits.append(("const", 1))
        while (len(bits) + 64) % 512:
            bits.append(("const", 0))
        bits += [("const", (length >> i) & 1) for i in range(63, -1, -1)]
    assert len(bits) % 32 == 0, step
    return bits


def expression(word):
    """32 bits as a Verilog concatenation of constant slices."""
    runs, i = [], 0
    while i < 32:
        b = word[i]
        j = i + 1
        if b[0] in ("const", "mem"):          # what comes from the memory is XORed in: here, its XOR bit
            value = b[1]
            while j < 32 and word[j][0] in ("const", "mem"):
                value = (value << 1) | word[j][1]
                j += 1
            runs.append("%d'h%x" % (j - i, value))
        else:
            _, name, top, flip = b
            mask = flip
            while j < 32 and word[j][0] == "field" and word[j][1] == name and word[j][2] == top - (j - i):
                mask = (mask << 1) | word[j][3]
                j += 1
            low = top - (j - i) + 1
            if FIELDS[name] == j - i and low == 0:
                text = name
            elif top == low:
                text = "%s[%d]" % (name, top)
            else:
                text = "%s[%d:%d]" % (name, top, low)
            runs.append("(%s ^ %d'h%x)" % (text, j - i, mask) if mask else text)
        i = j
    return runs[0] if len(runs) == 1 else "{" + ", ".join(runs) + "}"


def generate(name="sf_words", steps=None):
    steps = {k: v for k, v in STEPS.items() if steps is None or k in steps}
    used = [f for f in FIELDS if any(p[0] == "field" and p[1] == f for st in steps for p in MESSAGES[st][0])]
    lines = [
        "// %s.v -- GENERATED by rtl/gen_words.py: do not edit; change the generator." % name,
        "//",
        "// Word `wi` of block `blk` of the message of the hash that step `step` is",
        "// (the steps' numbers are msg_hash.v's): the fields in their places, the",
        "// padding and the length. Zero where there is nothing.",
        "module %s (" % name,
        "    input  wire [4:0]   step,",
        "    input  wire [3:0]   blk,",
        "    input  wire [3:0]   wi,",
    ]
    for fname in used:
        lines.append("    input  wire %-9s %s," % ("[%d:0]" % (FIELDS[fname] - 1), fname))
    memory = any(p[0] == "mem" for st in steps for p in MESSAGES[st][0])
    if memory:
        lines += ["    output reg  [5:0]   ma,", "    output reg  [1:0]   ms,", "    output reg  [3:0]   mb,"]
    lines += ["    output reg  [31:0]  w", ");", "    always @* begin"]
    if memory:
        lines += ["        ma = 6'd%d;" % IDLE_WORD, "        ms = 2'd0;", "        mb = 4'd0;"]
    lines.append("        case ({step, blk, wi})")
    blocks = {}
    for step, code in steps.items():
        bits = padded(step)
        blocks[step] = (len(bits) + 511) // 512
        words = [bits[32 * n:32 * n + 32] for n in range(len(bits) // 32)]
        reads = from_memory(words)
        for n, word in enumerate(words):
            ma, ms, mb = reads[n]
            where = "            {5'd%d, 4'd%d, 4'd%d}: " % (code, n // 16, n % 16)
            if ma is not None or mb:      # (bytes of the word read before may still be to come: then nothing new is wanted)
                lines.append(where + "begin w = %s; ma = 6'd%d; ms = 2'd%d; mb = 4'h%x; end"
                             % (expression(word), IDLE_WORD if ma is None else ma, ms, mb))
            elif not all(b == ("const", 0) for b in word):
                lines.append(where + "w = %s;" % expression(word))
    lines += ["            default: w = 32'd0;", "        endcase", "    end", "endmodule", ""]
    return "\n".join(lines), blocks


FILES = (("sf_words", None),)


def main():
    for name, steps in FILES:
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), name + ".v")
        text, _ = generate(name, steps)
        if "--check" in sys.argv:
            with open(path) as fh:
                if fh.read() != text:
                    sys.exit("rtl/%s.v is not what rtl/gen_words.py writes" % name)
        else:
            with open(path, "w") as fh:
                fh.write(text)


if __name__ == "__main__":
    main()

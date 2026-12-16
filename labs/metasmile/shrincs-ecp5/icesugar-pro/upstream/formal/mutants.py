#!/usr/bin/env python3
"""Broken copies of rtl/store.v for the proof to fail on.

    mutants.py <directory>

writes one store_<name>.v per entry below into the directory (the
repository's build/formal/mutants, from formal/run.sh). Each is the store
with one piece of text replaced; the text must be found exactly once, so
that a change to the store that moves it is noticed. Those marked "repo"
are breaks tests/mutate_rtl.py also makes (there with a term in `rst`
that keeps the lint quiet; it is false where it stands, as here).
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# (name, what is broken, text to find exactly once, replacement)
MUTANTS = [
    ("oneslot", "only one slot is written (repo)",
     "if (!second) begin               // now the other slot", "if (!second && rst) begin"),
    ("aheadfirst", "the slot that holds the counter is written first (repo)",
     "which  <= !h0_less;              // the slot that is behind goes first", "which  <= h0_less ^ !rst ^ 1'b1;"),
    ("noreadback", "what was written is not read back (repo)",
     "if (nv_fail || nv_rdata != sh[135:128]) begin", "if (nv_fail || (nv_rdata != sh[135:128] && rst)) begin"),
    ("smaller", "the smaller counter of the two slots is taken (repo)",
     "wire [63:0] best_c  = (v1 && (!v0 || c1 > c0)) ? c1 : c0;",
     "wire [63:0] best_c  = (v1 && (!v0 || c1 < c0)) ? c1 : c0;"),
    ("noadvance", "the record written holds the counter handed out, not the next",
     "rec    <= {SLOT_MAGIC, key_id, best_c + 64'd1, 32'd0};\n"
     "                        sh     <= {SLOT_MAGIC, key_id, best_c + 64'd1, 32'd0};",
     "rec    <= {SLOT_MAGIC, key_id, best_c, 32'd0};\n"
     "                        sh     <= {SLOT_MAGIC, key_id, best_c, 32'd0};"),
    ("offbyone", "the counter handed out is the one just stored, not the one before",
     "counter <= best;             // the one to sign with", "counter <= best + 64'd1;"),
    ("neither", "a reservation is allowed when neither slot checks out",
     "end else if (cmd == C_RESERVE && key_ok && (v0 || v1) && in_range) begin",
     "end else if (cmd == C_RESERVE && key_ok && in_range) begin"),
    ("early", "the counter is handed out before the second slot is written (repo)",
     "second <= 1'b1;\n                                which  <= !which;\n                                st     <= S_SW;",
     "second <= 1'b1;\n                                which  <= !which;\n"
     "                                st     <= rst ? S_SW : S_DONE;"),
]


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(ROOT, "rtl", "store.v")) as fh:
        text = fh.read()
    for name, what, old, new in MUTANTS:
        if text.count(old) != 1:
            sys.exit(f"STALE {name}: text not found exactly once in rtl/store.v")
        with open(os.path.join(out, f"store_{name}.v"), "w") as fh:
            fh.write(f"// BROKEN ON PURPOSE: {what}\n" + text.replace(old, new))
    print(f"{len(MUTANTS)} broken stores in {out}")


if __name__ == "__main__":
    main()

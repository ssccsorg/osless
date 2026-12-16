# Notes for AI tools and contributors

A hardware signer for SHRINCS, the hash-based signature scheme proposed
for Bitcoin, as an FPGA circuit: SHA-256 cores and state machines, no
processor and no firmware. It is a proof of concept. Read these first:

- `README.md`: what it is, what was measured, and its limits.
- `rtl/README.md`: the scheme, then the circuit box by box.
- `docs/limits.md`: everything it does not do or prove.

## The one rule that matters most

A one-time leaf signs once. Everything that touches the state counter
(the model, the RTL, the host scripts, the tests) keeps to this:

- the counter is advanced in storage and read back before a signature
  leaves the device;
- it never decreases, is never restored from a backup and is never
  exported;
- signing is never concurrent;
- if the counter is in doubt, or the key is used up, the stateful path
  is refused.

Do not write a test or a debug feature that would let a counter go
backwards on a key that has signed anything. Test keys are thrown
away, not rewound. The record path signs and does nothing else: do not
add a request that changes what key the device holds.

## Build and test

    ./quick.sh            # the short loop: seconds
    ./run_tests.sh        # everything in simulation: ten to fifteen minutes
    ./run_mutations.sh    # every deliberate fault: about an hour and a half
    formal/run.sh proof   # the counter's proof: about four minutes
    ./shrincs-wallet sim  # the owner's tool on the simulated card

They need Python 3.11 or later and Verilator 5 (`VERILATOR` names the
binary); the proof needs SymbiYosys with yosys, bitwuzla and yices. A
missing tool fails the run. It does not skip.

A change is done when `./run_tests.sh` passes, and:

- **A new check is shown to fail when the thing it checks is broken.**
  For RTL that means an entry in `tests/mutate_rtl.py`. A fault that no
  test notices is a hole in the tests, a guard that cannot fire (say so
  at the head of the list and take the entry out), or one fact read in
  two places (read it once).
- **One signature is not a test of a path.** Which nodes a signature
  has, and when each arrives, differs with every message and with the
  number of cores. Sign several, at several core counts.
- A change to `rtl/store.v` reruns the proof.

## What is the oracle, and what is generated

- `ref/shrincs-bip/` is the draft's reference code, copied byte for
  byte. Never edit it. A signature "works" when the reference verifier
  accepts it and it equals the reference signer's bytes.
- `model/` is the circuit's work written down in Python, every hash
  counted. The RTL does exactly the model's hashes, every one and no
  other. Nothing that comes out may depend on the number of cores.
- Generated files are changed through their generator, never by hand:
  `host/regmap.py` writes `rtl/signer_regs.vh`, `rtl/signer_records.vh`,
  `rtl/signer_results.vh` and `docs/regmap.md`; `rtl/gen_words.py`
  writes `rtl/sf_words.v`; `docs/diagrams.py` draws `docs/img/`. Tests
  fail if a file is not its generator's.

## RTL

- Plain Verilog-2001 in `rtl/` (SystemVerilog only in `sim/` and
  `formal/`). `verilator --lint-only -Wall` is clean with no waivers,
  except for the register bridge brought in under `rtl/regio/`.
- Code for one FPGA family is not in `rtl/`: the ring oscillators are
  in `fpga/common/`, and simulations use a stand-in.
- Memories: one write statement and one registered read statement.
  Never rely on a memory's initial contents; testbenches fill every
  memory with something other than zeros before they start.
- The key and the message are read from the key memory a word a clock.
  Do not add a wide register for something a hash only reads.
- The signing circuit is boxes and streams, and each box does one
  thing of the scheme (`rtl/README.md` names them). `signer.v` is
  wiring only. A change that makes one box do another's thing is a
  boundary to move back, not a shortcut.
- A signature is reported as made only after it has been folded up to
  the key's root, and a new key is checked the same way before it is
  kept. Do not move or weaken either check.
- Nothing on the way out is dropped: a signature made with a one-time
  leaf cannot be made again.

## Boards

- `fpga/<board>/interface.py` is the source of truth for the pins and
  clocks. A build is trusted only if `fpga/gates.sh` passes.
- `trion_t20` has no board behind it. Its figures are build results,
  never "runs on".
- Outside a test build (`TEST=1`) there is no wipe and no seed from the
  host. A test image says that it is one.
- A key's seed is never written to a file, a log or a commit.

## Claims

- Report only what was measured, with its configuration. Times are the
  device's own clock counts at the clock of the build; time over the
  serial line is said to be that.
- The seed source is eight ring oscillators and one check. It is not a
  qualified source of randomness: do not describe its output as random
  or as having entropy as if that had been measured.
- The proof is of the counter store alone, under the assumptions in
  `formal/README.md`. Do not write "proved" of anything else.

# A SHRINCS hardware wallet in 10,000 lookup tables

SHRINCS is the hash-based, post-quantum signature scheme proposed for
Bitcoin ([BIP pull request 2407](https://github.com/bitcoin/bips/pull/2407)).
This is the inside of a hardware wallet for it, built as a digital
logic circuit on an FPGA and not as a program on a processor: it makes
its own key, keeps it, counts its one-time signatures in non-volatile
memory, and signs.

> **Related repositories.**
> [shrincs-counter](https://git.nodelabs.ca/experimental/shrincs-counter):
> the state counter of a SHRINCS signer as a small circuit of its own,
> with a proof that no counter is given twice, and the article about
> it.
> [shrincs-fpga](https://git.nodelabs.ca/experimental/shrincs-fpga):
> SHRINCS signature verification on an FPGA.

| | Hardware wallets on sale, in software | This circuit, as the computer sees it |
|---|---|---|
| A new receive address (a key is made) | tens of seconds | **0.24 s** |
| A payment signed (a small, stateful signature) | 22 to 42 s | **0.01 to 0.05 s** |
| A large, stateless signature (the kind a restored wallet must use) | 43 to 95 s | **0.21 s** |

The right-hand column is timed at the computer, from the command being
sent to the key or the signature being in hand, serial line and all.
Inside the device the same three take 0.21 s, 0.003 s and 0.17 s. A
key's small signatures grow from its first to its last, and the serial
line carries them: 0.01 s for the first, 0.05 s for the 256th.

The whole device, with four SHA-256 cores side by side, is about 10,000
lookup tables, the basic unit of an FPGA: a few percent of the chip it
runs on here. The same circuit, unchanged, places and routes on an FPGA
of the $5 class (about $11 from distributors' lists in small
quantities, about $5 by the tray by distributor quote): it takes 72 to
74 % of the logic elements of an Efinix Trion T20 and meets timing
there at 75 MHz.

**It is a proof of concept. Do not put money behind it.** What it
leaves out is under [Limits](#limits).

## What using SHRINCS is like

A wallet that signs with hashes lives differently from one that signs
with elliptic curves, in three ways. Each comes down to how fast the
device can hash.

**Every receive address is a key the device has to make.** Today a
hardware wallet hands the computer one master public key, and the
computer works out as many addresses from it as it likes. Hash-based
keys have no such arithmetic. A public key is the top of a tree of
hashes over secrets, and only the device holding the secrets can
compute the next one. All the keys can still come from one seed, so one
backup covers them; but every address costs the device a key
generation, some 430 thousand hashes, and here a check of the new key
on top of that. The other choice is to receive always to the same
address, which gives up the privacy fresh addresses exist for, and
makes each signature from that key a little larger than the last. On
the hardware wallets measured a key takes tens of seconds, so the
twenty addresses a wallet usually prepares ahead come to about ten
minutes. Here they come to five seconds.

**Every payment moves a counter.** A small signature uses a one-time
key, and the wallet must never use the same one twice. That is a
question of safety before speed, and it is the second thing a circuit
is good for, below. The signature itself is 3 ms in the device, nearly
all of it spent making the counter durable first.

**A restored wallet signs the long way.** A wallet restored from its
backup no longer knows where its counters stood, so it may not use the
small signatures at all: every coin has to be spent with a large,
stateless one, 5,777 bytes and 1.7 million hashes each. Moving a
hundred coins after a restore takes one to two and a half hours of
signing on the wallets measured. This circuit makes such a signature
in 0.21 s: a hundred in 21 seconds. (That is its rate. This proof of
concept does not take a key back in, so no restore onto it was done.)

## Why a circuit

The device is an FPGA, and an FPGA is not a small computer. Nothing
here fetches instructions or runs a program. An FPGA is a chip of logic
gates whose wiring is set when it is switched on; once set, it *is* a
circuit, as fixed as a chip manufactured for the one purpose. Much the
same description is what a chip factory would be sent.

Three things make a circuit the right place for this job.

### 1. Hashing is what circuits do best

Signing with SHRINCS is nothing but SHA-256, over and over in a fixed
order: 426 thousand times to make a key, 1.7 million for a stateless
signature. SHA-256 is additions, rotations and a few logic functions on
32-bit words, which is to say wires and adders, and a core does one
round every clock. There is no multiplier in the design and no
big-number arithmetic, the things that make an elliptic-curve signer
large and delicate. Around the cores sit a handful of small boxes that
decide which hash comes next. That is the signer.

![the signing circuit](docs/img/top.svg)

A circuit can simply have more cores, because the leaves of a tree do
not depend on one another. The four here (as many as the one stream
that feeds them keeps busy) do ten million hashes a second, where the
wallets Blockstream measured manage roughly 18,000 to 40,000 in
software.

A small signature is a tenth of a millisecond of hashing, because the
key's tree is computed once at power-up (13 ms) and kept. A software
wallet could keep its tree as well; what is the circuit's own is the
rate of hashing, several hundred times a wallet's. The signature's
3 ms is nearly all the memory chip: the counter is
stored, twice, and read back before the hashing starts.

### 2. The counter lives in the circuit

Each small signature uses a one-time key chosen by a counter, and **a
counter used twice lets anybody forge**. A software wallet has to keep
that number right through crashes, power cuts and every bug in
everything else on its processor.

Here the counter is kept by the same circuit that signs, in a
ferroelectric memory chip beside the FPGA, wired to the circuit's own
pins: no driver and no firmware stand between them. (On this card the
chip's wires also reach the USB bridge, which a board made for signing
would not allow: see Limits.)

- **The counter moves first.** To sign, the circuit writes the next
  number to two checksummed copies in the memory, reads each back, and
  only then starts the signer with the number it has just retired.
- **It never goes back.** No command lowers the counter, exports it or
  sets it. The device gives the computer no way to touch it.
- **In doubt, no small signature.** If neither copy passes its check
  the device does not guess. It signs the stateless way instead.
- **Nothing leaves unchecked.** Every signature is folded back up to
  the key's root inside the circuit, and sent only if it arrives there.
  A new key is tried the same way before the device keeps it.

That order is what makes a power cut harmless. If the power fails at
any moment, either the counter had not moved and no signature was
given out, or it had moved and that number is never used again. The
worst a power cut does is waste one of the key's 256 small signatures.
(This is shown in simulation, at every byte of every write, and by the
proof below. On the card the logic has been stopped dead in mid-
signature; the power itself has not yet been pulled.)

### 3. You can check all of it

The fair objection to signing hardware is that a signature is the best
place to hide an attack: a dishonest signer leaks its key inside values
that look random, and passes every test.

**Here a signature has no hiding place.** Nothing is random at signing
time. A signature is a function of the key, the message and the
counter, so there is one right answer, and the draft's reference code
computes it on any computer. The device's bytes must equal it exactly.

**The circuit is its source, and the source is short.** The signing
circuit is about 2,000 lines of Verilog and the whole device about
7,500, with no firmware beside it and no operating system under it. You
can read it, build it, and load the result yourself. Open-source
software still runs on a processor and a system that are not its own;
here the published text is the whole machine.

**A curiosity: the counter rule has been proved.** A circuit has a
fixed, finite set of states, so a tool called a model checker can
reason about every one of them (here SymbiYosys, which is open source,
with the solvers Bitwuzla and Yices). It was asked one question about the
part that keeps the counter: can it ever hand out the same number
twice, whatever the power does and whether the memory stalls, fails or
tears a write in half? After four minutes it answered that it cannot.
Asked the same about copies broken on purpose, it answered with the exact sequence of events that
makes a number come out twice. Software for a wallet is rarely checked
this way; a small circuit can be. What the proof assumes is under
Limits; it is in `formal/`.

**And it has been tested hard.** Keys and signatures of both kinds are
compared byte for byte with the draft's reference code, in simulation
and on the card. The counter's memory is cut off at every byte of every
write, and no counter comes out twice. On a card, an earlier version of
the device was stopped dead inside a signature 150 times: the counter
was found either unspent or spent, never lower, and no number came out
twice. Single faults are put into the circuit on purpose to show that
the tests notice them: 608 single changes, 424 of them in the signing
circuit, and every one is caught. The first run of that list, 610
then, missed four. Two were faults in guards that cannot fire, and
were taken out. The other two showed a verdict the device read in two
places (now one) and a fault that only another test's count had been
catching (it has a test of its own now).

## How small

| | On the card (Efinix Ti375, 200 MHz): measured | On an Efinix Trion T20 (75 MHz): built, never run |
|---|---|---|
| Size, with four SHA-256 cores | 10,314 lookup tables, 4,569 flip-flops | 72 to 74 % of the device |
| Timing | met on four placements of four | met on eleven builds of eleven |
| Making a key and checking it | 0.21 s | 0.56 s |
| A stateful signature, the hashing alone | 0.05 to 0.36 ms | 0.15 to 0.97 ms |
| The same with its counter stored first | 3.1 to 3.4 ms | |
| A stateless signature | 0.17 s | 0.45 s |

The card is a [Blitz card](https://nodelabs.ca/blitz), originally built
to verify Schnorr signatures on secp256k1, which is much heavier work.
It is far more FPGA than a signer needs, which is the point of the
right-hand column: the circuit as built, with nothing taken out, placed
and routed for a small FPGA. That column's times are the card's clock
counts divided by 75 MHz; nothing has run on a T20. A signer needs an
FPGA of that kind, a memory chip of a few kilobits and a USB
connection.

The same circuit has also run a key's whole life on Efinix's Ti375
development kit, every byte the reference's (four cores at 208 MHz: a
key in 0.20 s, a stateless signature in 0.16 s). The kit is the board
a reader can buy, and `fpga/devkit/program.sh` loads it. It has no
memory chip, so there the key and its counter are in block RAM and are
gone when the power is. The card's own loader is not in this
repository yet.

## Using it

    $ ./shrincs-wallet init
    the device made a key in 209 ms
    237 ms from the command to the answer, as this computer saw it
    public key: b01c8a1e29365f2b6239dcf4c6c0ce0b...
    one-time signatures: 256, 0 used, 256 left
    the key's tree was prepared in 13 ms

    $ ./shrincs-wallet sign payment.txt
    signature 1 of the key: 548 bytes, made in 0.07 ms (3.10 ms with the counter advanced in memory first)
    the reference verifier accepts it
    written to payment.txt.sig
    255 one-time signatures left
    12.1 ms from the command to the signature in hand, as this computer saw it (the serial line included)

    $ ./shrincs-wallet sign --stateless payment.txt -o payment.big.sig
    stateless signature: 5777 bytes, made in 168 ms; it used up none of the key's one-time signatures
    220.1 ms from the command to the signature in hand, as this computer saw it (the serial line included)

    $ ./shrincs-wallet verify payment.txt payment.txt.sig        # asks the device for its public key
    ACCEPTED: a signature of 548 bytes by b01c8a1e29365f2b6239dcf4c6c0ce0b...

A real session on the card, shortened, with an image built for the
bench (single runs: the table's times are from the timing runs in
`docs/limits.md`). With `init --export` the key's backup is shown
once, and `./shrincs-wallet recover payment.txt` then signs from it
with no device at all.

- **The device makes its own key, once, and keeps it for good.** The
  seed comes from eight ring oscillators in the FPGA's fabric: loops of
  inverters whose timing wanders with the heat in their transistors,
  sampled by a clock that knows nothing of them. No key or seed goes in
  from outside, and nothing destroys the key or makes a second one.
  (An image built for the bench can do both, and says that it is one.)
  The seed source is an experiment (see Limits).
- **A key has 256 small signatures** and, when they are gone or
  whenever asked, as many stateless ones as anyone will need.
- **The backup is the seed, handed over once.** Asked for when the key
  is made, it can be read until the first signature and never again. A
  key recovered from it signs stateless only, in software, because a
  copy outside the device does not know where the counter stands. Its
  signature is the very one the device would have made, byte for byte.
- **`verify` needs no device** when it is given the public key
  (`--pubkey`): it is the draft's reference verifier. `recover` needs
  none either, and `./shrincs-wallet sim` runs a whole session, key
  and signatures, on the card's image in simulation.
  [docs/using.md](docs/using.md) has both to try with no board at all.

The commands in full: [docs/using.md](docs/using.md).

## Building and checking it yourself

    ./quick.sh          # a key, signatures of both kinds, against the reference: half a minute
    ./shrincs-wallet sim  # the wallet tool against the simulated card: a key, both signatures, no board; a minute and a half
    ./run_tests.sh      # everything in simulation: ten to fifteen minutes
    formal/run.sh proof # the counter's proof: about four minutes

Those need Python 3.11 and Verilator 5, and the proof SymbiYosys with
yosys, bitwuzla and yices. Building an image for a board needs Efinix's Efinity:
`CORES=4 BAUD=2000000 fpga/build.sh blitz_v04 200`, or `devkit 200`, or
`trion_t20 75`.

How SHRINCS works and how the circuit signs it, box by box and with
pictures: [rtl/README.md](rtl/README.md).

## What is in the repository

| | |
|---|---|
| `rtl/` | the circuit, in Verilog. [rtl/README.md](rtl/README.md) is the walkthrough: the scheme, then the circuit box by box |
| `sim/`, `tests/` | Verilator testbenches and the tests that drive them; `tests/mutate_rtl.py` is the list of deliberate faults |
| `model/` | the circuit's work written down in Python, hash for hash |
| `ref/` | the draft's reference code, unchanged: what every key and signature is compared with |
| `formal/` | the proof of the counter rule |
| `host/`, `shrincs-wallet` | the command line and the Python behind it |
| `fpga/` | the builds: the card, the development kit, the small FPGA |
| `docs/` | using it, the limits in full, the register map |
| `AGENTS.md` | notes for AI tools and contributors: the rules a change has to keep |

## Limits

A proof of concept, and not a wallet to put money behind.

- **One key at a time.** A wallet needs a key and a counter for every
  address, all from one seed. This device holds one key; the figures
  for many addresses are one key made many times.
- **No screen, no button.** Nothing shows you what you are signing. A
  computer that has been taken over can spend the card's signatures.
  Through the device's commands it cannot make it use a counter twice;
  through the memory chip's own wires, on this card, it could (below).
- **The seed source is not a qualified source of randomness.** Eight
  ring oscillators, one check that they are running, no estimate of
  how unpredictable they are. Four thousand seeds from one card show
  nothing obviously wrong: none repeats and no bit is stuck or leans.
  Testing can show a generator is bad; no amount of testing shows one
  is good.
- **The backup passes through the computer,** because there is no
  screen to show it on.
- **On this card the memory chip is also wired to the USB bridge,** so
  the computer could read the key or put an old counter back. A device
  for real use needs a memory only the FPGA reaches, storage that
  cannot be rolled back, and images it can authenticate.
- **No real power cut has been tried on the card.** The 150 stops
  froze the logic with the memory chip still powered, and were made
  before the signing circuit was rebuilt; the part that keeps the
  counter is the same.
- **A key made inside cannot be checked from outside** unless its
  backup was taken: only with the seed can anyone compute what its
  signatures should be. Without it you rely on the image being the
  circuit that was tested.
- **The key lies unencrypted,** in the memory chip and, while the
  device runs, in the circuit's own memories. Nothing defends against
  reading either out.
- **The chip and the vendor's tools are not open.** The design is; what
  turns it into silicon is not.
- **No defence against side channels or fault injection,** and no
  outside review.
- **Nothing times out.** If a hash's answer were ever lost inside the
  device, the operation would not end: no signature leaves, and the
  device is busy until it is reset.
- **The proof is of the counter store alone:** for one key, with none
  installed or destroyed along the way, and a memory that reads back
  what it holds. The memory's wiring, the memory chip and the signer
  are outside it, and testing has twice found faults there, both fixed.
- **The times are one card's,** with four SHA-256 cores at 200 MHz and
  a 2 Mbaud serial line. Energy has not been measured on this version.
- **The small FPGA is a build, not a run.**
- **SHRINCS is a draft.** It was submitted as a BIP on 10 December
  2026 (<https://github.com/bitcoin/bips/pull/2407>). The reference
  code kept here is the working group's of five days earlier; the pull
  request's gives the same bytes for every key and signature tried (462
  comparisons). No network accepts these signatures; the device signs
  32 bytes and does not speak Bitcoin.
- **The wallets' figures are Blockstream's,** for variants close to the
  draft's; their stateful figure recomputes the key's tree every time,
  and their hash rate is our arithmetic from their times.

Each of these at length: [docs/limits.md](docs/limits.md).

## More

- [rtl/README.md](rtl/README.md): the scheme and the circuit together.
- [docs/using.md](docs/using.md) and [docs/limits.md](docs/limits.md):
  the long forms of the two sections above.
- [docs/regmap.md](docs/regmap.md): the device's registers and
  records.
- The draft: <https://github.com/SHRINCS/shrincs-bip>, pinned at commit
  `49474ed4784ce7652a8ffb58fc521755aa753aab`; its reference code is
  kept here unchanged under `ref/`.
- Blockstream, "Are hardware wallets ready to produce post-quantum
  signatures?", August 2026:
  <https://blog.blockstream.com/hardware-wallets-post-quantum-signatures/>
- The verifier, the other half of this in the same kind of hardware:
  <https://git.nodelabs.ca/experimental/shrincs-fpga>

MIT licence: see `LICENSE`.

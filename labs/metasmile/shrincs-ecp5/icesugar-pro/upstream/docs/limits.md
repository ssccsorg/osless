# Limits, in full

This is a proof of concept and not a wallet to put money behind. Each
item below qualifies something said above.

**What is not built**

- **More than one key.** A wallet for use makes a key for every receive
  address, each with a counter of its own (34 bytes in the FRAM, the
  counter stored twice), all derived from one master seed so that one
  backup covers them. This device holds one key at a time, of 256
  signatures. A wallet's keys would have smaller trees, since an
  address signs a few times; that hardly changes what a key costs to
  make, because about 292 thousand of its hashes go into the stateless
  root, which every key has. The five seconds for twenty addresses is
  one 256-signature key made in 0.24 s at the computer, times twenty;
  the wallets' "about ten minutes" is Blockstream's 19 to 40 s for the
  stateful tree of their nearest variant, times twenty, and leaves out
  the stateless part of their key generation. The 21 seconds for a
  hundred coins is one stateless signature, 0.21 s at the computer,
  times a hundred, against their 43 to 95 s each. It is a rate: this
  device takes no key back in, so no restore onto it was carried out,
  and a key recovered from its backup signs in software (about four
  seconds a signature on a desktop computer, with the reference code).

- **A screen and a button.** Nothing shows you what you are signing. A
  computer that has been taken over can have the card sign anything,
  and can use up its 256 small signatures. Through the device's
  commands it cannot make the card use a counter twice; through the
  memory chip's own wires, on this card, it could (see "What depends
  on the board").
- **A backup you can make without trusting the computer.** The seed
  can be had once, when the key is made, and it reaches its owner
  through the computer the card is plugged into, which therefore sees
  it. A device with a screen would show it there instead. In the device
  the seed can be read only if the command that made the key asked for
  it, and then until it has been read, until the first request to sign,
  or until power goes, whichever comes first. Without an export the key
  exists only in the device, and a lost or broken card is a lost key. A
  key recovered from its seed signs stateless only; the device takes no
  key back in.
- **A second key, or a way to destroy the first.** A device makes its
  key once and keeps it. Only an image built for the bench can wipe a
  key or take a seed from outside, and it says that it is one.
- **Anything that speaks Bitcoin.** The device signs 32 bytes. The
  draft is not deployed on any network, and this follows one pinned
  commit of it.

**What is experimental**

- **The seed source.** Eight ring oscillators of different lengths in
  the FPGA's fabric, sampled by the clock and XORed into one bit; 1,024
  samples of that bit are folded into each bit of the 48-byte seed.
  There is one check, that the bit changes at least eight times in
  every 1,024 samples, which catches oscillators that have stopped and
  not ones that are merely predictable. Nothing estimates how much each
  bit is worth and nothing conditions the output. Read out by a bench
  image on the two boards, the bit was one 50.5 % and 50.2 % of the
  time and differed from the sample before it 46.4 % and 50.2 % of the
  time: the oscillators run and are not locked to the clock, which is
  all that says. And 4,000 keys were made on the card, one after
  another, from its own source (`host/seed_check.py`, a bench image):
  no seed and no public key came twice; no bit position of the 384 was
  a one less than 47.8 % or more than 52.3 % of the time, which is the
  spread chance gives 4,000 fair bits; byte values, a bit against its
  neighbour, and the bits differing between any two of the seeds (141
  to 243 over eight million pairs, 192 on average) are what fair bits
  would give. That shows a source that is not obviously broken. It does
  not show one that is good: no test of the output can, and a wallet's
  key is only as good as its randomness. A real device needs a source
  that has been characterised.
- **No outside review of any of it,** and no defence against measuring
  the device's power or radiation while it signs, or against glitching
  it.

**What depends on the board**

- **The memory chip is not private on this card.** Its wires also reach
  the card's USB bridge, so the computer could read the key out of it
  or write an old counter back. The guarantees about the counter are about
  the circuit, and assume the memory is the circuit's own, as it would
  be on a board made for signing. The checksums catch damage, not a
  deliberate rewrite. The key is also stored unencrypted.
- **A real power cut on the card has not been tried.** The nearest
  thing a computer can do has: the FPGA was stopped through its JTAG
  port at a chosen moment after a request to sign, loaded again and
  asked what it holds. This was done before the signing circuit was
  rebuilt and has not been repeated since; the store, which is what it
  tests, is the same. With that image, 150 stops: the device
  came back with its key and a right first read every time, no counter
  appeared twice and none went back, and 305 signatures verified
  (`fpga/blitz_v04/stop_test.py` is the script; it needs the card's own
  loader, which is not in this repository). This is not a power cut: the logic stops, but the memory
  chip keeps its power. Pulling the power itself needs hands at the
  bench and is still to do.
- **What that test found, and that the proof could not have.** Twice,
  an earlier image came back from a stop saying it held no key, with no
  memory failure flagged. The memory chip, stopped in the middle of
  sending a byte and still powered, was holding the data line; the
  reloaded logic's next read went through with garbage and nothing was
  reported. It was never unsafe: every record carries a checksum, so
  the device found its key and counter or neither, and it looks again
  before it would install a key. But it said "no key" when it had one.
  The memory port now waits the chip out before it starts a transfer,
  and the 150 stops above are after that change. The proof of the
  counter assumes a memory that returns what it holds when it answers;
  this was a memory port that, in one situation, did not, and it was
  testing on the card that showed it.

**What the open design does not settle**

- **Below the source.** The vendor's closed tools turn the Verilog into
  the image, and the chip is a manufactured part. Reading this
  repository says nothing about either. The same is true of every
  processor a software wallet runs on; it is still true here.
- **Somebody with the card in their hands.** They can load a different
  image, read the key from the memory chip, or write an old counter
  back into it, which makes the device use a one-time key twice. A
  device for real use needs images it can authenticate, a memory only
  the FPGA can reach, and counter storage that cannot be rolled back,
  which the draft itself asks for. None of that is built. Small FPGAs of
  the card's family offer the first: Efinix's Tz50 data sheet describes
  images encrypted with AES-GCM-256 and authenticated with RSA-4096,
  the key and the hash of the public key held in fuses, and a fuse that
  closes the JTAG port
  (<https://www.efinixinc.com/docs-html/dstz50/topics/titanium-security-feature.html>).
  Whether the Trion T20 offers either is not established here. If it
  does not, the cheapest device here would run an image anyone could
  replace.
- **A key made inside cannot be checked from outside.** The
  byte-for-byte comparisons with the reference are made with a test
  image that takes its seed from the computer, so that the reference
  can make the same key. For a key the device made for itself, nobody
  else can compute what its signatures should be. You rely on the
  release image being the circuit that was tested, and you can make
  sure of that by building both from the same source. An owner who
  asked for the seed when the key was made can make the comparison for
  his own key: with a key made on the card from its own seed, the
  reference gave the same public key from the seed shown, and the same
  stateless signature.
- **The device's own check of a signature is of the fold, not of the
  bytes sent.** Before a signature leaves, the circuit folds it up to
  the key's root. The bytes that go out are read from memory a second
  time, and a fault in that second read would pass the device's check.
  Only comparing the bytes with the reference's, as the tests do for
  every signature, sees it.
- **Whether a key was made from good randomness** cannot be seen from
  one key. That rests on the generator and on reading the circuit
  around it.
- **Nothing times out.** Every box in the device waits for the answer
  it asked for. If an answer from the hash engine were ever lost, the
  operation in hand would not end: no signature leaves, and the device
  is busy until it is reset. A device that hangs says nothing wrong,
  which is why it was left so; a product would want a watchdog. The
  card has one, and this image holds it off.

**What the proof covers**

`formal/` holds it; `formal/run.sh proof` runs it in about four minutes
(SymbiYosys, induction, thirteen runs each resting on the ones before).

- **Proved:** every counter the store reports as reserved is strictly
  greater than every counter it reported before. For runs of any
  length; from any contents of the memory and of the store's own
  registers; with a reset at any clock, any number of times; with the
  memory answering after any delay or never, failing when it likes, and
  leaving anything in a byte while a write to it is being asked for.
- **Assumed:** one key, with no key installed or destroyed (those
  commands are never given, and the proof shows the store never writes
  the key's record otherwise); a memory that, when it answers a read
  without reporting failure, returns the byte it holds; a write that
  touches only the byte addressed; at rest, at most one of the two
  counter copies damaged between two reservations.
- **Not covered:** the I2C port and the FRAM chip; installing a key;
  what the rest of the device does with the counter, and the signer;
  anyone who can rewrite the memory; and anything beyond "counters only
  go up", such as that none is skipped or that a reservation ever
  succeeds.
- **Twice, testing found something in what the proof leaves out.** The
  memory port that read garbage after a stop, above. And in installing
  a key: with the power cut at each of 85 moments while a new key is
  being stored, one of them left the device holding the key with no
  counter. That was safe (no counter, no stateful signature), but a
  device that makes its key once would then have signed the long way
  for good. The store now writes the key's record so that it does not
  count as a key until the counters are in place, and a cut at any byte
  leaves either no key or the whole key at counter zero. The proof was run again on the changed store
  and passes; it says nothing about the change, since it assumes no key
  is installed.
- **How far the proof itself was tested:** five broken stores that
  break the property are each stopped by it, and for three of them the
  checker produced the events from power-up to a counter handed out
  twice. One scenario asked for as a sanity check, a reset in the
  middle of a reservation's writes followed by a good reservation, was
  never reached by the search, which ran out of time and memory; that
  is a search unfinished, not a result.

**About the figures**

- **The small FPGA is a build, not a run.** The T20 figures are the
  place-and-route result for the device as built, four cores, register
  interface and seed source included: 72 to 74 % of the device's 19,728
  logic elements (14,106 to 14,544 over five syntheses of the same circuit)
  and 138 of its 204 memory blocks. Timing at 75 MHz was met on all eleven
  builds made, in the 256-ball package and the 144-pin one (limits 76.6
  to 81.7 MHz). Its times are the card's
  clock counts divided by 75 MHz. There is no T20 board behind any of
  it, its pins are placeholders, and the builds use the faster of the
  speed grades the part is sold in.
- **The times at the computer are one card's.** Four SHA-256 cores,
  200 MHz, the counter in FRAM over a 375 kHz bus, a 2 Mbaud serial
  line behind a register bridge that carries requests and signatures
  as records, the USB bridge set to hand bytes on at once. A key from
  the device's own seed: 237 ms, of which 209 ms is in the device
  (about 40 ms making the key and the rest checking it with a stateless
  signature before it is kept). A stateful signature: 3.1 to 3.4 ms in
  the device whatever its size; at the computer 12 ms for the first of
  a key (548 bytes), 26 ms for the median, 45 ms for the last (4,619
  bytes). A stateless signature: 168 ms in the device, 211 ms at the
  computer.
- **The wallets' figures are Blockstream's,** from four devices in
  August 2026. Their stateful variant is not exactly the draft's, so
  the comparison is of kind. Their hash rate is our arithmetic: their
  stateless time divided into the draft's count of hashes.
- **Their 22 to 42 seconds is with nothing kept.** A software wallet
  that kept the key's tree would make a stateful signature in tens of
  milliseconds at their hash rate (our arithmetic again). The circuit's
  advantage on that row is about a hundredfold on the hashing alone, as
  on the others, and five to fifteen times inside the device once the
  3 ms of storing the counter are counted (a software wallet has to
  store its counter too, and that is in neither figure). It is not the
  thousandfold the table might suggest. Timed at the computer over this
  card's serial line, 12 to 45 ms, it would be about level with such a
  wallet's hashing alone.
- **Energy has not been measured on this version.** The card's power
  monitor shares a bus with the memory chip, and most of what it reads
  is the idle power of a large FPGA and its board, which says nothing
  about a small one.

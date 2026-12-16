# SHRINCS, and the circuit that signs it

This article teaches two things at once: how the SHRINCS signature
scheme works, and how the circuit in this directory signs with it. It
assumes you know what a hash and a signature are; no curve appears.
The circuit has eight boxes, one for each idea of the scheme, and they
pass 16-byte values to each other. Here is the map; it is explained in
Part 2, and until then it is only there to tell you where each idea of
Part 1 will end up.

![the signing circuit](../docs/img/top.svg)

How to read it:

1. [Part 1, the scheme](#part-1-the-scheme), has no hardware in it.
   Read it once, through. Each section ends by naming the box it
   becomes.
2. [Part 2, the circuit](#part-2-the-circuit), follows the data through
   the boxes for each of the circuit's four jobs: make a key, prepare,
   sign stateful, sign stateless. Read it with the pictures open.
3. [Part 3](#part-3-inside-the-boxes) opens each box.
4. [Part 4](#part-4-what-it-costs) counts what it costs.

The scheme is the draft BIP "SHRINCS" (vendored in this repository
under `ref/shrincs-bip/`); where this text uses a plain word for
something the draft names, the draft's name is given once in brackets.
Every number here is either arithmetic you can check or a measurement
that says what was measured.

**Words used throughout.**

- A **hash** is SHA-256. SHA-256 works in blocks of 64 bytes; one block
  through its inner function is a **compression**, and compressions are
  what all the work is counted in.
- A **node** is 16 bytes. Nearly everything the scheme passes around is
  a node: a secret, a value in a chain, a leaf, a root. (16 bytes is
  the first half of a SHA-256 result: the scheme keeps half, which is
  what its security level, 128 bits, needs.)

**Words that would otherwise mean two things.**

- **The key** is always the whole SHRINCS key. The small keys inside it
  are always called **one-time keys** and **few-time keys**.
- **The state counter** is the number a stateful signer must remember
  (section 1.3). **The grinding nonce** is a different number, found
  afresh for every signature (section 1.5). Neither is ever called just
  "the counter".
- **The start state** is a SHA-256 state (section 1.6). It has nothing
  to do with "stateful", which refers only to the state counter.

---

## Part 1. The scheme

All SHRINCS relies on is SHA-256 behaving like an ideal hash: it cannot
be undone, a second input with the same output cannot be found, and its
outputs look random. There is no algebra, no curve, no trapdoor.
Everything below is ways of arranging hashes so that showing some
values proves you knew others.

### 1.1 A one-time key signs 16 bytes with chains

Take a secret node and hash it fifteen times in a row. That is a
**chain**: sixteen values, the secret at one end and the **top** at the
other. Anyone holding a value in the chain can walk forward to the top;
nobody can walk back.

Now publish the top, and to "sign" a digit `d` between 0 and 15, reveal
the value `d` steps along the chain. A verifier walks it the remaining
`15 - d` steps and checks that they arrive at the top you published.
Only someone who knew the secret could have produced a value that far
back.

16 bytes are 32 such digits (four bits each), so a **one-time key** is
32 chains, one a digit. The 32 tops hashed together are one node, the
one-time key's public half. It is called a **leaf**, because of where
it goes next. (The 16 bytes signed are never the message itself. They
are a hash of it; section 1.5.)

![a one-time key](../docs/img/chains.svg)

There is a hole in this, and how it is plugged matters. A revealed
value can be walked *forward* by anyone. So someone who sees the
signature of digit 3 can produce the value for digit 4, 5, ... on that
chain: they can raise digits. What they cannot do is lower one. So a
signer must only ever sign 16-byte values that cannot be reached from
one another by raising digits, and a verifier must refuse any other.
SHRINCS does this in two ways, one in each of its two halves:

- **A fixed sum** (stateful half; the draft's WOTS+C). Only values
  whose 32 digits add up to exactly 240 are signed, and the verifier
  rejects a signature whose digits do not. Raise one digit and the sum
  is no longer 240, unless another digit goes down, which needs a value
  only the signer has. Section 1.5 says how the signer gets such a
  value (it "grinds" for one) and why a forger cannot simply pick one.
- **A checksum** (stateless half; WOTS-TW). Three more chains sign the
  number `480 - (sum of the 32 digits)`, as three digits. Raise any
  digit and that number goes down, so one of the three checksum chains
  would need an earlier value. A stateless one-time key therefore has
  35 chains.

The first way costs the signer some hashes of grinding and two bytes in
the signature, and saves three values (48 bytes): 46 bytes smaller.
That is why the half that is built to be small uses it.

Three facts about a one-time key that the circuit leans on:

- **It may sign once.** Suppose it signs twice, and on chain 0 the
  digit is 3 the first time and 7 the second. Anyone now holds chain
  0's value at step 3, and can sign any digit from 3 up on it. The same
  on all 32 chains: the lower of the two digits is open. The forger
  then looks for a message of their own whose digits all sit at or
  above those, which is easy.
- **It does not depend on what it signs.** Its secrets, its chains and
  its leaf are fixed by the key's seed and by *where the one-time key
  sits* (its address, below). The message only decides which value of
  each chain is copied out.
- **Its leaf costs every chain run to its top**: 32 secrets + 32 x 15
  steps + 9 compressions to hash the tops = 521 compressions; or 35 +
  525 + 10 = 570 for a key of 35 chains. Signing by itself would need
  less (each chain only as far as its digit: for a stateful key, 32 +
  240 = 272), but a signer that wants the leaf as well, to check its
  own signature or to build a tree, runs every chain to the top. This
  circuit always does.

Where does a chain's secret come from? Not from storage: it is a hash
of the key's one secret seed and of the chain's **address**, 22 bytes
that say which one-time key, which chain. So a key with a million
one-time keys in it is still 16 bytes of secret, and any chain's secret
can be recomputed on demand from its address.

*In the circuit: CHAINS.*

### 1.2 A tree makes many one-time keys into one public key

A key that signs once is not much use. A **tree** turns many leaves
into one node: hash two neighbouring leaves together to get the node
above them (a **join**), join those in pairs, and so on up to a single
**root**. Publish the root.

To sign, use one of the one-time keys, and prove that its leaf is under
the root. The **path** is the way from the leaf up to the root; the
**proof** is the node *beside* the path at each level. The verifier
computes the leaf from the one-time signature (walking the chains to
their tops and hashing them), joins it with the first proof node, joins
the result with the second, and must arrive at the root. (The verifier
also needs the leaf's number, which says on which side each proof node
goes.) Doing those joins one after another is called **folding** the
leaf up to the root.

![a tree and a path](../docs/img/tree.svg)

So a signature is: the chain values (32 or 35 nodes), and one proof
node per level. A verifier does not learn or need any other leaf.

Every hash in all of this is given an address: which tree, which level
and number in it, which one-time key, which chain, which step. The
same input at two different places therefore hashes to two unrelated
values, and nothing computed in one place can be reused in another.
(And every hash starts with the key's public seed, so nothing computed
for one key helps with another. Section 1.6.)

*In the circuit: TREE.*

### 1.3 The stateful half: a spine, and a state counter

A key that will sign only a few times is best served by the most
lopsided tree. SHRINCS lets the signer choose the stateful tree's
shape (the draft's flexible XMSS); the one for a wallet, and the one
this signer makes, is a **spine** (unbalanced XMSS; depth `D` up to
255) with one one-time key hanging off at every depth, and one more at
the bottom: `D + 1` one-time keys.

![the stateful tree](../docs/img/spine.svg)

Signature number 0 uses the one-time key at depth 1, right under the
root: its proof is a single node. Signature 1 uses the one at depth 2
and needs two nodes, and so on: signature `q` carries `q + 1`. (The
very last, `q = D`, uses the bottom leaf, and carries `D`, like the one
before it.) A wallet key that signs two or three times in its life gets
signatures of 548, 564, 580 bytes; the price is that the last two are
4,619.

This is the **stateful** half because of the one thing the signer must
remember: which one-time key is next. That number, `q`, is the **state
counter**, and the rule for it is the rule of this whole design. A
one-time key that signs two different messages is broken (1.1), so the
state counter is advanced in storage *before* a signature leaves the
device, never goes back, and is never restored from a backup. If power
is lost after it is advanced and before the signature is out,
one one-time key is wasted, which is harmless; the other order would
let the same one-time key sign again after a restart. A device that is
not sure of its state counter must not sign this way at all.

Which is why there is a second half.

*In the circuit: SPINE.*

### 1.4 The stateless half: so many keys that the message can pick one

The stateless half (the draft's SLH-DSA, which is SPHINCS+, with its
own parameters) needs no counter. Its idea: have so many small keys
that the *message itself* can pick which one to use, and build the one
at the bottom so that being picked more than once does no harm.

![the stateless path](../docs/img/tower.svg)

Read it from the left.

**A few-time key signs the message's digest** (the draft's FORS). It is
ten small trees of 8,192 leaves each. A leaf here is as simple as can
be: a secret, and the hash of that secret (a chain of one step). The
digest of the message supplies ten 13-bit numbers, one per tree, each
picking one leaf. The signature reveals each picked leaf's *secret*,
and the 13 proof nodes beside its path. The ten roots hashed together
are one node that stands for the whole few-time key; call it **the
few-time key's top**.

Each signature gives away one secret in 8,192 per tree. To forge, an
attacker needs a digest all ten of whose picks land on secrets already
given away, and can try digests by the billions (they choose their own
message, and, as 1.5 explains, their own randomizer). The trees are
sized so that this search still fails after the key has been used many
times.

**Five layers of one-time keys certify it.** The few-time key's top is
signed by a one-time key (35 chains). That one-time key is one of 512
under a tree; the tree's root is signed by a one-time key in a tree of
the layer above; and so on five times, layer 0 to layer 4. The root of
the layer 4 tree is the key's **stateless root**, one of the two roots
in the public key. There are 2^36 trees at layer 0, each with 512
one-time keys, each with its own few-time key: 2^45 few-time keys. The
digest picks which one.

Two things make this safe without a counter:

- The one-time keys of the layers **always sign the same thing**. What
  a layer's one-time key signs is the root of the tree below it (or
  the top of the few-time key below it), and that is fixed by the key.
  So however often a path through the layers is reused, no one-time
  key ever signs two different values. Only the few-time key at the
  bottom signs something that depends on the message.
- With enough signatures, two messages *will* land on the same
  few-time key. That is why the bottom key is few-time and not
  one-time: a one-time key would break at its second use, and this one
  only weakens a little. The draft's parameters are chosen so that the
  whole stays at its security level for up to 2^40 signatures under
  one key.

And the cost: almost nothing can be kept from one signature to the
next, because the next message picks other trees. (Only the layer 4
tree is the same every time. A signer could keep it; this circuit does
not, so that a stateless signature needs nothing prepared.) Every
stateless signature here computes ten few-time trees and five trees of
512 one-time keys from nothing: 1.7 million compressions, and 5,777
bytes.

**When each half is used.** A device signs stateful while it trusts its
state counter and has one-time keys left, and stateless when the
state counter is in doubt, lost, or used up. A signature of either
kind satisfies a verifier.

*In the circuit: CHAINS (the few-time leaves and the one-time keys) and
TREE.*

### 1.5 From a message to what is signed

Neither half signs the message itself. Two hashes come first, and on
the stateful side a third; they are the only place the message enters.

- **The randomizer**: 16 bytes, an HMAC of the message under a second
  secret of the key. It goes into the signature, and into the digest.
  Nobody without the key can predict it, so nobody can choose messages
  that steer what the signer reveals (which few-time secrets, which
  digits). It does *not* stop a forger from searching: a forger writes
  whatever randomizer they like into a forged signature, and can try
  as many randomizers and messages as they can afford. The few-time
  trees and the 2^40 limit are sized so that this search fails.
- **The digest**: a hash of the randomizer, the public key and the
  message.

Then the two halves part.

- **Stateful: the grinding.** The digest is hashed with a number 0, 1,
  2, ... until the 16 bytes that come out have digits adding up to
  exactly 240. About one try in 66 does. *Those 16 bytes* are what the
  one-time key signs, and the number that worked, the **grinding
  nonce**, goes into the signature. The verifier redoes that one hash
  with the nonce from the signature, takes the 16 bytes that come out
  as the digits to walk from, and rejects the signature if they do not
  add up to 240. Because the 16 bytes are a hash output, a forger
  cannot pick them; because their sum is fixed, a forger cannot get
  from one signed value to another by raising digits.
- **Stateless: the picks.** Nothing more is hashed. The first 24 bytes
  of the digest are three fields: 17 bytes, whose first 130 bits are
  the ten 13-bit picks for the few-time trees; 5 bytes, whose low 36
  bits number the tree at layer 0; and 2 bytes, whose low 9 bits pick
  the one-time key in it. The layers above need no more bits: the
  layer-0 tree's number, cut into four 9-bit pieces, says which
  one-time key signs in the tree above it, in the tree above that, and
  so on (its low 9 bits are the key at layer 1).

(On the stateful side the randomizer and the digest also take in which
one-time key is signing, so the same message signed with two of them
has two unrelated digests. Each half's digest takes in both of the
key's roots, which ties the two halves into one key. This circuit signs
in the draft's deterministic mode, with an empty context string: the
same key and message give the same signature.)

*In the circuit: MESSAGE HASH.*

### 1.6 A key

A SHRINCS key is made from 48 secret bytes and a choice of stateful
tree:

| | bytes | what it is for |
|:--|:--|:--|
| the secret seed (`sk_seed`) | 16 | every chain's secret and every few-time leaf's secret is a hash of this and of an address |
| a second secret (`sk_prf`) | 16 | keys the randomizer |
| the public seed (`pk_seed`) | 16 | every hash of the key starts with it |
| the stateful tree's shape and depth | 2 | chosen when the key is made; the depth is in every stateful secret's address, so the same 48 bytes with another depth are another key |

and two things computed from them, once, when the key is made:

| | bytes | what it is |
|:--|:--|:--|
| the stateless root (`sl_root`) | 16 | the root of the layer 4 tree: 512 one-time keys |
| the stateful root (`sf_root`) | 16 | the root of the spine: `D + 1` one-time keys |

The **public key** is `pk_seed`, `sl_root`, `sf_root`: 48 bytes.

One detail of the hashing matters because the circuit does it so
often. Every hash of the key, other than the message's, is

    SHA-256( pk_seed, 48 zero bytes | address, 22 bytes | one or more nodes )

Its first 64-byte block is the same for every one of them: the public
seed and zeros. So that block is compressed *once*, and the state
SHA-256 is in afterwards, **the start state**, is where all those
hashes begin. What is left of a chain step is then 22 + 16 bytes, and
of a join 22 + 32: with SHA-256's own padding both fit in a single
block. So **nearly every hash in the scheme is exactly one
compression**; the exceptions are the hashes of many tops (9 or 10
blocks), the few-time key's top (3), and the message's.

*In the circuit: KEY PORT, and the key memory outside it.*

### 1.7 What a verifier does

The circuit never verifies anyone else's signature, but everything it
produces has to satisfy this, and it ends each signature by doing the
last part of it to its own work.

- **Which kind?** The first byte. A stateless signature starts with
  255; a stateful one with a smaller number (the signing leaf's
  height, 255 less its depth).
- **Stateful.** Recompute the digest from the randomizer in the
  signature, the public key and the message. Hash it with the grinding
  nonce: 16 bytes; reject unless their digits add up to 240. Walk each
  of the 32 chain values the rest of its way, `15 - digit` steps, and
  hash the tops: the leaf. Fold the leaf up with the proof nodes. The
  result must be `sf_root`.
- **Stateless.** Recompute the digest; cut out the picks. For each of
  the ten few-time trees: hash the secret given (that is the leaf),
  fold it up with its 13 proof nodes: a root. Hash the ten roots: the
  few-time key's top. Then five times: take the 16 bytes in hand, add
  the three checksum digits, walk the 35 chain values to their tops and
  hash them (a leaf), fold it up with its 9 proof nodes (a root, which
  is the 16 bytes in hand for the next layer). The fifth root must be
  `sl_root`.

### 1.8 The two signatures, byte by byte

![the two signatures](../docs/img/layout.svg)

The fields not yet met:

- **height**: 255 less the signing leaf's depth, so 254 for the first
  signature. It is also what tells the two kinds apart (1.7).
- **leaf index**: the leaf's number at its depth: 1 for a leaf hanging
  off the spine, 0 for the bottom leaf. It is given one bit for every
  level of the leaf's depth, rounded up to whole bytes and never more
  than 8: one byte for the first eight signatures.
- **mark**: the byte 255.

So the first signature is 1 + 16 + 1 + 2 + 512 + 16 = 548 bytes, and
the last two are 1 + 16 + 8 + 2 + 512 + 255 x 16 = 4,619. A stateless
one is 1 + 16 + 10 x (16 + 208) + 5 x (560 + 144) = 5,777.

The names under the bars are the boxes of the circuit that produce
each piece.

### 1.9 What depends on what

This is the table to keep in your head while reading the circuit.

| thing | fixed by | made by |
|:--|:--|:--|
| a chain's secret, every value in the chain, a one-time key's leaf | the seed and the one-time key's address. **Not the message.** | CHAINS |
| a few-time leaf and its secret | the seed and its address. Not the message. | CHAINS |
| every node of every tree; both roots; the public key | the key. Not the message. | TREE, SPINE |
| the randomizer, the digest | the key and the message (stateful: and which one-time key signs) | MESSAGE HASH |
| stateful: the 16 bytes signed, the grinding nonce | the digest | MESSAGE HASH |
| stateful: **which** one-time key signs | the state counter, and nothing else | given to CONTROL |
| stateless: which few-time leaves, which tree in each layer, which one-time key | the digest, so the message | MESSAGE HASH, read by CONTROL |
| stateless: what each layer's one-time key signs | the root below it: the key, given which tree | TREE |
| which value of each chain goes into the signature | the 16 bytes that one-time key signs | CHAINS |

So the message does very little. It is hashed down to a digest; after
that it only *selects*: which values are copied out of chains that
would have been computed anyway, and (stateless) which trees are
computed at all.

And the two halves side by side:

| | stateful | stateless |
|:--|:--|:--|
| one-time key | 32 chains; fixed sum of 240, by grinding | 35 chains; three carry a checksum |
| what makes many into one | a spine, `D + 1` one-time keys | a few-time key under 5 layers of trees of 512 |
| the signer must have | the state counter; the spine computed and kept | the key, and nothing else |
| signature | 548 to 4,619 bytes | 5,777 bytes |
| compressions, in this circuit | about 600 to 850 | 1,707,518 |

---

## Part 2. The circuit

Part 1 gave the ideas. The circuit is those ideas as boxes: chains in
CHAINS, trees in TREE, the spine in SPINE, the message's hashes in
MESSAGE HASH. The rest is plumbing around them: KEY PORT, SIGNATURE,
HASH ENGINE, CONTROL.

### 2.1 Eight boxes

![the signing circuit](../docs/img/top.svg)

This is `signer.v`: the boxes and the wires between them, and
nothing else of note. Each box is one module.

| box | takes in | gives out | file |
|:--|:--|:--|:--|
| MESSAGE HASH | the key and the message, a word at a time | the 16 bytes to sign (stateful); the digest's bits, when asked (stateless); the first bytes of the signature | `msg_hash.v` |
| CHAINS | 16 bytes to sign; where it is working, from CONTROL | a one-time key's leaf, or a few-time tree's leaves; the chain values and secrets a signature has | `chains.v` |
| TREE | leaves, in order; which leaf's proof is wanted | the root; the proof nodes | `tree.v` |
| SPINE | the spine's leaves (once); then the signing leaf | the root; the proof nodes | `spine.v` |
| KEY PORT | a root | "it is the key's" or not; or keeps it as the key's. Also: loads the hash engine for the key | `key_port.v` |
| SIGNATURE | pieces, each with what it is | the signature's bytes, each at its place | `signature.v` |
| HASH ENGINE | requests | answers: SHA-256 for all the boxes marked `H` | `hash_engine.v` |
| CONTROL | the four commands; the state counter | starts each box in turn; holds where the work is | `control.v` |

(KEY MEMORY, dashed, is outside: `key_mem.v` holds the key and the
message for the whole device, and the signing circuit is given a port
to it.)

The picture has five kinds of wire.

- **Nodes** (blue). A node travels as four 32-bit words on a
  **stream**: a one-way pipe on which the sender offers a word and the
  receiver takes it when it can. Every blue arrow is such a stream: a
  leaf, a root, the 16 bytes to sign. A box does not know where its
  node goes or where one came from. Where a stream can go to one of
  two places (CHAINS's leaves; TREE's root), CONTROL says which; these
  **routes** are a few lines of `signer.v`.
- **Pieces of the signature** (green). Four boxes have something that
  belongs in the signature. Each sends its pieces to SIGNATURE as it
  comes by them, tagged with what they are.
- **Key memory words** (grey). MESSAGE HASH reads the key and the
  message out of the key memory, through KEY PORT, a word a clock, and
  keeps its own results there.
- **Numbers** (dashed). Two things are not streams of data to be
  hashed. KEY PORT loads the hash engine with what it needs of the key
  (below). And on a stateless signature CONTROL asks MESSAGE HASH for
  bits of the digest: the numbers that say which trees and leaves to
  work on.
- **Hashing** (the grey `H`). Five boxes need hashes. Each has a
  request stream to the HASH ENGINE and an answer stream back, and none
  of them knows how many SHA-256 cores are behind it. A request is "an
  address and some nodes"; the answer is their hash.

CONTROL passes no data. It starts a box, sets the two routes, and
waits for the box to say it is idle. It also holds the one copy of
*where the work is*: which layer, which tree, which one-time key, which
leaf. The boxes read those numbers as they work.

Section 1.9 can be read off the picture.

- **The message** enters at MESSAGE HASH and nowhere else.
- **The secret seed is on no stream.** KEY PORT writes it into the hash
  engine when it loads it (the dashed arrow), together with the start
  state. A box that needs a secret asks the engine for "the secret at
  this address" and gets the hash back; it never has the seed. While
  the device holds a key, the seed is kept in two places: the key
  memory, and one four-word memory inside the engine, where it stays
  from one operation to the next. (In passing it is also in the block
  memory of whichever core last hashed a secret.) Nothing in this
  design defends against someone who can read the logic's memories.
- TREE and SPINE see only public nodes.
- Whatever is computed ends at KEY PORT: a root arrived at is either
  held against the key's or becomes the key's.

**The four jobs in a key's life.** A key is made once. At every
power-up its stateful tree is prepared. Then stateful signatures are
made, one for each value of the state counter. A stateless signature
needs only the key, and can be made at any time.

**How to read the next four pictures.** Boxes and wires that take no
part are faded. A numbered circle sits at the start of an arrow and
carries the number of the step in the text that moves data along it.
The green arrows are not numbered: pieces go to SIGNATURE all the way
through.

### 2.2 Making a key

![making a key](../docs/img/op-keygen.svg)

*Uses KEY PORT, CHAINS, TREE, SPINE. Not MESSAGE HASH or SIGNATURE:
nothing here depends on any message.*

The key memory holds the 48 seed bytes and the tree's shape and depth.
The two roots are to be computed and put beside them.

1. KEY PORT **loads the hash engine**: it has the public seed's block
   compressed and writes the result, the start state (1.6), into every
   core; and it writes the secret seed into the engine. From here on
   every hash starts from that state, and a secret can be asked for by
   its address.
2. **The stateless root.** CONTROL starts TREE on a tree of 512
   leaves, and then starts CHAINS 512 times, once for each one-time
   key of the layer 4 tree. Each time CHAINS runs the 35 chains to
   their tops and hashes them, and the **leaf** goes to TREE, which
   joins leaves as they come.
3. TREE's **root** goes to KEY PORT, which writes it into the key
   memory as `sl_root`.
4. **The stateful root.** CONTROL starts SPINE building, and starts
   CHAINS `D + 1` times, for the bottom leaf and then for the leaf at
   depth `D`, `D - 1`, ... 1. Each leaf goes to SPINE, which keeps it
   and joins it into the spine.
5. SPINE's **root** goes to KEY PORT: `sf_root`.

The work is 512 x 570 + 511 compressions for the first root and
256 x 521 + 255 for the second (at `D` = 255): 292,351 + 133,631, and
one for the start state: 425,983.

Nothing in those five steps is checked: the roots computed simply
become the key's. So the device around this circuit **checks a key
before it keeps it**. Right after making one it asks the circuit for
one stateless signature with it (2.5), which ends by folding up to the
stateless root just made; if that fails, the key is not stored and the
device still has none. Then the key is written to the store, read back,
and its tree prepared (2.3), which checks the stateful root. Only then
can it sign.

### 2.3 Prepare

![preparing](../docs/img/op-prepare.svg)

*Uses KEY PORT, CHAINS, SPINE.*

Every node of the stateful tree is fixed by the key, so SPINE computes
them all once and keeps them, and a stateful signature then only reads.

1. KEY PORT loads the hash engine.
2. CHAINS makes the `D + 1` leaves of the stateful tree for SPINE, as
   in step 4 of making a key.
3. SPINE's root goes to KEY PORT, which this time does not keep it but
   **checks** it against the `sf_root` in the key memory, word by word.

Only if they are equal does the circuit call itself ready to sign
stateful. A key memory that does not hold a consistent key is caught
here.

The tree is kept in block RAM, not in the device's non-volatile store,
which holds only the key and the state counter. So `prepare` is run
again at every power-up: 133,632 compressions, 13 ms at 200 MHz (Part
4). It is public, and can always be made again from the key; the only
state that must survive power is the state counter.

### 2.4 A stateful signature

![a stateful signature](../docs/img/op-stateful.svg)

*Uses MESSAGE HASH, CHAINS, SPINE, KEY PORT, SIGNATURE.*

Given: a prepared key (so the engine already has this key's start
state and seed), a 32-byte message in the key memory, and the state
counter `q`. The state counter is not kept in this circuit. A store
outside advances it in non-volatile memory and reads it back before
this circuit is started, as 1.3 demands; this circuit signs
with the `q` it is given. `q` says which one-time key signs: the one at
depth `q + 1`, or, for the last, the bottom one.

1. MESSAGE HASH reads the key and the message out of the key memory
   and computes the **randomizer** and the **digest**: 9 compressions.
   It sends SIGNATURE the first bytes: the height, the randomizer, the
   leaf index.
2. MESSAGE HASH **grinds**: the digest with 0, 1, 2 ..., one
   compression each, until the digits add up to 240. The grinding
   nonce goes to SIGNATURE; the **16 bytes** found go to CHAINS.
3. CHAINS runs the signing one-time key's 32 chains to their tops, as
   it would to make its leaf. This time it has 16 bytes to sign: as
   each chain reaches the value its digit names, a copy of that value
   goes to SIGNATURE. At the end the **leaf** goes to SPINE.
4. SPINE has had every other node since `prepare`. It sends SIGNATURE
   the proof nodes, one by one, and joins each into the leaf as it
   goes: it does what a verifier will do. The **root** it arrives at
   goes to KEY PORT, which checks it against the key's.

Equal: the signature is reported as made. Not equal: the operation is
reported as failed, and the device sends nothing.

That check is not ceremony. A signature that would not verify has
still spent a one-time key, and a wrong proof node out of a memory is
the kind of fault that would otherwise go out unseen. It is also why
the leaf is computed again here, although SPINE has kept it since
`prepare`: the chain *values* were not kept, so the chains must be run
anyway, and the leaf that comes out of them is the one worth checking.

The work: 9 + about 66 (the grinding; it varies) + 521 (the one-time
key) + the joins, `q + 1` of them. About 600 for a key's first
signatures, 850 for its last.

### 2.5 A stateless signature

![a stateless signature](../docs/img/op-stateless.svg)

*Uses KEY PORT, MESSAGE HASH, CHAINS, TREE, SIGNATURE. Not SPINE:
nothing prepared is needed.*

Given: a key and a message. No counter.

1. KEY PORT loads the hash engine with the start state and the seed.
2. MESSAGE HASH reads the key and the message and computes the
   randomizer and the digest. The signature begins: its mark, the
   randomizer.
3. CONTROL asks MESSAGE HASH for the bits of the digest that pick: the
   tree at layer 0, the one-time key in it, and (each time one is
   begun) a few-time tree's leaf.

*Ten times, once for each few-time tree:*

4. CHAINS makes the tree's 8,192 **leaves**, in order (a secret, then
   the hash of the secret), and sends them to TREE. As the picked leaf
   goes by, its *secret* goes to SIGNATURE. TREE joins the leaves, and
   sends SIGNATURE the 13 proof nodes as they arrive.
5. TREE's **root** goes back to CHAINS, which keeps it.

*Then, inside CHAINS:* the ten roots kept are hashed. That is the
few-time key's top, and the first 16 bytes to sign.

*Five times, once for each layer (the same two arrows again):*

4. CHAINS makes all 512 one-time keys of this layer's tree, and each
   one's **leaf** goes to TREE. One of the 512 is the one that signs:
   for that one, CHAINS also sends SIGNATURE its 35 chain values, at
   the digits of the 16 bytes it holds. TREE sends SIGNATURE the 9
   proof nodes.
5. TREE's **root** goes back to CHAINS: it is the 16 bytes the next
   layer's one-time key signs.

*And at the end:*

6. The layer 4 tree's root goes not to CHAINS but to KEY PORT, which
   checks it against the key's stateless root. Equal: made.

Notice that the 511 one-time keys of a layer that do *not* sign cost
exactly what the signing one does. They are computed only for their
leaves, because the tree's root cannot be had without all of them.
That is where the 1.7 million compressions go:

    start state, randomizer, digest          1 + 9
    ten few-time trees     10 x (8,192 secrets + 8,192 leaves + 8,191 joins)  =   245,750
    the few-time key's top                   3
    five layers            5 x (512 x 570 + 511 joins)                         = 1,461,755
                                                                         total   1,707,518

### 2.6 What can end an operation early

Before any work CONTROL looks at what it was asked. A tree shape other
than the spine: refused (status 3). A depth of 0, or a state counter
past the last one-time key: "nothing on the stateful path" (status 2);
the device then signs stateless instead. A stateful signature asked
for before `prepare`: failed. A stateless signature is never refused.

During the work two things report it as failed: a root that is not the
key's, and grinding that finds no nonce in 65,536 tries (which does
not happen in practice).

And one thing marks the whole circuit as faulty: an answer from the
hash engine that is not the one owed (3.8). The operation in hand is
reported as failed, and so is every one after it, until reset.

Nothing times out. If an answer were ever lost altogether, the
operation waiting for it would not end, and the device would hang
rather than say anything wrong.

---

## Part 3. Inside the boxes

In the order they come up in Part 2; the hash engine, which is the
most hardware and the least scheme, is last.

### 3.1 CHAINS

*In: 16 bytes to sign, or a root to keep. Out: leaves; the chain
values and secrets a signature has. Hashes: nearly all of them.*

![inside the chains box](../docs/img/chainsbox.svg)

The chains of a one-time key do not depend on one another, so they are
made side by side. The box has one small memory with a place for each
chain's current value. It asks for every chain's secret, by address,
one request after another without waiting (round 0); as the answers
come back each goes into its chain's place; and as soon as a chain's
value is there the request for its next step can go (round 1), and so
on to round 15. With four cores the 32 or 35 chains keep all of them
busy.

Requests go out in order (chain 0, 1, 2, ... of a round, then the next
round) and answers come back in that order, so "which chain is this
answer for" is a counter, not a search. (Each request also carries its
chain and round in its header, and the box checks that the header that
comes back is the one its counters expect.)

Signing is a comparison on the answer path. The box holds the 16 bytes
to sign (and, for a 35-chain key, works out the checksum's three
digits). When the answer arriving is the value of round `r` of a chain
whose digit is `r`, a copy goes to SIGNATURE with the chain's number.
That is all signing is: the same work, and 32 or 35 copies.

When the last round is in, the memory holds every top. They go out as
one request (the only long one: 9 or 10 blocks), and its answer is the
leaf.

**A few-time tree's leaves are the same machine with two rounds.** A
few-time leaf is a chain of one step. The box makes a row of 32 of
them side by side (round 0: 32 secrets; round 1: the 32 leaves), sends
the row out to TREE in order, and begins the next row: 256 rows a
tree. As the secret of the picked leaf arrives, a copy goes to
SIGNATURE.

**The few-time key's top** is a third use of the same parts. TREE
sends each few-time tree's root back, and the box keeps the ten in its
memory. Hashing them together is one request over values kept, like
hashing a one-time key's tops, and its answer goes straight into the
place where the box holds the 16 bytes to sign.

Which one-time key or few-time tree it is working on (the layer and
tree, or the depth; the key's number; the picked leaf) it reads from
CONTROL.

### 3.2 TREE

*In: leaves, in order. Out: the root; the proof nodes. Hashes: the
joins.*

![inside the tree](../docs/img/treebox.svg)

A tree of 8,192 leaves is never held. Leaves arrive in order; a level
has two places, left and right; when both are full that pair is sent to
be joined (as soon as there is room for the answer above) and the
level is empty again. The join's answer is a node of the level above,
and goes to its place there. So the box holds at most two nodes a
level: under thirty for the biggest tree.

Nothing here waits for a join to come back before taking the next
leaf. A join's header says which level its answer belongs to and its
number there (its place in the level, counted from the left: even
numbers go left, odd go right), so answers are simply put where they
say. Joins of different levels are in the hash engine together.

The proof falls out with one rule. At each level the path passes
through one node: the picked leaf's number, halved once per level. The
proof node is its neighbour: the same number with the last bit
flipped. Each node that arrives, a leaf or a join's answer, is checked
against that; if it is the neighbour, a copy goes to SIGNATURE with its
level as the node comes in. (Copies of a leaf and of an answer share
one way out, so one is finished before the other begins.)

The node that arrives at the top level is the root. It goes out, and
the box is idle.

The same box does both kinds of balanced tree: the few-time trees (13
levels) and the layers' trees (9 levels). They differ only in the
address their joins carry.

### 3.3 SPINE

*In: leaves. Out: the root; the proof nodes. Hashes: the joins, one at
a time.*

The stateful tree, the other way round: everything is kept. Its memory
has a place for the leaf at each depth and for the spine node at each
depth.

*Building* (`prepare`, and making a key): leaves arrive from CHAINS,
the bottom one first, then the leaf at depth `D`, `D - 1`, ... 1. Each
is stored; each is joined with the spine node at its depth to make the
spine node one up, which is stored. One join is out at a time: the
spine is a chain of joins, each needing the one before. The last is the
root.

*A proof* (a stateful signature): the signing leaf arrives. The box
reads the spine node beside it out of the memory, sends it to
SIGNATURE, and joins the two; then the leaf of the depth above, and
joins; and so on up. The root it reaches goes out to be checked. (The
key's very last signature uses the bottom leaf, which has no spine node
beside it: its neighbour is the leaf at depth `D`, and the proof is
every leaf from there up.)

### 3.4 MESSAGE HASH

*In: the key and the message, from the key memory. Out: the 16 bytes
to sign; bits of the digest; the signature's first bytes. Hashes: the
randomizer, the digest, the grinding.*

Its hashes read long, irregular rows of fields (a secret, the public
seed, a root, the leaf's position, the message) that do not sit on
word boundaries. The box holds none of them. A generated table says,
for each word of each block, which bits are constant and which word of
the key memory goes in; the box sends the block a word a clock and
reads the key memory as it goes. (It never reads the secret seed's
words: none of its hashes has the seed in it.) What one hash produces
and the next needs (the HMAC's inner result, the randomizer, the
digest) it keeps in spare words of the key memory.

Grinding is the same hash asked again and again with the number one
higher, one try at a time. The digits of each answer are added as its
words arrive (eight 4-bit digits a word); 240 ends it.

The bytes at the head of a signature come from here, in order: the
height or the mark, the randomizer, the leaf index, the grinding
nonce. This is the one part of the signature's layout that SIGNATURE
does not decide: these pieces are simply written one after another.

On a stateless signature the digest is not signed, it picks. CONTROL
asks for the bits it wants ("from bit 136, 40 bits": the five bytes
that number the layer-0 tree); the box reads the word they are in out
of the key memory and shifts them out one a clock.

### 3.5 KEY PORT

*In: a root. Out: whether it is the key's. Hashes: one block.*

The key memory's port. Three small things, on command:

- **load**: sends the engine one block (the public seed and zeros);
  the answer, eight words, is the start state, which it writes into
  every core. Then it writes the seed's four words into the engine's
  message former. This is done when a key is made, when it is
  prepared, and for every stateless signature.
- **check**: a root comes in, four words; each is compared with the
  word of the key's root in the memory. It reports whether all four
  were the same.
- **keep**: a root comes in and is written into the memory as the
  key's (making a key).

While MESSAGE HASH is at work it lends it the memory.

It is a box of its own so that two things are plain in the picture:
the secret seed goes to one place only, and every computation ends
here.

### 3.6 SIGNATURE

*In: pieces from four boxes. Out: the signature, read out a byte at a
time.*

The signature is a memory of bytes, and pieces do not arrive in the
order they stand in: a chain's value comes when the chain reaches its
digit, a proof node when the fold gets to it. So each box that has
pieces sends them as they come, each as a short frame with a kind and
a slot number:

| kind | from | goes |
|:--|:--|:--|
| "next" | MESSAGE HASH | straight after what came before |
| "a value", slot `c` | CHAINS (chain `c`; a few-time secret is slot 0) | at `16 c` in the segment in hand |
| "a proof node", slot `l` | TREE (level `l`), SPINE (the `l`-th, counting up) | at `16 l` in the segment's proof nodes |

A **segment** is a run of the signature that is filled in any order:

| segment | its values | its proof nodes begin at |
|:--|:--|:--|
| a stateful signature, after its first bytes | 32 chain values | byte 512 of the segment |
| one few-time tree's part | one secret | byte 16 |
| one layer's part | 35 chain values | byte 560 |

CONTROL says when a new segment begins; it follows on from the one
before. SIGNATURE takes one piece at a time from whoever has one and
writes it a byte a clock.

### 3.7 CONTROL

CONTROL is a state machine whose states are the numbered steps of
Part 2. A box is started in one state (when it is idle) and waited for
in a later one; between steps the place is moved on: the next leaf, the
next tree, the next layer. Because the boxes read the place from here,
it is moved only when every box that reads it is idle.

Not every wait is for the box that was started. SPINE and the last
TREE are waited for through KEY PORT: when the root has been checked
or kept, they are done. And before the pieces of one segment of the
signature may begin, SIGNATURE must have finished writing the one
before.

The four orders are written out at the top of `control.v` in a dozen
lines.

### 3.8 HASH ENGINE

![inside the hash engine](../docs/img/engine.svg)

Hashing is the only expensive thing in the scheme, so it is the one
shared machine. A box that uses it (a **client**) asks with a
**request**, a frame of 32-bit words on its request stream, and is
answered with a frame on its answer stream. It need not wait for one
answer before asking again; that is how several cores are kept busy.

    request    header | address (22 bytes, as six words) | a node, four words | a node ...
    a secret   header | address                              (the engine puts in the node: the seed)
    blocks     header | sixteen words | sixteen words ...     (MESSAGE HASH and KEY PORT: as they are)
    answer     header | the result: four words (or the whole state, eight)

The header is one word. Some of its bits the engine reads on the way:
start from the start state or from SHA-256's own; four words of answer
or eight; "these are blocks already"; which client asked; "the node is
the seed". Some are the client's own note to itself (which chain,
which round, which level), and come back with the answer unchanged.
The last eight are the engine's.

Three stages:

- **SHARE** takes one whole request at a time from whichever client
  has one, and writes a number into its header. On the way back it
  checks that the answers carry those numbers in order, and gives each
  answer to the client its header names.
- **MESSAGE FORMER** (`msg_former.v`) turns "an address and some
  nodes" into SHA-256 blocks: the 22 address bytes, the nodes, the
  padding, the length. This is the one place that knows how such a
  hash's input is laid out, so no client builds one; and the one place
  that has the key's seed, which it puts in as the node when a secret
  is asked for. Requests that are blocks already pass through.
- **POOL** (`sha_pool.v`) deals the requests to the cores in strict
  turn and collects the answers in the same turn, so answers come out
  in the order the requests went in, whichever core was faster.

**If an answer comes out of turn**, nothing is stopped: a flag goes
up, and stays up until reset. CONTROL reports the operation in hand as
failed when it ends, and every operation after it. The same flag goes
up if a client is given an answer that is not the one it was waiting
for.

**One rule keeps the engine from locking up.** If a client stopped
taking answers until its next request was accepted, and the engine
stopped accepting requests until its answers were taken, each would
wait for the other for ever. So a client never makes an answer wait
for one of its own requests: it has room for every answer before it
asks. A client *may* make an answer wait while a copy of it is taken
by SIGNATURE (CHAINS and TREE do), because SIGNATURE never waits for
the engine.

One core (`sha_core.v`):

![inside a core](../docs/img/core.svg)

SHA-256's working state is eight 32-bit words; they, and three words
of the message schedule, are the only wide registers in a core.
Everything else (the block being hashed, the sixteen-word schedule,
the state between blocks, the start state, the headers of requests not
yet answered) is in block RAM. A block takes 69 clocks, and a second
request is taken in while the first is being hashed.

---

## Part 4. What it costs

**Compressions.** This circuit's, which the simulation tests hold it
to, every one and no other. They differ a little from the draft's own
table, which counts another way of working (no start state, no check
at the end, nothing kept).

| operation | this circuit | the draft's figure |
|:--|--:|--:|
| make a key (`D` = 255) | 425,983 | 425,982 |
| prepare (`D` = 255) | 133,632 | 133,631 (it is part of making a key) |
| a stateful signature | about 600 to 850 | 133,326 on average, with nothing kept |
| a stateless signature | 1,707,518 | 1,707,229 on average |

**Clocks**, with four cores, counted by the device itself on the card
(a Blitz V0.4 card, Titanium Ti375, 200 MHz, key and counter in FRAM;
two keys of depth 255, one after the other). Every result was held
against the draft's reference code: each public key, all 256 stateful
signatures of each key and four stateless ones, byte for byte. The 75 MHz column
is the same counts divided by that clock; nothing has run at 75 MHz.

| operation | clocks | on the card, 200 MHz | at 75 MHz |
|:--|--:|--:|--:|
| make a key (from simulation; the card counts it with its check) | 8,108,997 | 40.5 ms | 108 ms |
| a device's key: made, then checked (2.2) | 41,771,707 | 208.9 ms | 557 ms |
| prepare | 2,543,254 | 12.7 ms | 33.9 ms |
| a stateful signature: shortest / median / longest of the 512 | 10,931 / about 28,600 / 72,750 | 0.05 / 0.14 / 0.36 ms | 0.15 / 0.38 / 0.97 ms |
| a stateless signature | 33,662,687 to 33,662,731 | 168.3 ms | 449 ms |

Simulation of the same circuit gives the same counts to within a few
clocks (a key 8,108,997 and a stateless signature 33,662,712, which
together are the first key's 41,771,707 less two; the second key's
count was 41,771,695; prepare 2,543,256).

A stateful signature's count depends on the message (how many tries
the grinding takes: one in 66 succeeds, so the count varies widely)
and on `q` (how long the proof is). And before the device signs
stateful it advances the counter in the FRAM and reads it back, which
at this card's I2C rate takes 3.0 ms whatever the clock: message in
to signature out is 3.08 to 3.39 ms.

The same circuit also ran a key's whole life on the Efinix Ti375N1156
development kit, at that kit's 208.33 MHz and with its store in block
RAM (nothing is kept without power): the same counts, every byte the
reference's; a key made and checked in 200.5 ms, a stateless
signature in 161.6 ms.

One core against four, on a stateless signature: 118,089,318 clocks
(69.2 a compression) against 33,662,682 (19.7): three and a half times
faster, not four, for two reasons. First, one stream of requests feeds
all the cores a word a clock. A one-block request takes 18 clocks on
that stream, and four cores could take one every 17.25 (a block is 69
clocks), so the stream is the limit. Second, the hash of a one-time
key's tops is one long request that a single core works through, block
after block, while the others wait their turn.

A stateful signature's clocks are mostly waiting: the grinding is one
hash at a time, and the last joins of a long proof likewise.

**Logic** (four cores). The card's image is the one the figures above
were taken with. The Trion T20 is a small, cheap FPGA the design is
sized against: those are build results with no board behind them,
never "runs on". Every build made met its timing: six of the card's
image, eleven of the T20.

| FPGA | clock | timing limit | size |
|:--|:--|:--|:--|
| Efinix Titanium Ti375 (the card's image) | 200 MHz | 203.7 to 214.1 MHz | 4,569 flip-flops, 10,190 to 10,314 LUTs, 110 block RAMs |
| Efinix Trion T20, 256-ball BGA | 75 MHz | 76.6 to 81.0 MHz | 14,106 to 14,544 of 19,728 logic elements (72 to 74 %); 138 of 204 memory blocks |
| Efinix Trion T20, 144-pin QFP | 75 MHz | 77.6 to 81.7 MHz | 14,381 logic elements (73 %); 138 memory blocks |

(The sizes are ranges because synthesis gives a slightly different
netlist whenever the build's own identifier changes, with the circuit
the same: five syntheses of the T20's image, three of the card's.)

About 4,300 of those LUTs and 2,000 of the flip-flops are the device
around the signing circuit (the store, the records, the register page,
the serial bridge). Of the signing circuit, more than half is the hash
engine with its four SHA-256 cores; the seven boxes of the scheme are
about 780 flip-flops between them.

**How to check any of this:** `../quick.sh` runs a key, three stateful
signatures and a stateless one against the reference in seconds;
`../run_tests.sh` holds the circuit to the compression counts above.

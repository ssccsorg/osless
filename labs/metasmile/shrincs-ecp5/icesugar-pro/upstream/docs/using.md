# Using the wallet

One key, made by the device: 256 small signatures and, beside them, as
many stateless signatures as anyone will ever need.

    ./shrincs-wallet info                   what the device holds, and how many signatures are left
    ./shrincs-wallet init [--export]        the device makes its key, once; with --export its backup is shown, once
    ./shrincs-wallet pubkey                 the public key
    ./shrincs-wallet sign FILE              a small, stateful signature on the file's SHA-256, to FILE.sig
    ./shrincs-wallet sign --stateless FILE  a stateless signature: 5,777 bytes, uses up nothing
    ./shrincs-wallet verify FILE SIG        needs no device with --pubkey
    ./shrincs-wallet recover FILE           no device: a stateless signature from a key's backup
    ./shrincs-wallet sim [--quick]          no board: a session of these commands on the simulated card

`--port` names the serial port and `--baud` its rate (or the variables
`SHRINCS_SIGNER_PORT` and `SHRINCS_SIGNER_BAUD`); both go before the
command, as in `./shrincs-wallet --port /dev/ttyUSB0 info`. Without
them the tool looks for Efinix's development kit and nothing else: a
card's port has to be named. The same from Python
is `host/owner.py` and `host/recover.py`. Underneath, the device is a
page of registers and a window for records behind a register bridge on
its serial line (`docs/regmap.md`, `host/signer.py`, `host/regio.py`).

## With no board at all

`recover` and `verify --pubkey` are the scheme in software, and need no
device. A made-up backup to try them with (the seed is the bytes 0 to
47; it is nobody's key):

    0001 0203 0405 0607 0809 0a0b 0c0d 0e0f 1011 1213 1415 1617 1819 1a1b 1c1d 1e1f 2021 2223 2425 2627 2829 2a2b 2c2d 2e2f 00ff 1696 a0bb

    $ echo hello > note.txt
    $ ./shrincs-wallet recover note.txt          # paste the backup when asked
    public key: 202122232425262728292a2b2c2d2e2f017bd5a63a0ec4689a6e7ab02a58182b38033ed2e491f21b70e06ea41c20e540
    stateless signature: 5777 bytes, made in software from the backup in 3.9 s
    the reference verifier accepts it
    written to note.txt.sig

    $ ./shrincs-wallet verify note.txt note.txt.sig --pubkey 202122232425262728292a2b2c2d2e2f017bd5a63a0ec4689a6e7ab02a58182b38033ed2e491f21b70e06ea41c20e540
    ACCEPTED: a signature of 5777 bytes by 202122232425262728292a2b2c2d2e2f017bd5a63a0ec4689a6e7ab02a58182b38033ed2e491f21b70e06ea41c20e540

`sim` runs the tool against the device itself, in simulation: the
card's release image (`rtl/signer_card.v`) built with Verilator 5 and
driven through its serial pins by the libraries that drive a board. It
is one session in one command, because the simulated device's memory
is lost when the command ends. Shortened here: the notes it begins
with, the first `info` (no key) and the second are left out.

    $ ./shrincs-wallet sim
    ...
    payment.txt is one line of text, "pay the bearer", in a temporary directory.

    $ ./shrincs-wallet init
    the device made a key in 418 ms
    433 ms from the command to the answer, as this computer saw it
    device: ready
    public key: 70d05edbeca55009131fa08317c54937c9dc12d67da2ac7342879b678b1a758de5bd82d306274becb5f94529d3f6a8b9
    one-time signatures: 256, 0 used, 256 left
    the key's tree was prepared in 25 ms
    stateless signatures (5777 bytes each): can be made, and use up nothing
    There is no backup of this key: it exists only in this device, which keeps it for good.

    $ ./shrincs-wallet sign payment.txt
    signature 1 of the key: 548 bytes, made in 0.19 ms (0.20 ms with the counter advanced in memory first)
    the reference verifier accepts it
    written to payment.txt.sig
    255 one-time signatures left
    0.8 ms from the command to the signature in hand, as this computer saw it (the serial line included)

    $ ./shrincs-wallet sign --stateless payment.txt -o payment.big.sig
    stateless signature: 5777 bytes, made in 337 ms; it used up none of the key's one-time signatures
    the reference verifier accepts it
    written to payment.big.sig
    255 one-time signatures left
    330.6 ms from the command to the signature in hand, as this computer saw it (the serial line included)

    $ ./shrincs-wallet verify payment.txt payment.txt.sig
    ACCEPTED: a signature of 548 bytes by 70d05edbeca55009131fa08317c54937c9dc12d67da2ac7342879b678b1a758de5bd82d306274becb5f94529d3f6a8b9

    $ ./shrincs-wallet verify payment.txt payment.big.sig
    ACCEPTED: a signature of 5777 bytes by 70d05edbeca55009131fa08317c54937c9dc12d67da2ac7342879b678b1a758de5bd82d306274becb5f94529d3f6a8b9

    $ ./shrincs-wallet info
    device: ready
    public key: 70d05edbeca55009131fa08317c54937c9dc12d67da2ac7342879b678b1a758de5bd82d306274becb5f94529d3f6a8b9
    one-time signatures: 256, 1 used, 255 left
    the key's tree was prepared in 25 ms
    stateless signatures (5777 bytes each): can be made, and use up nothing

    That was one session on a simulated device. The simulation ends here and its memory is lost,
    key and counter with it: the next `sim` begins with a device that holds no key.
    The times above are the simulated device's own, at 100 MHz. This computer took 2 s to build
    the simulation and 85 s to run the session: 87 s in all.

- That run took 87 s on a desktop computer busy with other work, and
  94 s the first time, when the simulation was compiled from nothing.
  With one core in the simulated device (`--cores 1`) it took 260 s:
  more clocks to simulate. The default is four.
- The trees are the draft's sizes and the reference is unmodified.
  `--quick` makes the stateless path's trees small (height 3 for both)
  and turns the reference's heights down to match: 18 s, and a
  stateless signature of 3,697 bytes that is not the draft's. It says
  so.
- Every time in the session is the simulated device's: its count of
  clocks at the simulation's 100 MHz. The card in the session below
  runs at 200 MHz, and takes about the same clocks in half the time. "As this
  computer saw it" is simulated time too, counted roughly, which is why
  it can come out below the device's own figure.
- The simulated device's memory is a block RAM where the card has
  FRAM, so advancing the counter takes almost no time in it: 0.20 ms
  here, 3 ms on the card.
- Its seed comes from a stand-in for the ring oscillators, a shift
  register: the key is the same every time, and is nobody's.
- It is a release image: it has no `wipe` and takes no seed from
  outside.

Everything else in this file needs a board. `./quick.sh` and
`formal/run.sh proof` (see the README) check the circuit in simulation
too, and need none.

## A session

On the card, four SHA-256 cores, 2 Mbaud; nothing left out. The image
is one built for the bench, and says so: it differs from the release
image in that it can destroy its key (which is how the card came to
hold none when this began) and take a seed from outside. A release
image answers the second `init` with "makes one only once" and nothing
more, and refuses `wipe`.

    $ ./shrincs-wallet info
    device: no key (a test image)

    $ ./shrincs-wallet init
    the device made a key in 209 ms
    237 ms from the command to the answer, as this computer saw it
    device: ready (a test image)
    public key: b01c8a1e29365f2b6239dcf4c6c0ce0b77e1ee709eaf314757af55122a85bca8549f3ee0efe526a1624931cfbd51faae
    one-time signatures: 256, 0 used, 256 left
    the key's tree was prepared in 13 ms
    stateless signatures (5777 bytes each): can be made, and use up nothing
    There is no backup of this key: it exists only in this device, which keeps it for good.

    $ ./shrincs-wallet sign payment.txt
    signature 1 of the key: 548 bytes, made in 0.07 ms (3.10 ms with the counter advanced in memory first)
    the reference verifier accepts it
    written to payment.txt.sig
    255 one-time signatures left
    12.1 ms from the command to the signature in hand, as this computer saw it (the serial line included)

    $ ./shrincs-wallet sign --stateless payment.txt -o payment.big.sig
    stateless signature: 5777 bytes, made in 168 ms; it used up none of the key's one-time signatures
    the reference verifier accepts it
    written to payment.big.sig
    255 one-time signatures left
    220.1 ms from the command to the signature in hand, as this computer saw it (the serial line included)

    $ ./shrincs-wallet verify payment.txt payment.txt.sig
    ACCEPTED: a signature of 548 bytes by b01c8a1e29365f2b6239dcf4c6c0ce0b77e1ee709eaf314757af55122a85bca8549f3ee0efe526a1624931cfbd51faae

    $ ./shrincs-wallet verify payment.txt payment.big.sig
    ACCEPTED: a signature of 5777 bytes by b01c8a1e29365f2b6239dcf4c6c0ce0b77e1ee709eaf314757af55122a85bca8549f3ee0efe526a1624931cfbd51faae

    $ ./shrincs-wallet init
    shrincs-wallet: the device holds a key, and makes one only once (a test image: destroy that one first)

    $ ./shrincs-wallet info
    device: ready (a test image)
    public key: b01c8a1e29365f2b6239dcf4c6c0ce0b77e1ee709eaf314757af55122a85bca8549f3ee0efe526a1624931cfbd51faae
    one-time signatures: 256, 1 used, 255 left
    the key's tree was prepared in 13 ms
    stateless signatures (5777 bytes each): can be made, and use up nothing

- `sign` hashes the file and has the device sign the 32-byte hash,
  which is what a transaction's signature is made over.
- Each command prints the device's own count of its clocks as a time,
  and beside it what the computer waited.
- `verify` runs the draft's own reference verifier, so anybody can
  check a signature the card made. So can the
  [companion verifier](https://git.nodelabs.ca/experimental/shrincs-fpga).
- When the 256 small signatures are used, the device still signs, the
  stateless way. The tool asks you to say `--stateless`, because that
  signature is ten times the size. If the device finds by itself that
  it has no counter it can trust, it signs stateless, and the tool says
  that it did.
- The program on the computer holds no counter and no key.

## Where the key comes from

The device makes its own key and accepts none. The seed comes from
eight ring oscillators in the FPGA's own fabric; if they are not
running, no key is made. It is an experiment and not a qualified source
of randomness (`docs/limits.md`).

A device makes its key once and keeps it for good: nothing destroys it
and nothing makes a second one. An image built for the bench is the
exception: it can wipe its key, take a seed from the computer so that
the key can be compared with the reference's, and it says in `info`
that it is one (`./shrincs-wallet wipe` works only there).

## A backup, once

When the key is made, and only then, its seed can be handed over:
`init --export` prints it one time, as 108 hexadecimal digits with a
checksum against copying errors. In the device the seed can be read
until it has been read, until the first request to sign, or until
power goes, and never again. The device accepts no key from outside.

The seed is the backup. If the card is lost, `shrincs-wallet recover`
makes the key again from it with the draft's reference code and signs,
the stateless way only: a copy of the key outside the device does not
know how far the counter had got. Its signature is the one the device
itself would have made on its stateless path, byte for byte; that has
been checked on the card, with a key made from the card's own seed.

The seed also lets its owner check the device completely: the tool
compares the device's public key with the reference's for the seed
before it prints the backup, and with the seed the reference says what
every signature of the device must be.

The cost is that the seed passes through the computer on its way to
the owner, since there is no screen. Whoever has it has the key.

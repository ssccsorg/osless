"""
Stops the card's FPGA in the middle of signing, again and again, and
checks that no counter is ever handed out twice.

Each round: open the JTAG, make a few signatures, give the FPGA the JTAG
instruction that will clear it (it goes on running until the TAP reset
that follows), write one more request to sign and, a chosen few
milliseconds later, send that TAP reset: the logic stops at once; the
FRAM keeps its power. The delay runs over the time in which the request
crosses the bridge and the queue and the device reads the counter,
writes it to both FRAM slots, reads it back and hashes (about 4 ms in
all), and a little beyond. In some rounds the host is meanwhile reading
the response, and the stop falls into that. Then the same image is
loaded again and the device asked what it holds. For the counter c the
interrupted signature was to use:

    the device must then report c or c + 1 as the next unused one, never less;
    if the signature for c was read whole, it must report c + 1;
    the store must not have lost its counter or its key.

A response is not sent by itself: it waits in the device until it is
read, and a stop takes it with the logic. So a leaf can be spent with
no signature to show for it; that is the agreed cost of a lost
response, and never the other way round.

At the end every signature received is verified and every counter must
have been seen once.

    JTAG_TOOLS=<dir> python fpga/blitz_v04/stop_test.py <image.bit> <rounds> <the card's USB port path>

Needs pyftdi, and the board project's JTAG tool (its directory in
JTAG_TOOLS): this repository has no loader for the card yet. The image
must be a TEST image with the FRAM, at 2,000,000 baud (the test
makes and wipes keys). Every key it makes is a throwaway.

What the device first reads from the FRAM after a stop is looked at too.
The part may have been left in the middle of sending a byte, and the
I2C port waits that out before it starts (rtl/nv_i2c.v). Before it did,
that first read could fail, which the device reported; or, twice in
some 200 stops, be answered with whatever the part went on sending and
no failure at all, and the device then said it held no key. Both are
counted here, and the second is reported as a problem: the key was
there all the time (a request to sign makes the store read again), but
a device should not say otherwise.
"""
import os
import random
import sys
import threading
import time

R = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if len(sys.argv) != 4:
    sys.exit("usage: stop_test.py <image.bit> <rounds> <the card's USB port path>")
BIT, ROUNDS, PORT = sys.argv[1], int(sys.argv[2]), sys.argv[3]
if "JTAG_TOOLS" not in os.environ:
    sys.exit("set JTAG_TOOLS to the directory of the board project's JTAG tool")
sys.path.insert(0, R)
sys.path.insert(0, os.path.join(R, "ref", "shrincs-bip"))
sys.path.insert(0, os.environ["JTAG_TOOLS"])
from host import records, regio, signer                # noqa: E402
from impl import shrincs as ref                        # noqa: E402
import jtag                                            # noqa: E402  (the board project's JTAG tool)
import probe                                           # noqa: E402
from pyftdi.jtag import JtagEngine                     # noqa: E402
from pyftdi.bits import BitSequence                    # noqa: E402

with open(BIT) as f:
    IMAGE = bytes(int(line[:2], 16) for line in f if line.strip())
IMAGE = bytes(20) + IMAGE
IMAGE += bytes(-len(IMAGE) % jtag.BLOCK)
ir = lambda code: BitSequence(code, length=5)
tty = [t for t in os.listdir(f"/sys/bus/usb/devices/{PORT}:1.2") if t.startswith("ttyUSB")][0]
mem = regio.SerialMemory("/dev/" + tty, 2000000, timeout=0.3)
dev = signer.Signer(mem, patience=3.0)
rng = random.Random(0x5245)
Now = type("Now", (), {})


def what_it_holds():
    """(state, next unused counter, public key), asked until the device answers."""
    for _ in range(8):
        try:
            state = dev.idle()
            return state, dev.counter(), dev.public_key()
        except (TimeoutError, regio.RegioError):
            time.sleep(0.05)
    sys.exit("the device does not answer")


def new_key():
    dev.wipe()
    dev.make_key(255)
    return what_it_holds()


if not dev.state().test:
    sys.exit("this needs a test image: it wipes and makes keys")
keys = {}


class Problems(list):
    def append(self, text):                             # said at once: a run that dies later has still said it
        print("PROBLEM: " + text, flush=True)
        super().append(text)


problems = Problems()
tally = {"not spent": 0, "spent, no signature": 0, "spent, signature whole": 0}
delays, reloads, membad, misread, worst, reading = [], [0], [0], [0], [0], 0
for r in range(ROUNDS):
    state, nxt, pk = what_it_holds()
    if state.key != signer.READY or nxt > 240:
        state, nxt, pk = new_key()
    got = keys.setdefault(pk, [])
    eng = JtagEngine(frequency=jtag.LOAD_HZ)
    eng.configure(probe.url(PORT, 2))
    eng.reset()
    eng.write_ir(ir(jtag.IR_IDCODE))
    if int(eng.read_dr(32)) != jtag.TI375_IDCODE:
        sys.exit("not a Ti375")
    eng.go_idle()
    nxt = what_it_holds()[1]                            # the line still works with the JTAG open
    for _ in range(rng.randrange(1, 4)):                # a few whole signatures first
        m = os.urandom(32)
        try:
            s = dev.sign(m)
        except (signer.Refused, RuntimeError, TimeoutError, regio.RegioError) as err:
            problems.append(f"round {r}: a signature before the stop was not made ({err})")
            break
        if s.stateless or s.counter != nxt:
            problems.append(f"round {r}: a signature before the stop was not made with counter {nxt}")
            break
        got.append((s.counter, m, s.signature))
        nxt += 1
    # The one that is interrupted. In three rounds of ten the host reads the response
    # meanwhile, and the stop comes later, into the reading.
    m = os.urandom(32)
    read_it = rng.random() < 0.3
    reading += read_it
    if read_it:
        delay = rng.uniform(0.003, 0.035)               # (a signature late in a key's life is 4 KB: 25 ms to read)
    else:
        delay = rng.uniform(0.0, 0.0055) if rng.random() < 0.85 else rng.uniform(0.0055, 0.03)
    tag = rng.randrange(1, 65536)
    data = records.request(m, tag)
    frame = regio.write_request(signer.W_REQUEST, [int.from_bytes(data[i:i + 4], "little") for i in range(0, 40, 4)])
    eng.write_ir(ir(jtag.IR_PROGRAM))                   # the design runs on until the TAP is reset
    eng._ctrl.sync()
    time.sleep(0.01)
    eng.reset()                                         # queued: goes out with sync()
    regio.termios.tcflush(mem.fd, regio.termios.TCIFLUSH)
    stopped = Now()
    t_sent = time.perf_counter()

    def stop():
        # (Asleep for most of it: a thread that only counts would keep the reading thread from running.)
        time.sleep(max(0.0, delay - (time.perf_counter() - t_sent) - 0.0003))
        while time.perf_counter() - t_sent < delay:
            pass
        eng._ctrl.sync()                                # the FPGA is cleared now
        stopped.at = time.perf_counter() - t_sent

    whole = None
    if read_it:
        thread = threading.Thread(target=stop)
        thread.start()
        try:
            mem.transact(frame, 9)                      # the request, and the bridge's answer to the write
            answer = dev.collect(seconds=0.2)
            if answer is not None and answer.tag == tag and answer.signed and not answer.stateless:
                whole = answer
        except (TimeoutError, regio.RegioError):
            pass
        thread.join()
    else:
        os.write(mem.fd, frame)
        stop()
    delays.append(stopped.at)
    quiet = time.perf_counter()                         # let the line fall silent
    while time.perf_counter() - quiet < 0.1:
        try:
            if os.read(mem.fd, 65536):
                quiet = time.perf_counter()
        except BlockingIOError:
            pass
    # The rest of the load, as the board's tool does it.
    eng.write_ir(ir(jtag.IR_PROGRAM))
    eng.change_state("shift_dr")
    eng._ctrl.sync()
    for at in range(0, len(IMAGE), jtag.BLOCK):
        block = IMAGE[at:at + jtag.BLOCK]
        n = len(block) - 1
        eng._ctrl._ftdi.write_data(bytes((0x11, n & 0xFF, n >> 8)) + block)
    time.sleep(0.1)
    eng.write_ir(ir(jtag.IR_ENTERUSER))
    eng.write_dr(BitSequence(0, length=100))
    eng.write_ir(ir(jtag.IR_IDCODE))
    eng.reset()
    eng._ctrl.sync()
    time.sleep(0.2)
    eng.close()
    for attempt in range(6):
        _, _, flags = jtag.status(PORT, quiet=True)
        if flags["IN_USER"] and flags["CDONE"] and not flags["CRC_ERROR"] and not flags["CRC32_ERROR"]:
            break
        reloads[0] += 1                                 # the image did not take: load it again, the tool's way
        print(f"round {r}: the load did not take ({flags}); loading again", flush=True)
        time.sleep(0.5)
        jtag.shift_image(PORT, BIT)
    else:
        problems.append(f"round {r}: the load did not take, six times: the test stops here")
        break
    state, counter, pubkey = what_it_holds()
    tries = 0
    if not state.memory_bad and pubkey != pk:
        misread[0] += 1
        problems.append(f"round {r}: the device's first read after the stop was wrong and it did not know: it says "
                        f"key state {state.key}, counter {counter}")
    while (state.memory_bad or pubkey != pk) and tries < 5:
        # Its read of the FRAM failed. A request to sign makes the store read again; a
        # stateless one spends nothing.
        tries += 1
        try:
            s = dev.sign(os.urandom(32), stateless=True)
            if not s.stateless:
                problems.append(f"round {r}: asked for a stateless signature after the stop and got another kind")
        except signer.Refused as no:
            print(f"round {r}: after the stop, try {tries}: {no}", flush=True)
        except (RuntimeError, TimeoutError, regio.RegioError) as err:
            problems.append(f"round {r}: after a read of the memory that failed, no answer to a request ({err})")
        state, counter, pubkey = what_it_holds()
    membad[0] += bool(tries)
    worst[0] = max(worst[0], tries)
    if whole is not None:
        if whole.counter != nxt:
            problems.append(f"round {r}: the interrupted signature came back with counter {whole.counter}, not {nxt}")
        got.append((whole.counter, m, whole.signature))
        outcome = "spent, signature whole"
        if counter != nxt + 1:
            problems.append(f"round {r}: SIGNATURE {nxt} WAS READ AND THE DEVICE THEN REPORTS {counter} AS NEXT")
    elif counter == nxt:
        outcome = "not spent"
    elif counter == nxt + 1:
        outcome = "spent, no signature"
    else:
        outcome = "?"
        problems.append(f"round {r}: next unused was {nxt}; after the stop the device reports {counter} ({state})")
    if outcome in tally:
        tally[outcome] += 1
    if pubkey != pk or state.memory_bad or state.key not in (signer.READY, signer.USED_UP):
        problems.append(f"round {r}: after the stop the device says key state {state.key}, memory bad "
                        f"{state.memory_bad}, same key {pubkey == pk}")
    print(f"round {r}: stopped {stopped.at * 1000:.2f} ms after the request"
          f"{' (the host reading)' if read_it else ''}; counter {nxt}: {outcome}", flush=True)

total = bad = 0
for pk, got in keys.items():
    counters = [c for c, _, _ in got]
    if len(set(counters)) != len(counters) or counters != sorted(counters):
        problems.append(f"key {pk.hex()[:16]}: A COUNTER TWICE OR OUT OF ORDER: {counters}")
    for c, m, sig in got:
        total += 1
        bad += not ref.shrincs_verify(m, sig, b"", pk)
if bad:
    problems.append(f"{bad} signatures did not verify")
inside = sum(1 for d in delays if d < 0.0045)
print(f"{len(delays)} stops, {inside} of them within 4.5 ms of the request, {reading} with the host reading; "
      f"{total} signatures received with {len(keys)} keys, all verified: {bad == 0}")
print(f"the device's first read of the memory after a stop failed or was wrong: {membad[0]} times, {misread[0]} of "
      f"them wrong without its knowing (at most {worst[0]} requests until it read rightly); "
      f"loads that did not take and were repeated: {reloads[0]}")
print("the interrupted signature's counter: " + "; ".join(f"{k}: {v}" for k, v in tally.items()))
print("PROBLEMS:" if problems else
      "no counter was handed out twice, none went back, and the device kept its key and a counter every time")
for p in problems:
    print("  " + p)
sys.stdout.flush()
os._exit(1 if problems else 0)

# Execution witness

Software that reports its own timing is measuring itself. A log line, a
debugger, a software timestamp: each perturbs the schedule it observes, and
each can be edited afterwards. When the environment is Wi-Fi, an RTOS tick, and
an interrupt storm, the strongest evidence such a system can produce on its own
is a claim about itself.

This is an observer outside that system. The firmware can raise and lower pins.
An FPGA timestamps the edges against a free-running cycle counter, evaluates
declared contracts in hardware, and folds the record sequence into a hash chain
the firmware cannot reach. The host verifies the chain instead of trusting the
firmware.

## What the observer attests

For a run started by `arm`, and over a 1024 record window:

- the interval between successive events of a phase, in observer cycles, as a
  per-phase minimum and maximum
- phase order against a four state cyclic contract
- enter and exit pairing for four critical section groups, including a section
  left open at the end of the run
- a cycle budget per phase, counted in the same clock as the timestamps, plus a
tighter warning threshold whose crossings are counted separately
- the record window replays from the reported chain base to the reported chain
  head

The record is a function of the pins alone. The firmware has no path to the
counter, the contract logic, or the chain state.

## What it does not attest

The pins mean what the firmware says they mean. There is no program counter
probe, so the record covers the declared event stream, not the instruction
stream. Firmware that lies about which pin means "committed" is outside the
model. Firmware that drops, reorders, or overruns the declared sequence is
inside it, which is the failure this exists to catch.

## Record

Produced by one run of the gate on this tree.

view:      emulator
target:    verilator w_top (ECP5 RTL), host
toolchain: Verilator 5.048, cc, make
commit:    7496efd8d5271104da27d80aea6f98634942a858
command:   make -C labs/metasmile/execution-witness test
expected:  the bench, the verifier and the RTL agree on the capture, and the gate accepts within 10%
observed:  PASS cycles=4710; 1100 events, 1024 records; order 0, balance 0, deadline 0, open 0000; phases 16/16; ACCEPT ok
adapter:   witness
artifact:  record/capture.bin

Produced by one run of the gate on the board, with no external driver:

view:      silicon
target:    LFE5U-25F-6BG256C, w_top with SELFTEST=1
toolchain: Yosys 0.65, nextpnr-ecp5, ecppack, OpenOCD 0.12
commit:    1d4980a
command:   make jtag-selftest; witness arm; witness baseline; witness arm; witness verify --baseline --save record/selftest_1200.bin
expected:  the injector's events replay from chain base to chain head, and the gate accepts the second run within 10%
observed:  1200 events, 1024 records; order 0, balance 0, deadline 0, open 0000; phases 800/800; ACCEPT ok
adapter:   witness
artifact:  record/selftest_1200.bin

## Layout

```
rtl/w_top.v        capture, report, dump, request and response link
rtl/w_core.v       timestamps, intervals, contracts, commitment
rtl/w_ring.v       record store, one write port and two read ports
rtl/w_crc32.v      byte serial CRC32
rtl/w_uart_tx.v    8N1 transmitter
rtl/w_uart_rx.v    8N1 receiver
rtl/w_clock_probe.v  clock liveness probe, a square wave of one bit time
rtl/w_pins.lpf     ECP5 pin and clock constraints
sim/tb_witness.cpp deterministic bench, writes build/capture.bin
host/witness.c     wire codec, verdict, serial reader
tests/             codec and verdict vectors
firmware/esp32/    probe driver and a four phase scenario
tools/check_pins.py  ports, constraints, and firmware pins agree
tools/uart_probe.py  raw serial read, for a line that may be silent
tools/run_scenario.py  arm the observer, then start one bounded MCU run
tools/serial_port.py   the raw port both tools open
docs/protocol.md   byte layouts and the chain invariant
docs/board.md      pin map, wiring, and the timing budget
```

## Protocol at a glance

Request and response share one wire at 115200 8N1.

```
host -> witness   'P'                              report
host -> witness   'A'                              arm and clear
host -> witness   'R' start_hi start_lo n_hi n_lo  dump n records from slot start
```

The report is 160 bytes of fixed fields with a CRC32. The dump is a four byte
header, ten bytes per record, and a CRC32 over everything before it. Byte
layouts, field offsets, and the fold function are in `docs/protocol.md`.

## Reproduction

```
make lint     # verilator lint over the RTL, pins, and the container rules
make test     # bench, unit tests, then the standalone verifier on the capture
make synth    # yosys synth_ecp5, prints the resource count
make selftest # observer plus an event injector, for a board with no driver
make container-test   # the same lint and test inside the container
```

`make test` builds the RTL with Verilator, drives the pin stream, requests a
report and a full ring dump over the modelled link, checks every field against
the stimulus, and writes the same bytes to `build/capture.bin`. The verifier
then recomputes the chain in independent C and has to agree. The three
implementations of the fold, in RTL, in the bench, and in the verifier, meet on
unchanged bytes. A randomized stream is replayed against a reference model of the contract, and the two must agree on every aggregate in the report. The bench also checks the per-record flags, that `arm` clears the counters mid-run, and that two readouts of overlapping windows agree on the overlap.

The container is the toolchain, not a copy of the lab. Compose runs the
published `cad` stage of the toolbox (`ghcr.io/ssccsorg/osless/toolbox:cad`) and
mounts the topic read only, with build output in a named volume. The image
holds OSS CAD Suite: Verilator, Yosys, nextpnr-ecp5, and ecppack, plus a C
compiler and Python. `OSLESS_IMAGE` names a locally built stage when the toolbox
changes. Place and route stays on the host, because loading a bitstream needs
the board on the USB bus.

Synthesis of the observer on `synth_ecp5`, LFE5U-25F, Yosys 0.65:

| Cells | Count |
|---|---:|
| TRELLIS_FF | 3354 |
| LUT4 | 3837 |
| CCU2C | 389 |
| DP16KD | 10 |

That is about 16 percent of the logic and 18 percent of the block RAM of a 25k
device. The 128 bit report and the 1024 deep window dominate; the arithmetic is
small.

## The gate

`witness baseline` records the shape of a passing run: event counts, per phase
maximum, warning hits, and budget misses. Timestamps and the chain are left out
because they differ every run. `witness verify --baseline` then compares a new
run against it.

- event counts must match exactly, so a loop that ran fewer iterations fails
- order, balance, open section, and budget misses must be zero, with no tolerance
- per phase maximum and warning hits may move by the stated tolerance, 10 percent by default

The exit code is 0 or 1, which is the whole interface a CI step needs.

```
make -C labs/metasmile/execution-witness test
./labs/metasmile/execution-witness/build/witness baseline /dev/ttyUSB0 --out timing.json
./labs/metasmile/execution-witness/build/witness verify /dev/ttyUSB0 --baseline timing.json
```

`make test` runs that loop against the captured bench bytes, so the gate itself
is exercised on every run.

## What the numbers cannot say

Three claims get made about instruments of this kind. Two survive.

Observation is bounded, not free. A marker is one store to a GPIO register and a
few cycles of settle time, and the loop it measures includes that cost. It is
constant, so two builds are comparable, but an absolute budget has to be stated
with the markers on, or both builds measured with them off.

The window is total, not omniscient. Every edge the pins produce is recorded,
and the chain proves the record was not truncated or reordered on the way out.
An event that never reaches a pin is outside the record, and so is a pair of
edges closer than the synchroniser can resolve. The claim is no blind spot in
the declared event stream, which is narrower than every failure mode.

A gate does not need a percentile. Budget misses and warning hits are counted
exactly in fabric, so a run either crossed a threshold or it did not. A P99.9
figure would need a histogram, and it would estimate with bucket edges what the
counters already state exactly.

## Bring-up

Two boards and a common ground. The MCU drives the event pins, the ECP5 runs the
observer, and the host reads the observer's serial port. Pin assignments, the
clock, the wiring rules, and what the bench has confirmed are in
`docs/board.md`.

A board with no driver is not a blocked build. `make selftest` adds an event
injector to the observer and stops after a fixed number of events, so the capture
path, the ring, the chain, the dump, and the baseline gate all run on silicon
with exact figures. What that leaves unmeasured is the pins and the board that
drives them, and that board has to be a dedicated module: one that also drives
an actuator is not an event source.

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
- a cycle budget per phase, counted in the same clock as the timestamps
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

## Layout

```
rtl/w_top.v        capture, report, dump, request and response link
rtl/w_core.v       timestamps, intervals, contracts, commitment
rtl/w_ring.v       record store, one write port and two read ports
rtl/w_crc32.v      byte serial CRC32
rtl/w_uart_tx.v    8N1 transmitter
rtl/w_uart_rx.v    8N1 receiver
sim/tb_witness.cpp deterministic bench, writes build/capture.bin
host/witness.c     wire codec, verdict, serial reader
tests/             codec and verdict vectors
firmware/esp32/    probe driver and a four phase scenario
docs/protocol.md   byte layouts and the chain invariant
docs/board.md      pin map, wiring, and what is still unconfirmed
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
make lint     # verilator lint over the RTL
make test     # bench, unit tests, then the standalone verifier on the capture
make synth    # yosys synth_ecp5, prints the resource count
```

`make test` builds the RTL with Verilator, drives the pin stream, requests a
report and a full ring dump over the modelled link, checks every field against
the stimulus, and writes the same bytes to `build/capture.bin`. The verifier
then recomputes the chain in independent C and has to agree. The three
implementations of the fold, RTL, bench, and verifier, meet on unchanged bytes.

Synthesis of the observer on `synth_ecp5`, LFE5U-25F, Yosys 0.65:

| Cells | Count |
|---|---:|
| TRELLIS_FF | 3226 |
| LUT4 | 3644 |
| CCU2C | 389 |
| DP16KD | 10 |

That is about 15 percent of the logic and 18 percent of the block RAM of a 25k
device. The 128 bit report and the 1024 deep window dominate; the arithmetic is
small.

## Bring-up

Two boards and a common ground. The ESP32 drives the event pins, the ECP5 runs
the observer, and the host reads the observer's serial port. Pin assignments,
clock assumptions, and the wiring rules are in `docs/board.md`. The device and
the pin map are the only parts of the build that are not yet confirmed against
hardware.

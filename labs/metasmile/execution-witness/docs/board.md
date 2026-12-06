# Bring-up

## Device

LFE5U-25F-6BG256C on the iCESugar Pro. `DEVICE` in the Makefile selects the
part for place and route.

## Clock

The board drives a 25 MHz oscillator into P6. `CLK_HZ` defaults to 25 MHz, which
gives a baud divider of 217 at 115200 (a bit error of 0.006 percent) and a
timestamp unit of 40 ns.

The clock is measured rather than assumed. `make clock-probe` builds
`rtl/w_clock_probe.v`, a square wave of exactly one bit time at 115200, and
`make jtag-clock-probe` programs it. A host at 115200 reads a repeating byte
while the clock runs and a constant line when it does not, so the answer is
bytes on the wire and not a glance at an LED.

```
make clock-probe
make jtag-clock-probe
python3 tools/uart_probe.py /dev/cu.usbmodem3102 3
```

On the board in hand that reads 34574 bytes of `0x55` in three seconds, or 11524
bytes per second: one byte per ten bit times, at the expected baud. The divider
and the oscillator agree. `PROBE_CLK_SITE` moves the clock ball when another
ball is the candidate, and nothing else in the probe changes.

## Event pins

The ESP32 drives thirteen lines. The FPGA balls are the SODIMM edge pins, so the
breakout board exposes them under its own silkscreen.

| Signal | ESP32 GPIO | FPGA ball | SODIMM pin |
|---|---|---|---|
| `ev_strobe` | 25 | A8 | 41 |
| `ev_id[0]` | 5 | B8 | 49 |
| `ev_id[1]` | 6 | A7 | 51 |
| `ev_id[2]` | 14 | B7 | 57 |
| `ev_id[3]` | 12 | A6 | 59 |
| `ev_tag[0]` | 13 | B6 | 61 |
| `ev_tag[1]` | 15 | A5 | 63 |
| `ev_tag[2]` | 2 | B5 | 65 |
| `ev_tag[3]` | 4 | A4 | 67 |
| `ev_tag[4]` | 16 | B4 | 69 |
| `ev_tag[5]` | 17 | A3 | 71 |
| `ev_tag[6]` | 18 | B3 | 73 |
| `ev_tag[7]` | 7 | A2 | 75 |

The MCU is an ESP32-S3. Its GPIO26 to GPIO32 are the in-package flash bus and
GPIO19 and GPIO20 are native USB, which is why the two id bits and the last tag
bit sit on 5, 6 and 7 rather than on the balls a classic ESP32 would use.
`tools/check_pins.py` rejects a probe pin on the flash bus, on native USB, or on
a strapping pin before place and route ever sees the map.

## Link pins

| Signal | FPGA ball | Connects to |
|---|---|---|
| `clk` | P6 | 25 MHz oscillator |
| `uart_txd` | B9 | iCELink USB serial, host receive |
| `uart_rxd` | A9 | iCELink USB serial, host transmit |
| `rst_n` | B2 | pulled up in fabric; ground to reset |
| `led0` | A12 | on-board LED, link active |
| `led1` | C1 | spare, activity |
| `led2` | C2 | spare, any violation |

`tools/check_pins.py` compares `rtl/w_pins.lpf`, the `w_top` ports, and the
firmware pin map, and fails the lint step on any disagreement.

## Wiring

Common ground between the two boards is the first thing that goes wrong. Event
lines carry 3.3 V logic. A 220 ohm series resistor at the FPGA end limits current
during contention and slows the edge enough to keep ground bounce out of the
timestamp. Keep the leads short.

## Timing

The observer synchronises each input through two flops at 25 MHz, so a level
resolves after 80 ns. The firmware sets the payload, holds 1 us, raises the
strobe, holds 1 us, then lowers it. That is about twelve observer clocks of
margin on each side of the edge.

A marker is not free. Four events per loop cost about 9 us of the 80 us budget
for phase 1, so the budget is stated with the markers on. Two builds compared on
the same firmware carry the same cost.

## Build

```
make synth       # netlist and resource count, no pins
make pins        # ports, constraints, and firmware pins agree
make bitstream   # place and route, then ecppack (needs nextpnr-ecp5)
make jtag        # SVF through OpenOCD and CMSIS-DAP (verified on the bench)
make program     # copy the bitstream to the mounted iCELink disk
make clock-probe # the clock liveness probe bitstream
make jtag-clock-probe   # program that probe instead of the observer
make selftest    # observer plus the event injector, 1200 events per run
make jtag-selftest      # program that build
```

`make bitstream` prints the nextpnr timing report and writes
`build/witness.bit`. `make jtag` is the working programming path here:
OpenOCD drives the ECP5 over CMSIS-DAP, with the tap fixed at 8 bit IR and
IDCODE `0x41111043`.

The MCU firmware is an ESP-IDF project. The target is the module you flash:

```
cd firmware/esp32
idf.py set-target esp32s3
idf.py build
idf.py -p /dev/tty.wchusbserial* flash
```

## Event source

The MCU has to be a dedicated board. A flight controller, or anything else that
drives an actuator, is not an event source: a tool that toggles the pins of a
vehicle is a command to the vehicle. `firmware/esp32` is written for a module
that exists only for this lab, and a board that does anything else stays off
this link.

## Run

Two event sources exist, and in both cases the host arms the observer before
the first event, so a run starts at phase 0.

`rtl/w_top.v` carries an injector that is off in the shipped bitstream. With
`SELFTEST` set it emits one event every 200 cycles, phases 0 to 3 in order,
tags counting loops, and stops after `SELFTEST_EVENTS`. The cadence keeps every
interval inside the declared budgets, so the expected figures are exact and a
deviation is a fault rather than a sampling difference.

```
make selftest
make jtag-selftest
./build/witness arm /dev/cu.usbmodem*
./build/witness baseline /dev/cu.usbmodem* --out build/timing.json
./build/witness arm /dev/cu.usbmodem*
./build/witness verify /dev/cu.usbmodem* --baseline build/timing.json
```

With an external MCU, `run_scenario.py` arms the observer and then starts a
bounded run on the module, which prints four events per loop:

```
python3 tools/run_scenario.py /dev/cu.usbmodem* /dev/tty.wchusbserial*
./build/witness verify /dev/cu.usbmodem*
```

`run_scenario.py` sends `A` and waits for the `0x06` acknowledgement, then sends
`G` to the MCU and waits for its `run:` line. Opening a USB serial port asserts
DTR and RTS, which an auto reset circuit reads as reset plus boot select, so the
tool releases both lines before it talks.

At boot the MCU prints `probe ready` with a readback of all thirteen pads while
they are driven high and then low. A pad that cannot read back what it drives is
a firmware or part fault; a pad that reads back correctly and still produces no
event at the observer is a wire, a ground, or a ball name.

The iCELink disk path is kept but does not work on macOS 15. This DAPLink build
rejects the write order the host produces and leaves `File sent out of order by
PC` in `FAIL.TXT`. Use `make jtag`. On Linux the observer is `/dev/ttyACM*`.

On macOS the observer's serial is the DAPLink CDC, `/dev/cu.usbmodem*`. The
CH340 port, `/dev/cu.wchusbserial*`, belongs to the ESP32 console and must not
be handed to the host tool.

## Sources

Pin sites come from the vendor repository, `wuxx/iCESugar-pro`: `src/25F` for the
clock (P6) and the iCELink UART (B9, A9), and `schematic/README.md` for the
SODIMM edge table. The ball names are fixed by the package; the header labels on
a particular breakout are not, so confirm them once with a blink and a meter.

## Bring-up status

Verified against the board in hand:

- JTAG reaches the ECP5: IDCODE `0x41111043`, 8 bit IR.
- `make jtag` programs a design through OpenOCD and CMSIS-DAP, 618 commands, 0 errors.
- The 25 MHz oscillator on P6 runs. The clock probe returns `0x55` at 11524 bytes per second, which is 115240 bits per second.
- A loopback design that ties `uart_txd` to `uart_rxd` returns every byte it is sent, so the iCELink CDC and the B9/A9 pair are correct.
- `rst_n` on B2 reads high through the internal pull-up.
- The observer answers `P` with a 160 byte report whose CRC and chain replay, and it answers a non empty window request with a dump frame. With no events recorded the verdict is `ACCEPT: ok` and the chain equals the empty ring seed.
- The observer places and routes at 47.71 MHz against a 25 MHz target.
- The self test runs on silicon. With the injector armed, the report reads 1200 events, a 1024 record window from chain base to chain head, an interval of 800 observer cycles in every phase, and no order, balance, or deadline violation. The verdict is `ACCEPT: ok`.
- Two self-test runs produce the same chain, so the commitment is a function of the event stream and the arm, not of the run.
- `witness baseline` records that run and `witness verify --baseline` passes against it on the board.

Open:

- The pins. Everything after an event pin is measured on silicon, and the path from an external driver to an event ball is measured by nothing. The firmware and the map above exist for a dedicated ESP32-S3 module; the pad readback in `probe ready` is the first discriminator once one is wired, and one line at a time identifies which ball sits behind each header label.

## Not yet measured

Ground offset between the two boards is a wiring property, not a design property,
and it has to be measured on the bench.

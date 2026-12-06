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
| `ev_id[0]` | 26 | B8 | 49 |
| `ev_id[1]` | 27 | A7 | 51 |
| `ev_id[2]` | 14 | B7 | 57 |
| `ev_id[3]` | 12 | A6 | 59 |
| `ev_tag[0]` | 13 | B6 | 61 |
| `ev_tag[1]` | 15 | A5 | 63 |
| `ev_tag[2]` | 2 | B5 | 65 |
| `ev_tag[3]` | 4 | A4 | 67 |
| `ev_tag[4]` | 16 | B4 | 69 |
| `ev_tag[5]` | 17 | A3 | 71 |
| `ev_tag[6]` | 18 | B3 | 73 |
| `ev_tag[7]` | 19 | A2 | 75 |

GPIO16 and GPIO17 are PSRAM lines on WROVER modules. Use a WROOM, or move those
two tag bits before wiring. GPIO12 is a strapping pin; it is an input at reset,
so the strap is unaffected, but confirm the flash voltage of your module.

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
```

`make bitstream` prints the nextpnr timing report and writes
`build/witness.bit`. `make jtag` is the working programming path here:
OpenOCD drives the ECP5 over CMSIS-DAP, with the tap fixed at 8 bit IR and
IDCODE `0x41111043`.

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

Open:

- No event source. The report reads zero events because nothing drives the event pins yet. The device on the CH340 port identifies as an ESP32-S3 (`ESP-ROM:esp32s3-20210327`) and carries unrelated firmware, while `firmware/esp32` targets a classic ESP32: it includes `esp32/rom/gpio.h`, and its map puts `ev_id[0]` and `ev_id[1]` on GPIO26 and GPIO27, which are SPI flash pins on an S3. Whether that board is the one wired to the event pins is not established, and the pin map has to be restated for whichever part drives them.

## Not yet measured

Ground offset between the two boards is a wiring property, not a design property,
and it has to be measured on the bench.

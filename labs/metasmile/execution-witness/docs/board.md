# Bring-up

## Device

The observer is written for an ECP5. The build defaults to `--25k` with speed
grade 6, which matches an LFE5U-25F. Confirm the part on the board; the synthesis
target is a Makefile variable (`DEVICE`), so a different device is one line.

There is no place and route in the local build. `nextpnr-ecp5` is not installed,
so `make synth` stops at a netlist plus a resource report. Programming the board
needs `nextpnr-ecp5`, `ecppack`, and a constraint file assigning the pins below.

## Clock

`w_top` takes `CLK_HZ` and `BAUD`. The divider is `CLK_HZ / BAUD`, so the clock
has to be known before the bitstream is built. The default is 48 MHz, which
gives a divider of 416 and a bit error under 0.1 percent at 115200. If the board
runs another oscillator, change `CLK_HZ` in `rtl/w_top.v` or override it at
elaboration.

The timestamp unit is one clock of this oscillator. A 48 MHz clock resolves
20.8 ns.

## Pins

Thirteen outputs from the ESP32, one serial pair, and ground.

| Signal | Direction | Width |
|---|---|---|
| `ev_strobe` | ESP32 to FPGA | 1 |
| `ev_id` | ESP32 to FPGA | 4 |
| `ev_tag` | ESP32 to FPGA | 8 |
| `uart_rxd` | host to FPGA | 1 |
| `uart_txd` | FPGA to host | 1 |

The firmware pin map is in `firmware/esp32/main/witness_probe.h`. Mirror it in
the board constraint file when the board is known.

## Wiring

Common ground between the boards is not optional, and it is the first thing that
goes wrong. Event lines carry 3.3 V logic; a 220 ohm series resistor at the
FPGA end limits the current during contention and slows the edge enough to keep
the ground bounce out of the timestamp. Keep the leads short. The observer
synchronises every input through two flip flops, so a slow edge costs latency,
not correctness.

The strobe must stay high for at least two observer clocks and the payload must
be stable before the rising edge and after the falling edge. The driver holds
the payload around the pulse, so this holds as long as the strobe width is one
microsecond or more at 48 MHz.

## Limits

An event arriving less than two observer clocks after the previous one can be
missed, and consecutive events closer than the ring read latency disturb the
base chain. Both are far below the rate a GPIO driven marker can produce.

## Unconfirmed

The device part number and the pin assignment both need confirmation against the
board in hand. Everything else in the build, the bench, the verifier, and the
synthesis report, runs without them.

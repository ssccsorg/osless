# synth/ice40

Builds an iCE40 bitstream from Verilog sources and one PCF.

Needs `yosys`, `nextpnr-ice40`, `icetime`, and `icepack`. The device, package, frequency, constraint file, and parameters are the caller's, so this file names no board and no pin.

```
build.sh --source rtl/a.v --source rtl/top.v --top top \
         --constraint board.pcf --device up5k --package sg48 --freq 12 \
         --out out
```

`--source` repeats. `--param NAME=VALUE` repeats and becomes a `chparam` before synthesis. `--name` sets the output stem and defaults to the top module.

Writes `NAME.json`, `NAME.asc`, `NAME.bin`, `NAME.timing.txt`, `synth.log`, and `pnr.log` under `--out`, then prints the bitstream size and the nextpnr timing and utilisation lines.

It does not choose pins, run a testbench, recover a placed netlist, or program the part. Pairs with `flash/icesprog` for a programmer that writes the bitstream.

# synth/ecp5

Builds an ECP5 bitstream from Verilog sources and one LPF.

Needs `yosys`, `nextpnr-ecp5`, and `ecppack`. The device, package, speed, frequency, constraint file, and parameters are the caller's, so this file names no board and no pin.

```
build.sh --source rtl/a.v --source rtl/top.v --top top \
         --constraint board.lpf --device 25k --package CABGA256 --speed 6 \
         --freq 25 --out out
```

`--source` repeats. `--param NAME=VALUE` repeats and becomes a `chparam` before synthesis. `--name` sets the output stem and defaults to the top module.

Writes `NAME.json`, `NAME.config`, `NAME.bit`, `synth.log`, and `pnr.log` under `--out`, then prints the bitstream size and the nextpnr timing and utilisation lines.

It does not choose pins, run a testbench, recover a placed netlist, or program the part. Pairs with `flash/icesprog` for a programmer that writes the bitstream.

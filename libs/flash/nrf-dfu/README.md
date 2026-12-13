# flash/nrf-dfu

Writes a firmware image over a Nordic bootloader's serial DFU interface.

Needs `adafruit-nrfutil` and `perl`. `NRFUTIL` overrides the tool's name. The image carries the
tool; on a host it is `~/.local/bin/adafruit-nrfutil`.

```
dfu.sh --port P --package app.zip
dfu.sh --port P --hex app.hex --dev-type 0x0052
```

Takes the port and the device type the part reports, which the package must carry, together with
either a built package or a hex to package here. `--sd-req` passes a SoftDevice requirement through
and is omitted otherwise. `--wait` holds until the port appears, for a board whose bootloader is
entered by hand. `--timeout` bounds the exchange at 300 seconds by default.

The write counts as done only when the tool prints `Device programmed.`. A refused exchange is
reported on stdout with a zero exit code, so the exit code alone would call a refusal a success.

It does not build the image, resolve the port, or read the part back. The port comes from
`identity/device`, what the board says after the boot comes from `console`, and `uf2.py` carries
the same image over the bootloader's mass storage when no serial link is wanted.

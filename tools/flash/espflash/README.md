# flash/espflash

Flashes an ELF and, optionally, a region, through `espflash`.

Needs `espflash`, which is in the image and was checked against 4.7.0. Takes a port, a chip, an ELF,
and optionally `--erase AT:LEN` and `--write AT:BIN`. The erase runs with `--after no-reset`, so the board stays in
the bootloader and the write boots it. It does not choose the port, build the ELF, or read the
console.

Pairs with `identity/device` for the port and with `console` to read the boot that follows.

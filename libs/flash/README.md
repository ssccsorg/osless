# flash

Writes an image to a part over one transport.

- `swd/` drives memory through an OpenOCD probe.
- `espflash/` writes an ESP32 over its serial bootloader.
- `icesprog/` writes through an iCESugar programmer, releases the part, and can read its answer.
- `ice40up5k/` writes and releases an iCE40 part through the same programmer.
- `uf2.py` packs flat binaries into the blocks a UF2 bootloader accepts.
- `nrf-dfu/` writes a package over a Nordic bootloader's serial DFU interface.

A unit knows its transport, not the board. The pins, port, chip, and addresses are the caller's.

Pairs with `console` for the boot that follows, and with `identity/device` for the port or drive.

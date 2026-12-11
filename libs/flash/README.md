# flash

Packs flat binaries into UF2 blocks.

Needs python3 and nothing else. Takes `address:path` pairs and writes one `.uf2`. It does not flash
a board or find a drive. Copying the file onto the bootloader's volume is the step after.

Pairs with `console` to read the boot that follows.

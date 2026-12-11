# gpio/icesprog

Drives and reads the pins of an iCESugar programmer.

Needs `icesprog` and `perl`, both in the toolbox image: `icesprog` ships with OSS CAD Suite.
Outside the image, put it on `PATH`; the version checked on hardware is 1.1b. Takes one pin and a level to drive, or
one pin to
read, and prints the level it read on stdout with the programmer's own line on stderr:

```
--drive PB7:1
--read PA13
```

`-g` addresses the programmer's pins, not the target's. A level read here is the target's answer
only because of the wiring, so the unit prints the number and leaves the meaning to the caller. It
does not load a bitstream, name a pin, or interpret a level.

Pairs with `flash/ice40up5k`, which loads the design these pins belong to.

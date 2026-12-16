# flash/icesprog

Writes a bitstream through an iCESugar programmer, releases the part, and reads one pin as its answer.

Needs `icesprog` and `perl`, both in the toolbox image: `icesprog` ships with OSS CAD Suite. The reset and verdict pins are the caller's, so this file names no board and no part.

```
flash.sh --bitstream design.bit --reset PB7 --settle 6 --verdict PA13
```

The bitstream is written first. `--reset` drives the pin low, holds it a second, and drives it high, which is how the programmer releases the part into the image it just wrote. `--settle` waits after the release. `--verdict` puts the pin in input mode, reads it, and prints the level on stdout with the programmer's own line on stderr.

A read that follows `--reset` without `--settle` can catch a part that has not answered yet, so the wait is the caller's number rather than a guess here.

It does not choose the pins, build the bitstream, or interpret the level. Pairs with `synth/ecp5` or `synth/ice40` for the bitstream, and with `gpio/icesprog` for a pin the run reads on its own.

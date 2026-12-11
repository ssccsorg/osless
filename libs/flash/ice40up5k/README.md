# flash/ice40up5k

Writes a bitstream into an iCE40 part through the programmer on the board.

Needs `icesprog` and `perl`. `perl` is in the image. `icesprog` is not, so a lab builds it from the
programmer's own source and states which commit; the version checked here is 1.1b. Takes a bitstream
and, when the caller wants the
part released into it, the pin the programmer holds the part in reset with, plus the settle the
part needs before it answers:

```
--bitstream FILE        write the bitstream
--reset PIN             drive PIN low, hold a second, drive it high
--settle SECONDS        wait after the release, default 0
```

The write is the configuration load this programmer performs. Whether that configuration outlives a
power cut is the part's own question, and the caller states which it needs.

It does not choose the programmer, build the bitstream, or read the part's pins.

Pairs with `gpio/icesprog` to read what the loaded design answers, and with `console` for a design
that carries a UART.

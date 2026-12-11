# console

Reads a board's console across a reset.

Needs python3 and a serial port. Takes a port path and a duration, and writes the bytes it read to
stdout. It does not choose the port, assert reset itself, or parse what it reads.

Pairs with `power` for a cold start, and with any flasher that leaves the board running.

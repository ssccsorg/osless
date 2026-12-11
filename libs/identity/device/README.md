# identity/device

Finds the serial port and the mass storage a board is on, by USB identity.

Needs python3. macOS reads `ioreg`, Linux reads `/sys`. The board table is the caller's, not this
unit's:

```
{"board-a": ["303a:1001", "10c4:ea60"], "board-b": ["0483:374b"]}
```

Takes a table and a board name and prints the port, or fails when two devices match and the choice
would be a guess. It does not open the port, flash anything, or hold a port name.

Pairs with `power` to cut the port carrying the same identity, and with `console` or a flasher to
use the port it found.

# power

Cuts and restores a hub port's power, finding the port by the device on it.

Needs `uhubctl` and `sudo -n`. Takes a USB identity and a duration, and prints the hub and port it
chose. It does not switch a hub that cannot switch, and it does not touch the device directly.

Pairs with `console` to watch a boot from a cold start.

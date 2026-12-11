# flash/swd

Writes and reads target memory through an OpenOCD probe over SWD.

Needs `openocd` and `perl`. `perl` is in the image. `openocd` is in the image on a Linux host; on
macOS the container cannot reach the probe, so it runs on the host and was checked against 0.12.0.
Takes the interface and target configuration by name
(`stlink.cfg`, `stm32f7x.cfg`, or a path), the probe's USB serial when more than one probe is
attached, and exactly one operation:

```
--program FILE          write an ELF, verify it, restart into it
--erase AT:LEN          stop the core, erase a region, restart
--dump AT:LEN:FILE      stop the core, read a region, resume
```

`--program` fails when the probe did not verify what it wrote, so a write that did not land fails
here rather than in the boot that follows.

`--erase` restarts because erasing a flash region under a running core is a race, and a caller that
erases is asking the next boot to see the change.

`--dump` resumes, leaving the target where it found it. It reads no meaning out of the bytes.

Each step is bounded by `--timeout`, default 180 seconds, because a probe call that never returns
holds the adapter for every step after it.

It prints the device id when the probe reports one, and one line naming what it did. It does not
choose the probe, build the image, or interpret the bytes it reads.

Pairs with `identity/device` to find the console port after a write, and with `console` to read the
boot that follows. The probe serial, when it is needed, is the USB serial number a caller reads from
the same USB tree it resolved the board in.

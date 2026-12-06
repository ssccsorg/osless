# Labs

One directory per person or group, and one directory per topic inside it.

```
labs/<lab>/<topic>/
```

The topic directory is the unit of ownership. Whoever starts it introduces the
work in its own `README.md`, in their own words, and answers for it.

Shared material lives in `libs/`, one directory per function.

Names sort lexicographically, so there is no numbering to maintain and a new
directory never collides with an old one. Recency is not encoded in the name; the
commit history carries it.

## Record format

```
target:    qemu-riscv64-virt
toolchain: riscv64-unknown-elf-gcc 14.2.0
commit:    <sha>
command:   make run
expected:  jumps to 0x80000000 and prints "ok" on uart0
observed:  jumps to 0x80000000; hangs before uart init
```

Keep the failure in the record. A wrong answer with the exact point of failure
saves the next reader more time than a clean result.

## Builds

A lab's build reads only from its own directory. Nothing outside it is an input,
so a change elsewhere cannot silently alter a result. What a lab needs from
`libs/` it copies in and cites. What it runs from `libs/gates` it does not copy:
a verdict cites the gate commit and the lab commit, so two labs compare without
sharing a build.

## Target contract

A record is portable when the target assumptions are written down.

| Field | What helps others run it |
|---|---|
| target | board name, MCU or CPU, or emulator machine |
| entry | reset address, initial stack, execution mode |
| memory | ROM, RAM, and flash layout, load and link addresses |
| peripherals | UART, clocks, interrupts, MMIO bases used |
| build | toolchain version, flags, exact run command |
| behavior | what happens on boot or failure, expected against observed |

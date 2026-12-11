# Pair

A fixture that states two views of one topic: the same contract, run on an
emulator and on a board.

view:      emulator
verdict:   pass
target:    qemu-riscv64-virt
toolchain: riscv64-unknown-elf-gcc 14.2.0
commit:    abc123
command:   make run
expected:  prints ok on uart0
observed:  prints ok on uart0

The same contract, on a board with no driver:

view:      silicon
target:    LFE5U-25F-6BG256C
toolchain: Yosys 0.65
commit:    1d4980a
command:   make jtag-selftest
expected:  the injector's events replay from chain base to chain head
observed:  1200 events, 1024 records; ACCEPT ok

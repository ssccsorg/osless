# One

A fixture that states a record.

target:    qemu-riscv64-virt
toolchain: riscv64-unknown-elf-gcc 14.2.0
commit:    abc123
command:   make run
expected:  prints ok on uart0
observed:  hangs before uart init

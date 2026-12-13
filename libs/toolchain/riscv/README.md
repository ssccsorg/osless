# toolchain/riscv

Resolves the RISC-V compiler, the ISA simulator, and the proxy kernel.

Needs `riscv64-unknown-elf-gcc`, `spike`, and `pk`, all in the toolbox image. Spike and pk are built from pinned revisions; the compiler comes from Debian.

```
RISCV_GCC=/opt/x/bin/riscv64-unknown-elf-gcc resolve.sh gcc
resolve.sh spike
resolve.sh pk
```

Prints the path on stdout and fails when the tool is absent. `RISCV_GCC`, `SPIKE`, and `PK` override the name or the path, so a host that carries them elsewhere names them once. The pk fallback is the target prefix the source install writes, `/usr/local/riscv64-unknown-elf/bin/pk`, because that directory is not always on `PATH`.

It does not build a toolchain, choose an ISA, or run a test. The caller's Makefile names the target, the architecture, and the flags. Pairs with `console` for the output a run prints and with a lab's own simulation target.

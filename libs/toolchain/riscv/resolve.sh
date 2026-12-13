#!/bin/sh
# Resolve the RISC-V compiler, simulator, and proxy kernel.
#
#   resolve.sh gcc|spike|pk
#
# RISCV_GCC, SPIKE, and PK override the name or the path. The toolbox image puts
# all three on PATH; a host that carries them elsewhere sets the override.
set -eu

case "${1:-}" in
    gcc) name=${RISCV_GCC:-riscv64-unknown-elf-gcc} ;;
    spike) name=${SPIKE:-spike} ;;
    pk) name=${PK:-pk} ;;
    *) echo "usage: resolve.sh gcc|spike|pk" >&2; exit 2 ;;
esac

if command -v "$name" >/dev/null 2>&1; then
    command -v "$name"
    exit 0
fi

# pk installs under the target prefix, which is not always on PATH.
if [ "$1" = pk ] && [ -f /usr/local/riscv64-unknown-elf/bin/pk ]; then
    printf '%s\n' /usr/local/riscv64-unknown-elf/bin/pk
    exit 0
fi

echo "riscv: $name is not on PATH" >&2
exit 1

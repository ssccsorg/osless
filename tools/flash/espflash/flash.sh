#!/bin/sh
# Flash an ELF and, optionally, a region, through espflash.
#
#   flash.sh --port P --chip C --elf FILE
#   flash.sh --port P --chip C --elf FILE --erase 0x400000:0x40000 --write 0x400000:data.bin
#
# The erase runs with --after no-reset, so the board stays in the bootloader and the write that
# follows is the one that boots it. Without that, the erase starts the old image and the write
# races the boot.
set -eu

port=
chip=
elf=
erase=
write=

while [ "$#" -gt 0 ]; do
    case "$1" in
        --port) port=$2; shift 2 ;;
        --chip) chip=$2; shift 2 ;;
        --elf) elf=$2; shift 2 ;;
        --erase) erase=$2; shift 2 ;;
        --write) write=$2; shift 2 ;;
        *) echo "flash: unknown argument $1" >&2; exit 2 ;;
    esac
done

if [ -z "$port" ] || [ -z "$chip" ] || [ -z "$elf" ]; then
    echo "usage: flash.sh --port P --chip C --elf FILE [--erase AT:LEN] [--write AT:BIN]" >&2
    exit 2
fi

espflash flash --chip "$chip" --port "$port" "$elf" >/dev/null

if [ -n "$erase" ]; then
    espflash erase-region --chip "$chip" --port "$port" --after no-reset \
        "${erase%:*}" "${erase#*:}" >/dev/null
fi

if [ -n "$write" ]; then
    espflash write-bin --chip "$chip" --port "$port" "${write%:*}" "${write#*:}" >/dev/null
fi

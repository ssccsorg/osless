#!/bin/sh
# Drive a target's memory through an OpenOCD probe over SWD.
#
#   flash.sh --interface stlink.cfg --target stm32f7x.cfg --program image.elf
#   flash.sh --interface stlink.cfg --target stm32f7x.cfg --erase 0x080c0000:0x40000
#   flash.sh --interface stlink.cfg --target stm32f7x.cfg --dump 0x080c0000:0x40000:region.bin
#
# The interface and target names are the caller's. This file knows no part.
set -eu

interface=
target=
serial=
program=
erase=
dump=
timeout=180

while [ "$#" -gt 0 ]; do
    case "$1" in
        --interface) interface=$2; shift 2 ;;
        --target) target=$2; shift 2 ;;
        --serial) serial=$2; shift 2 ;;
        --program) program=$2; shift 2 ;;
        --erase) erase=$2; shift 2 ;;
        --dump) dump=$2; shift 2 ;;
        --timeout) timeout=$2; shift 2 ;;
        *) echo "swd: unknown argument $1" >&2; exit 2 ;;
    esac
done

if [ -z "$interface" ] || [ -z "$target" ]; then
    echo "usage: flash.sh --interface IF --target T (--program FILE | --erase AT:LEN | --dump AT:LEN:FILE)" >&2
    echo "       [--serial PROBE] [--timeout SECONDS]" >&2
    exit 2
fi

steps=0
[ -n "$program" ] && steps=$((steps + 1))
[ -n "$erase" ] && steps=$((steps + 1))
[ -n "$dump" ] && steps=$((steps + 1))
if [ "$steps" -ne 1 ]; then
    echo "swd: give exactly one of --program, --erase, --dump" >&2
    exit 2
fi

# A bare name is a configuration the OpenOCD installation carries; anything with a separator is a
# path the caller owns.
cfg() {
    case "$1" in
        */*) printf '%s' "$1" ;;
        *) printf '%s/%s' "$2" "$1" ;;
    esac
}
if_cfg=$(cfg "$interface" interface)
tgt_cfg=$(cfg "$target" target)

# A probe step that never returns holds the adapter for every step after it, so each is bounded.
run() {
    if [ -n "$serial" ]; then
        perl -e 'alarm shift; exec @ARGV' "$timeout" openocd \
            -f "$if_cfg" -f "$tgt_cfg" -c "adapter serial $serial" "$@"
    else
        perl -e 'alarm shift; exec @ARGV' "$timeout" openocd \
            -f "$if_cfg" -f "$tgt_cfg" "$@"
    fi
}

log=$(mktemp "${TMPDIR:-/tmp}/swd.XXXXXX")
trap 'rm -f "$log"' EXIT

fail() {
    tail -20 "$log" >&2
    echo "swd: $1" >&2
    exit 1
}

if [ -n "$program" ]; then
    [ -f "$program" ] || { echo "swd: no image at $program" >&2; exit 1; }
    run -c "program $program verify reset exit" >"$log" 2>&1 || fail "the probe did not program $program"
    grep -q 'Verified OK' "$log" || fail "the probe wrote $program without verifying it"
    message="programmed $program, verified, and restarted into it"
elif [ -n "$erase" ]; then
    at=${erase%%:*}
    len=${erase#*:}
    [ "$at" != "$erase" ] || { echo "swd: --erase takes AT:LEN" >&2; exit 2; }
    run -c "init; halt; flash erase_address $at $len; reset run; shutdown" >"$log" 2>&1 \
        || fail "the region at $at did not erase"
    message="erased $len bytes at $at and restarted"
else
    at=${dump%%:*}
    rest=${dump#*:}
    len=${rest%%:*}
    out=${rest#*:}
    if [ -z "$out" ] || [ "$out" = "$rest" ]; then
        echo "swd: --dump takes AT:LEN:FILE" >&2
        exit 2
    fi
    run -c "init; halt; dump_image $out $at $len; resume; shutdown" >"$log" 2>&1 \
        || fail "the probe did not read $len bytes at $at"
    [ -s "$out" ] || fail "the probe wrote no bytes to $out"
    message="read $len bytes at $at into $out"
fi

# The probe reads this out of the silicon before any of the target's code runs, so a caller can
# compare it with what the target prints about itself.
devid=$(LC_ALL=C awk '/device id = /{ print $NF; exit }' "$log")
[ -n "${devid:-}" ] && echo "swd: device id $devid"
echo "swd: $message"

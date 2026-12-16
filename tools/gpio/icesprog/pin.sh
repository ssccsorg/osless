#!/bin/sh
# Drive and read a programmer's own GPIO pins.
#
#   pin.sh --drive PB7:1
#   pin.sh --read PA13
#
# `-g` addresses the programmer's pins, not the target's. They meet at the wiring, so a level read
# here is the target's answer only because of how the two are connected.
set -eu

drive=
read=
timeout=60

while [ "$#" -gt 0 ]; do
    case "$1" in
        --drive) drive=$2; shift 2 ;;
        --read) read=$2; shift 2 ;;
        --timeout) timeout=$2; shift 2 ;;
        *) echo "pin: unknown argument $1" >&2; exit 2 ;;
    esac
done

if [ -n "$drive" ] && [ -n "$read" ]; then
    echo "pin: give --drive or --read, not both" >&2
    exit 2
fi
if [ -z "$drive" ] && [ -z "$read" ]; then
    echo "usage: pin.sh (--drive PIN:LEVEL | --read PIN)" >&2
    exit 2
fi

# A programmer call that never returns holds the adapter for every call after it.
run() {
    perl -e 'alarm shift; exec @ARGV' "$timeout" icesprog "$@"
}

if [ -n "$drive" ]; then
    pin=${drive%%:*}
    level=${drive#*:}
    case "$level" in
        0|1) : ;;
        *) echo "pin: --drive takes PIN:0 or PIN:1" >&2; exit 2 ;;
    esac
    [ "$pin" != "$drive" ] || { echo "pin: --drive takes PIN:LEVEL" >&2; exit 2; }
    run -g "$pin" -m out >/dev/null 2>&1 || {
        echo "pin: the programmer did not put $pin in output mode" >&2
        exit 1
    }
    run -g "$pin" -w "$level" >/dev/null 2>&1 || {
        echo "pin: the programmer did not drive $pin to $level" >&2
        exit 1
    }
    echo "pin: $pin is $level"
    exit 0
fi

run -g "$read" -m in >/dev/null 2>&1 || {
    echo "pin: the programmer did not put $read in input mode" >&2
    exit 1
}
answer=$(run -g "$read" -r 2>&1) || {
    echo "pin: the programmer did not read $read" >&2
    exit 1
}
printf '%s\n' "$answer" >&2

level=$(printf '%s\n' "$answer" | sed -n 's/.*return \([0-9][0-9]*\).*/\1/p' | head -n 1)
[ -n "${level:-}" ] || { echo "pin: the programmer answered no level for $read" >&2; exit 1; }
printf '%s\n' "$level"

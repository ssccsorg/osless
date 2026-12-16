#!/bin/sh
# Write a bitstream through an iCESugar programmer, release the part, and read
# one pin as its answer.
#
#   flash.sh --bitstream FILE [--reset PIN] [--settle SECONDS] [--verdict PIN]
#
# The pins are the caller's. This file knows no board and no part.
set -eu

bitstream=
reset=
settle=0
verdict=
timeout=120

usage() {
    echo "usage: flash.sh --bitstream FILE [--reset PIN] [--settle SECONDS] [--verdict PIN] [--timeout SECONDS]" >&2
    exit 2
}

fail() {
    echo "icesprog: $1" >&2
    exit 1
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --bitstream) [ "$#" -ge 2 ] || usage; bitstream=$2; shift 2 ;;
        --reset) [ "$#" -ge 2 ] || usage; reset=$2; shift 2 ;;
        --settle) [ "$#" -ge 2 ] || usage; settle=$2; shift 2 ;;
        --verdict) [ "$#" -ge 2 ] || usage; verdict=$2; shift 2 ;;
        --timeout) [ "$#" -ge 2 ] || usage; timeout=$2; shift 2 ;;
        *) echo "icesprog: unknown argument $1" >&2; usage ;;
    esac
done

[ -n "$bitstream" ] || usage
[ -f "$bitstream" ] || fail "no bitstream at $bitstream"
command -v icesprog >/dev/null 2>&1 || fail "icesprog is not on PATH"
command -v perl >/dev/null 2>&1 || fail "perl is not on PATH"

# A programmer call that never returns holds the adapter for every call after
# it, so each one is bounded.
run() {
    perl -e 'alarm shift; exec @ARGV' "$timeout" icesprog "$@"
}

run -w "$bitstream" >/dev/null 2>&1 || fail "the programmer did not write $bitstream"
echo "icesprog: wrote $bitstream"

if [ -n "$reset" ]; then
    # The mode is set once and the part keeps it, and -m and -w are exclusive
    # in one call, so the release is three calls.
    run -g "$reset" -m out >/dev/null 2>&1 || fail "the programmer did not put $reset in output mode"
    run -g "$reset" -w 0 >/dev/null 2>&1 || fail "the programmer did not drive $reset low"
    sleep 1
    run -g "$reset" -w 1 >/dev/null 2>&1 || fail "the programmer did not drive $reset high"
    echo "icesprog: released $reset"
fi

case "$settle" in
    0|'') : ;;
    *) sleep "$settle" ;;
esac

if [ -n "$verdict" ]; then
    run -g "$verdict" -m in >/dev/null 2>&1 || fail "the programmer did not put $verdict in input mode"
    answer=$(run -g "$verdict" -r 2>&1) || fail "the programmer did not read $verdict"
    printf '%s\n' "$answer" >&2
    level=$(printf '%s\n' "$answer" | sed -n 's/.*return \([0-9][0-9]*\).*/\1/p' | head -n 1)
    [ -n "${level:-}" ] || fail "the programmer answered no level for $verdict"
    printf '%s\n' "$level"
fi

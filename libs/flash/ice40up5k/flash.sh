#!/bin/sh
# Load a bitstream into an iCE40 through its programmer.
#
#   flash.sh --bitstream design.bit
#   flash.sh --bitstream design.bit --reset PB7 --settle 6
#
# The bitstream is written first. --reset then pulses a line low and high, which is how the
# programmer releases the part into the image it just wrote. The part configures on that edge, so a
# read that follows --reset without --settle can catch a part that has not answered yet.
set -eu

bitstream=
reset=
settle=0
timeout=120

while [ "$#" -gt 0 ]; do
    case "$1" in
        --bitstream) bitstream=$2; shift 2 ;;
        --reset) reset=$2; shift 2 ;;
        --settle) settle=$2; shift 2 ;;
        --timeout) timeout=$2; shift 2 ;;
        *) echo "ice40up5k: unknown argument $1" >&2; exit 2 ;;
    esac
done

if [ -z "$bitstream" ]; then
    echo "usage: flash.sh --bitstream FILE [--reset PIN] [--settle SECONDS]" >&2
    exit 2
fi
[ -f "$bitstream" ] || { echo "ice40up5k: no bitstream at $bitstream" >&2; exit 1; }

# A programmer call that never returns holds the adapter for every call after it.
run() {
    perl -e 'alarm shift; exec @ARGV' "$timeout" icesprog "$@"
}

if ! run -w "$bitstream" >/dev/null 2>&1; then
    echo "ice40up5k: the programmer did not write $bitstream" >&2
    exit 1
fi
echo "ice40up5k: wrote $bitstream"

if [ -n "$reset" ]; then
    # The mode is set once and the part keeps it, so two calls drive the line.
    run -g "$reset" -m out >/dev/null 2>&1 || {
        echo "ice40up5k: the programmer did not put $reset in output mode" >&2
        exit 1
    }
    run -g "$reset" -w 0 >/dev/null 2>&1 || {
        echo "ice40up5k: the programmer did not drive $reset low" >&2
        exit 1
    }
    sleep 1
    run -g "$reset" -w 1 >/dev/null 2>&1 || {
        echo "ice40up5k: the programmer did not drive $reset high" >&2
        exit 1
    }
    echo "ice40up5k: released $reset"
fi

case "$settle" in
    0|'') : ;;
    *) sleep "$settle" ;;
esac

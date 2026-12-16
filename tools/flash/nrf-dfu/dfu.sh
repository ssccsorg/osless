#!/bin/sh
# Write a firmware image over a Nordic bootloader's serial DFU interface.
#
#   dfu.sh --port P --package app.zip
#   dfu.sh --port P --hex app.hex --dev-type 0x0052
#   dfu.sh --port P --hex app.hex --dev-type 0x0052 --sd-req 0x00 --wait 60
#
# The port and the device type are the caller's. This file knows no part.
set -eu

port=
package=
hex=
dev_type=
sd_req=
baud=115200
wait=0
timeout=300

while [ "$#" -gt 0 ]; do
    case "$1" in
        --port) port=$2; shift 2 ;;
        --package) package=$2; shift 2 ;;
        --hex) hex=$2; shift 2 ;;
        --dev-type) dev_type=$2; shift 2 ;;
        --sd-req) sd_req=$2; shift 2 ;;
        --baud) baud=$2; shift 2 ;;
        --wait) wait=$2; shift 2 ;;
        --timeout) timeout=$2; shift 2 ;;
        *) echo "nrf-dfu: unknown argument $1" >&2; exit 2 ;;
    esac
done

usage() {
    echo "usage: dfu.sh --port P (--package FILE | --hex FILE --dev-type TYPE)" >&2
    echo "       [--sd-req REQ] [--baud RATE] [--wait SECONDS] [--timeout SECONDS]" >&2
}

[ -n "$port" ] || { usage; exit 2; }
if [ -n "$package" ] && [ -n "$hex" ]; then
    echo "nrf-dfu: give one of --package and --hex" >&2
    exit 2
fi
if [ -z "$package" ] && [ -z "$hex" ]; then
    usage
    exit 2
fi
if [ -n "$hex" ] && [ -z "$dev_type" ]; then
    echo "nrf-dfu: --hex needs --dev-type, which names the part" >&2
    exit 2
fi
source=${package:-$hex}
[ -f "$source" ] || { echo "nrf-dfu: no file at $source" >&2; exit 1; }

nrfutil=${NRFUTIL:-adafruit-nrfutil}
if ! command -v "$nrfutil" >/dev/null 2>&1; then
    echo "nrf-dfu: $nrfutil is not on PATH" >&2
    echo "         install it with: uv tool install --python 3.12 adafruit-nrfutil" >&2
    exit 1
fi

# Entering the bootloader is a physical act on a board without a button, so the port is waited for
# rather than assumed. The caller resolved its name, which is why only presence is checked here.
if [ "$wait" -gt 0 ]; then
    deadline=$(( $(date +%s) + wait ))
    while [ ! -e "$port" ]; do
        if [ "$(date +%s)" -ge "$deadline" ]; then
            echo "nrf-dfu: no port at $port after ${wait}s; the board is not in its bootloader" >&2
            exit 1
        fi
        sleep 1
    done
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/nrf-dfu.XXXXXX")
trap 'rm -rf "$work"' EXIT

genpkg() {
    if [ -n "$sd_req" ]; then
        "$nrfutil" dfu genpkg --dev-type "$dev_type" --application "$hex" \
            --sd-req "$sd_req" "$1"
    else
        "$nrfutil" dfu genpkg --dev-type "$dev_type" --application "$hex" "$1"
    fi
}

if [ -n "$hex" ]; then
    package="$work/application.zip"
    genpkg "$package" >"$work/genpkg.log" 2>&1 || {
        tail -20 "$work/genpkg.log" >&2
        echo "nrf-dfu: the package did not build from $hex" >&2
        exit 1
    }
    echo "nrf-dfu: packaged $(wc -c <"$package" | tr -d ' ') bytes from $hex"
fi

# A write that never returns holds the port for every step after it, so the exchange is bounded.
# The tool reports a failed exchange on stdout and still exits 0, so the success line is the check.
bytes=$(wc -c <"$package" | tr -d ' ')
log="$work/serial.log"
perl -e 'alarm shift; exec @ARGV' "$timeout" \
    "$nrfutil" dfu serial -pkg "$package" -p "$port" -b "$baud" 2>&1 | tee "$log"
if ! grep -q 'Device programmed\.' "$log"; then
    echo "nrf-dfu: the write to $port did not complete" >&2
    exit 1
fi

echo "nrf-dfu: wrote $bytes bytes over $port at $baud baud"

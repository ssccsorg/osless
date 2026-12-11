#!/bin/sh
# Build an ECP5 bitstream from sources and one constraint file.
#
#   build.sh --source a.v --source b.v --top top \
#            --constraint board.lpf --device 25k --package CABGA256 --speed 6 \
#            --freq 25 --out out
#
# The device, package, speed, frequency, and constraint are the caller's. This
# file knows no board and no pin.
set -eu

sources=
top=
constraint=
device=
package=
speed=
freq=
include=
out=out
name=
params=

usage() {
    echo "usage: build.sh --source FILE [--source FILE ...] --top NAME \
--constraint FILE --device 25k --package PKG [--speed N] [--freq MHZ] \
[--include DIR] [--param NAME=VALUE] [--out DIR] [--name STEM]" >&2
    exit 2
}

fail() {
    echo "ecp5: $1" >&2
    exit 1
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --source) [ "$#" -ge 2 ] || usage; sources="$sources $2"; shift 2 ;;
        --top) [ "$#" -ge 2 ] || usage; top=$2; shift 2 ;;
        --constraint) [ "$#" -ge 2 ] || usage; constraint=$2; shift 2 ;;
        --device) [ "$#" -ge 2 ] || usage; device=$2; shift 2 ;;
        --package) [ "$#" -ge 2 ] || usage; package=$2; shift 2 ;;
        --speed) [ "$#" -ge 2 ] || usage; speed=$2; shift 2 ;;
        --freq) [ "$#" -ge 2 ] || usage; freq=$2; shift 2 ;;
        --include) [ "$#" -ge 2 ] || usage; include=$2; shift 2 ;;
        --param) [ "$#" -ge 2 ] || usage; params="$params $2"; shift 2 ;;
        --out) [ "$#" -ge 2 ] || usage; out=$2; shift 2 ;;
        --name) [ "$#" -ge 2 ] || usage; name=$2; shift 2 ;;
        *) echo "ecp5: unknown argument $1" >&2; usage ;;
    esac
done

[ -n "$sources" ] || usage
[ -n "$top" ] || usage
[ -n "$constraint" ] || usage
[ -n "$device" ] || usage
[ -n "$package" ] || usage
[ -n "$name" ] || name=$top

for file in $sources; do
    [ -f "$file" ] || fail "no source at $file"
done
[ -f "$constraint" ] || fail "no constraint at $constraint"

for tool in yosys nextpnr-ecp5 ecppack; do
    command -v "$tool" >/dev/null 2>&1 || fail "$tool is not on PATH"
done

mkdir -p "$out"
json="$out/$name.json"
config="$out/$name.config"
bit="$out/$name.bit"

include_flag=
[ -z "$include" ] || include_flag="-I$include"

chparam=
for pair in $params; do
    [ "${pair#*=}" != "$pair" ] || fail "--param takes NAME=VALUE, not $pair"
    chparam="$chparam -set ${pair%%=*} ${pair#*=}"
done
[ -z "$chparam" ] || chparam="chparam$chparam $top;"

script="read_verilog -sv $include_flag $sources"
[ -z "$chparam" ] || script="$script; $chparam"
script="$script; synth_ecp5 -top $top -json $json"

echo "--- yosys: $top for $device ---"
if ! yosys -q -p "$script" >"$out/synth.log" 2>&1; then
    cat "$out/synth.log" >&2
    fail "synthesis failed"
fi
[ -s "$json" ] || fail "synthesis wrote no netlist at $json"

echo "--- nextpnr-ecp5: place and route ---"
set -- --"$device" --package "$package" --json "$json" --lpf "$constraint" \
    --textcfg "$config"
[ -z "$speed" ] || set -- "$@" --speed "$speed"
[ -z "$freq" ] || set -- "$@" --freq "$freq"
if ! nextpnr-ecp5 "$@" >"$out/pnr.log" 2>&1; then
    cat "$out/pnr.log" >&2
    fail "place and route failed"
fi
sed -n \
    -e '/Max frequency/p' \
    -e '/Device utilisation/p' \
    -e '/TRELLIS_COMB:/p' \
    -e '/DP16KD:/p' \
    "$out/pnr.log" | sed 's/^/  /'

echo "--- ecppack: bitstream ---"
ecppack "$config" "$bit" || fail "ecppack failed"

echo "ecp5: $bit ($(wc -c <"$bit" | tr -d ' ') bytes)"

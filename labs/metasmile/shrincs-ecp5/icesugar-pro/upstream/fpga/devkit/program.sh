#!/usr/bin/env bash
# Load a signer bitstream into the Ti375N1156 development kit over JTAG.
# The load is volatile: a power cycle or reset brings back whatever the
# board's flash holds.
#
#   fpga/devkit/program.sh <file.bit>
#
# The kit is found by its USB product string, never by vendor and product
# ID alone: other boards on the same machine can carry the same FTDI chip.
# If DEVKIT_LOCK names a file, a lock on it is taken first.
set -euo pipefail

BIT=${1:?usage: program.sh <file.bit>}
[ -f "$BIT" ] || { echo "no such file: $BIT"; exit 1; }
case "$BIT" in *.bit) ;; *) echo "JTAG loads take the .bit, never the .hex"; exit 1 ;; esac
: "${EFINITY_HOME:?set EFINITY_HOME to the Efinity install}"

# The programmer needs the vendor environment; its setup script is not
# written for strict mode.
set +euo pipefail
# shellcheck disable=SC1091
source "$EFINITY_HOME/bin/setup.sh" >/dev/null
set -euo pipefail

found=()
for d in /sys/bus/usb/devices/*; do
    [ -f "$d/product" ] || continue
    if [ "$(cat "$d/product")" = "Titanium Ti375N1156 Dev Board" ]; then found+=("$d"); fi
done
[ "${#found[@]}" = 1 ] || { echo "expected exactly one Ti375N1156 kit on USB, found ${#found[@]}"; exit 1; }
URL=$(printf 'ftdi://0x0403:0x6011:%x:%x/2' "$(cat "${found[0]}/busnum")" "$(cat "${found[0]}/devnum")")
echo "kit at $(basename "${found[0]}"), $URL"

load() {
    env -u PYTHONHOME -u PYTHONPATH "$EFINITY_HOME/bin/python3" \
        "$EFINITY_HOME/pgm/bin/efx_pgm/ftdi_program.py" -m jtag \
        -b "Generic Board Profile Using FT4232" -u "$URL" "$BIT"
}
if [ -n "${DEVKIT_LOCK:-}" ]; then
    exec 9>>"$DEVKIT_LOCK"
    flock 9
    load
else
    load
fi
# The programmer's own success message is not proof: the device answering
# on its UART is. Ask it with ./shrincs-wallet info.

#!/bin/sh
# Run the toolbox image against a work directory.
#
#   ./run.sh <work-directory> [command ...]
#
# The USB bus is passed through on a Linux host, where a board is reachable. Other hosts keep it
# out and run the flasher themselves.
set -eu

image=${OSLESS_IMAGE:-osless/toolbox}

if [ "$#" -eq 0 ]; then
    echo "usage: run.sh <work-directory> [command ...]" >&2
    exit 2
fi

work=$1
shift

devices=""
if [ "$(uname -s)" = Linux ] && [ -d /dev/bus/usb ]; then
    devices="--device=/dev/bus/usb"
fi

exec docker run --rm -it \
    $devices \
    -v "$(cd "$work" && pwd)":/work \
    -w /work \
    "$image" "$@"

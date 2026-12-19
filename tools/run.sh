#!/bin/sh
# Run the toolbox image against a work directory.
#
#   ./run.sh <work-directory> [command ...]
#
# The USB bus is passed through on a Linux host, where a board is reachable. Other hosts keep it
# out and run the flasher themselves.
set -eu

image=${OSLESS_IMAGE:-ghcr.io/ssccsorg/osless/toolbox:latest}

if [ "$#" -eq 0 ]; then
    echo "usage: run.sh <work-directory> [command ...]" >&2
    exit 2
fi

work=$1
shift

# A missing directory becomes an empty bind mount, which docker reports as an invalid spec.
if [ ! -d "$work" ]; then
    echo "run.sh: no directory at $work" >&2
    exit 2
fi
here=$(cd "$work" && pwd)

devices=""
if [ "$(uname -s)" = Linux ] && [ -d /dev/bus/usb ]; then
    devices="--device=/dev/bus/usb"
fi

# A caller without a terminal still runs the command; only a terminal gets the interactive flags.
tty=""
if [ -t 0 ]; then
    tty="-it"
fi

exec docker run --rm $tty \
    $devices \
    -v "$here":/work \
    -w /work \
    "$image" "$@"

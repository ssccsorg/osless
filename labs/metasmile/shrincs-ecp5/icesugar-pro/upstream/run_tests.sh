#!/usr/bin/env bash
# Run every check in this repo. Extra arguments go to unittest (e.g. -v, -k name).
set -euo pipefail
cd "$(dirname "$0")"
exec "${PYTHON:-python3}" -m unittest discover -s tests -t . "$@"

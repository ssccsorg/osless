#!/usr/bin/env bash
# Break the RTL on purpose and require the tests to notice. See tests/mutate_rtl.py.
set -euo pipefail
cd "$(dirname "$0")"
exec "${PYTHON:-python3}" tests/mutate_rtl.py "$@"

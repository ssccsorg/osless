#!/usr/bin/env bash
# The short loop for work in progress: the pool by itself; one key, three
# signatures and a stateless one through the signing circuit; and twelve
# more stateless signatures. About half a minute. It is not the tests (python3 -m unittest discover -s tests -t .)
# and not the deliberate breaks (./run_mutations.sh): those are owed before
# anything is called done.
set -euo pipefail
cd "$(dirname "$0")"
exec "${PYTHON:-python3}" -m unittest tests.test_pool tests.test_rtl.Quick "$@"

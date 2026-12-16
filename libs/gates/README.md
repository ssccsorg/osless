# gates

The central bench gate. One place that says which tools and boards are present, resolves a board's
port by USB identity, and calls the shelf units for flashing and console capture.

A gate is not copied into a topic. It runs at a pinned commit, and a verdict cites the gate commit
and the lab commit. The gate itself delegates to the shelf units (`identity/device`, `flash/*`,
`console/capture.py`) so the invocation path is shared instead of rewritten per topic.

## Data

`boards.json` names the boards, their USB identities, their transport, and the programmer the gate
may call. It stores no device path, port, or disk number.

`tools.tsv` is the tool ledger: `tool|kind|scope|where|why`. `check` verifies the tools a scope
needs. The `where` column is shown when a tool is missing. `OSS_CAD_SUITE` names the suite directory
when it is not at the default `~/oss-cad-suite`.

## Commands

    python3 libs/gates/bench.py list
    python3 libs/gates/bench.py path
    python3 libs/gates/bench.py status --brief
    python3 libs/gates/bench.py check --need all --need cad --need rust --need icelink
    python3 libs/gates/bench.py port icesugar-pro
    python3 libs/gates/bench.py flash icesugar-pro --bitstream build/design.bit
    python3 libs/gates/bench.py flash esp32-c6 --elf target/release/firmware
    python3 libs/gates/bench.py capture esp32-c6 --seconds 60 --until ready

`check` exits non-zero when a tool or required board is missing, or when a board has more than one
matching port. `port` and the hardware commands resolve the port on every call; `--port` is an
explicit override for a bench whose identity is ambiguous.

`flash` delegates to `libs/flash/icesprog/flash.sh` for a bitstream and to
`libs/flash/espflash/flash.sh` for an ELF. For the iCESugar-Pro the reset pin and settle time come
from `boards.json`. `capture` delegates to `libs/console/capture.py`; `--until` stops when the
marker appears.

The build tools stay with the topic or the toolbox image. The gate checks that they exist, publishes
the search path with `path` so a topic Makefile uses the same suite, and runs hardware operations.
It does not build a bitstream or compile a crate.

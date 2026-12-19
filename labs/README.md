# Labs

One directory per person or group, and one directory per topic inside it.

```
labs/<lab>/<topic>/
```

The topic directory is the unit of ownership. Whoever starts it introduces the
work in its own `README.md`, in their own words, and answers for it.

Shared material lives in `tools/` and `libs/`, one directory per function.

Names sort lexicographically, so there is no numbering to maintain and a new
directory never collides with an old one. Recency is not encoded in the name; the
commit history carries it.

## Record format

```
view:      emulator
target:    qemu-riscv64-virt
toolchain: riscv64-unknown-elf-gcc 14.2.0
commit:    <sha>
command:   make run
expected:  jumps to 0x80000000 and prints "ok" on uart0
observed:  jumps to 0x80000000; hangs before uart init
verdict:   fail
```

Keep the failure in the record. A wrong answer with the exact point of failure
saves the next reader more time than a clean result.

A run is a block that states an expectation and what was observed. A block that
states the expectation alone is a claim: a question with no run yet. The lab space
draws a claim as a campaign that has not answered, so a lab's open questions
stand beside its runs instead of waiting in a document.

A run that answers a claim names it with `answers: <view>`, inside the topic that
states the question, and one run answers one question. The question's campaign is
then read over that run, so it closes, and an unanswered question keeps its own
run, which states the expectation and nothing observed. A claim states no
adapter, artifact, verdict, or answers: it is a question, not a run.

A block states its outcome with `verdict: pass` or `verdict: fail`. The lab space
reads it to decide whether the run passed, and a block with an adapter states no
verdict because the capture already concludes one. A block that states no
verdict declares no pass objective, so the lab space claims only that the run wrote
a record and reached the gate.

A topic is a perspective, and each block is a view of it: one run on an
emulator, one on a board, one with a second toolchain. Write one block per view
the lab space should place. Any line that is not one of these keys ends a block, a
blank line included, and a key stated twice starts a new one. A block that
states `observed` without `expected` is a fault and stops the build, so a record
split by a blank line is named rather than guessed.

A view is a campaign read over its own run. The run is the scenario the block
produces, its end is the gate it reached, and its two objectives are that the
run wrote a record and that it reached the gate. The lab space reads those from the
records the run wrote, so a view it cannot check is not shown as met. The
`view` line names the campaign, and a block that states none is titled by its
target. The campaign's id is that name in lower case with other characters read
as dashes, so a mission keeps its address when views are added. Two views that
read as one id, and a name that reads as none, are refused.

A record that the lab space should read from an artifact names the adapter and the
artifact beside the two lines. The adapter is a module under `labs-space/adapters/`,
and the artifact is a path inside the topic.

```
adapter:   witness
artifact:  record/capture.bin
```

`labs-space/ingest.py` writes a fresh run into the block whose `artifact` has the
capture's file name, so a topic with two views ingests each into its own block.

## Builds

A lab's build reads only from its own directory. Nothing outside it is an input,
so a change elsewhere cannot silently alter a result. A copied upstream snapshot
or reference implementation keeps its source note and is marked `linguist-vendored`
in `.gitattributes`, so the language breakdown counts the lab's own code. What a
lab needs from `tools/` or `libs/` it copies in and cites. What it runs from
`tools/gates` it does not copy: a verdict cites the gate commit and the lab commit,
so two labs compare without sharing a build.

## Containers

A topic that needs an isolated local environment keeps it in its own `container/`
directory, one compose project per topic.

```
labs/<lab>/<topic>/container/compose.yaml
```

Every service runs a stage of the toolbox image, `ghcr.io/ssccsorg/osless/toolbox:<stage>`,
so there is no image per topic. `OSLESS_IMAGE` names a locally built stage when
the toolbox itself changes. The project name is `<lab>-<topic>`. The network is
`none`, the topic directory is mounted read only, and build output lives in a
named volume. A container does not mount another topic, the docker socket, or a
host path outside its own directory. A port, when a topic needs one, binds to
`127.0.0.1` on a port that topic owns.

The checker `tools/container/check.py` fails the lint step on any of those rules,
so widening the boundary is a build failure rather than a review question. A
topic copies it beside its code and cites the commit it came from.

## CI cells

A topic that wants its own CI states it in `ci.json` beside its README. Each
cell is an entry for a GitHub Actions matrix, and `.github/tools/matrix.py`
joins the cells from every topic and selects the ones a change touched.

```json
{"cells": [{"id": "gate", "runner": "ubuntu-latest", "image": "cad", "target": "lint test", "scope": "software"}]}
```

`image` is a stage of the toolbox image: `core`, `cad`, `riscv`, `rust`, or
`toolbox`. CI builds the stage from this tree, so a change under `tools/` is
verified as it stands, and the published stage is its cache. `scope` is
`software`, which CI runs, or `hardware`, which stays in the map for a bench.
`platform` defaults to `linux/amd64`, and `device` and `transport` name the part
a cell builds or drives.

A change under a topic's directory selects that topic; a change under `tools/`,
`libs/`, or `.github/` selects every topic. A topic with a `ci.json` leaves the
legacy lab loop in `deploy.yml`.

## Target contract

A record is portable when the target assumptions are written down.

| Field | What helps others run it |
|---|---|
| target | board name, MCU or CPU, or emulator machine |
| entry | reset address, initial stack, execution mode |
| memory | ROM, RAM, and flash layout, load and link addresses |
| peripherals | UART, clocks, interrupts, MMIO bases used |
| build | toolchain version, flags, exact run command |
| behavior | what happens on boot or failure, expected against observed |

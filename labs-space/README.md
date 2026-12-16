# The lab space

A visual map of the community's work: the experiments in `labs/`, and the writing and documents around them, on one surface. Each lab topic is a place in the lab space, and its record is a chain you can follow, compare, and check.

The lab space is a reading surface over artifacts. It is not a frontend to a backend application: the records and documents already exist as files, and the lab space draws them. The one backend it uses is `nexus`, which stores a record by coordinate and lets a reader check it by recomputation instead of trusting the writer.

## What you see

- A lab topic is a project. Each record block it states is a view of it, and
  the views stand as members of one place.
- Each view is a campaign read over its own run: the lab space marks the run ended
  when its gate was reached, and counts the objectives that run met. The
  campaign's name is the block's `view` line, or its target when it states none.
- A view that states its outcome carries a third objective, that the run passed
  its gate. It stays open until the run concludes a pass, which is what keeps a
  failed run visible as unfinished work.
- A record is a chain: what was expected, what was observed, and the gate that decided between them.
- Two labs compare when they cite the same gate, whatever else they disagree about.
- A topic with no record block still appears, with its path, so nothing quietly disappears.
- A claim, which is an expectation with no run yet, is a campaign with one
  objective that stays open until a run names it with `answers:`. The answering
  run then carries the question's campaign, so the lab space shows it closed.

## What a topic states

A topic states its record in its own `README.md`:

```
target:    qemu-riscv64-virt
toolchain: riscv64-unknown-elf-gcc 14.2.0
commit:    <sha>
command:   make run
expected:  jumps to 0x80000000 and prints "ok" on uart0
observed:  jumps to 0x80000000; hangs before uart init
```

`labs-space/project.py` reads those blocks and writes an index, and the lab space draws
the index. A topic may state more than one block: the emulator run, the board
run, a second toolchain. Each block is a view of the same perspective, drawn as
a member of the place and as a campaign read over its own run. Prose between two
blocks ends the first; a key stated twice starts a new one.

The records are kept as a volume, a directory of literal files named by
coordinate, so a volume can be moved and read anywhere. `nexus` is the backend
that keeps a volume and verifies it.

## Where things live

```
labs/<lab>/<topic>/   one person or group, one directory per topic
tools/<function>/     shared tools, gates, and the toolbox image
libs/<library>/       shared source libraries
labs-space/           the projection, this standard, and the tests
www/                  the site, one file
```

## Adding your lab

Create a topic under `labs/<your-name>/`, state what you expected and what you observed, and open a pull request. The check runs your lab's `make lint`, `make test`, and `make synth` when the topic changes. A pull request merges when the check is green, with no approval step. `CONTRIBUTING.md` has the paths.

## Run it

From the repository root:

```
./run.sh
```

It fetches the frame, installs the app's packages, renders the lab space from `labs/`, and serves it at
`http://localhost:5296/`. `./run.sh build` writes the build to `labs-space/app/dist`, and `./run.sh preview`
serves that build. It needs git, node 20 or newer, npm, python3, and make.

## The standard

A few rules hold the lab space together.

- A gate verdict cites the gate commit, the lab commit, and the volume address. Two labs compare because they cite the same gate.
- A view is a campaign over its own run. Its start, its end, and its objectives are predicates over the records that run wrote, so the lab space states no objective a record cannot prove. The campaign's id is its view name, so an address does not move when another view is added.
- An answer resolves inside the topic that states the question, and one run answers one question.
- A volume is portable: coordinate-named files, a `blob` key, and a `format` key. Moving it transplants the lab space.
- A lab with a volume is drawn as a chain, a lab with only a record block as a minimal chain, and a lab with neither stays as a place with no record, its path printed by the build.
- The picture is static. A build names the source commit and the volume manifest it was built from, so the site cannot show a projection of a tree nobody reviewed.

## Licence

Documentation and records are CC BY 4.0. Code and tools are Apache-2.0. An interface definition is CERN-OHL-P v2. See `LICENSING.md`.

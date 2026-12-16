# libs

Reference material: utilities, harnesses, and gates worth copying.

One directory per capability, and a directory per part under it when an implementation is specific
to that part.

```
libs/<capability>/
libs/<capability>/<part>/
```

Nothing depends on this tree. A lab copies what it needs into its own directory
and owns that copy, bugs included.

There is no version here, no lockfile, and no build that reads from `libs/`. That
is deliberate. A shared dependency is a place where independent work waits on
other work, and a shelf cannot hold anyone up.

## Copying

A copy cites the commit it came from, next to the work.

```
source: libs/uart @ 9f2c1ab
```

Git addresses content by hash already, so that line is the whole lockfile. When
the copy drifts from the shelf, `git diff 9f2c1ab -- libs/uart` shows how. Drift
is a fork, not a conflict, and nobody has to agree on a version.

A fix belongs in the copy that needed it. If the shelf should follow, replace it
in its own pull request.

## What a run reads

A recorded run reads its own tree and a pinned image by digest. A sibling checkout is neither: its
contents change with whoever last pulled it, so a run that needs one cannot be rebuilt from what it
recorded.

When a lab needs a step the shelf carries, it copies the unit and cites the commit, or it runs the
image at its digest. A relative path into another repository is the case this rule retires.

## Gates are not utilities

A utility is copied and owned. A verifier is not. A lab that edits its own copy
of a verifier can pass itself, which makes the result worthless.

A gate runs at a pinned commit, and a verdict cites both sides.

```
gate:   9f2c1ab
lab:    3d7e0f1
result: pass
```

Nothing links to a gate and no lab vendors one. Running the same pinned gate is
what makes two labs comparable, on one machine or across many.

The bench gate lives in `libs/gates/`. It reads the board table and the tool
ledger in that directory and delegates port resolution, flashing, and console
capture to the units in this tree. A topic calls it at a pinned commit; its
verdict cites the gate commit and the lab commit.

## Naming

A shelf entry names a capability first. An implementation that one part needs goes under that
capability, in a directory named for the part's official name.

```
libs/console/capture.py              the console reader every part uses
libs/toolchain/esp32-s3/resolve.sh   the Xtensa lookup for one part
```

The shared file carries no part name. A part directory carries the part's official name, not a
vendor's product line.

## Where this ends

A shelf entry is source. `toolbox/` is the environment. A file a lab opens and edits is a shelf
entry. A program a lab installs and never reads, including the compilers, the emulators, and the
flashers, is in the image.

The two are pinned differently. A shelf entry has no version, and the commit is the lockfile. The
image has a digest, and the digest is the lockfile. A fix in a copy stays in the copy; a fix in the
image reaches every lab at once.

## Composition

A unit is picked by what the experiment needs, not by what the tree holds. Each unit states what it
needs, what it takes and gives, and what it leaves out, so two units join without a shared build.

A scenario is a manifest, not a script. It names the roles, the part each role runs on, and the
units each role needs; `libs/compose` checks the shelf against it and lists what is missing. The
dimensions are the capability, the part, and the transport the part flashes over, so one unit
serves every part that shares the capability and a new part adds a row rather than a copy.

The map below is the example manifest. Each row a unit owns is a service in a Compose file, and the
image a unit runs in is the one at the bottom.

```mermaid
flowchart TD
    manifest[scenario manifest] --> writer[writer: stm32f767]
    manifest --> readerA[reader-a: esp32-c6]
    manifest --> readerB[reader-b: esp32-s3]
    manifest --> witness[witness: ice40up5k]

    writer --> swd[flash/swd]
    readerA --> espflash[flash/espflash]
    readerB --> espflash
    readerB --> xtensa[toolchain/esp32-s3]
    witness --> ice40[flash/ice40up5k]
    witness --> pins[gpio/icesprog]

    writer --> shared[shared: identity/device, power, console]
    readerA --> shared
    readerB --> shared
    witness --> shared

    subgraph image [toolbox image]
        tools[espflash, probe-rs, Xtensa GCC, openocd, perl, icesprog]
        host[python3, mtools, uhubctl, qemu]
    end

    swd --> tools
    espflash --> tools
    xtensa --> tools
    shared --> host
    pins --> tools
```

A cold-start console read is `power` plus `console`. A UF2 image is `flash` plus whatever copies it
onto the drive. An Xtensa build is `toolchain/esp32-s3` plus the image that installed the compiler.

Copy the units a scenario uses, not the shelf.

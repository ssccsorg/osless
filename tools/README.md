# tools

Runnable material for the bench: the units a lab copies and cites, the central gate, and the tool
image. Shared source libraries live in [libs](../libs/README.md).

One directory per capability, and a directory per part under it when an implementation is specific
to that part.

```
tools/<capability>/
tools/<capability>/<part>/
```

## Units

| Path | Role |
|---|---|
| [gates](gates/README.md) | central bench gate: board table, tool ledger, port resolution, flash, and capture |
| [identity/device](identity/device/README.md) | finds a serial port and mass storage by USB identity |
| [console](console/README.md) | reads a board console across a reset |
| [power](power/README.md) | cuts and restores a hub port by the device on it |
| [flash](flash/README.md) | writes an image over SWD, espflash, iCESugar, UF2, or nRF DFU |
| [gpio/icesprog](gpio/icesprog/README.md) | drives and reads iCESugar programmer pins |
| [synth/ecp5](synth/ecp5/README.md) | builds an ECP5 bitstream |
| [synth/ice40](synth/ice40/README.md) | builds an iCE40 bitstream |
| [toolchain/esp32-s3](toolchain/esp32-s3/README.md) | finds the Xtensa GCC |
| [toolchain/riscv](toolchain/riscv/README.md) | resolves the RISC-V compiler, Spike, and pk |
| [openroad/orfs](openroad/orfs/README.md) | runs the ORFS standard cell flow |
| [compose](compose/README.md) | plans a scenario against the unit tree |
| [container](container/README.md) | checks a topic's compose against the isolation rules |
| [Dockerfile](Dockerfile), [run.sh](run.sh) | builds and runs the toolbox image |

## Copy and cite

Nothing depends on this tree. A lab copies what it needs into its own directory and owns that copy,
bugs included.

There is no version here, no lockfile, and no build that reads from `tools/`. That is deliberate. A
shared dependency is a place where independent work waits on other work, and the tree cannot hold
anyone up.

A copy cites the commit it came from, next to the work.

```
source: tools/console @ 9f2c1ab
```

Git addresses content by hash already, so that line is the whole lockfile. When the copy drifts
from the tree, `git diff 9f2c1ab -- tools/console` shows how. Drift is a fork, not a conflict, and
nobody has to agree on a version.

A fix belongs in the copy that needed it. If the shared unit should follow, replace it in its own
pull request.

## What a run reads

A recorded run reads its own tree and a pinned image by digest. A sibling checkout is neither: its
contents change with whoever last pulled it, so a run that needs one cannot be rebuilt from what it
recorded.

When a lab needs a step this tree carries, it copies the unit and cites the commit, or it runs the
image at its digest. A relative path into another repository is the case this rule retires.

## Gates are not utilities

A utility is copied and owned. A verifier is not. A lab that edits its own copy of a verifier can
pass itself, which makes the result worthless.

A gate runs at a pinned commit, and a verdict cites both sides.

```
gate:   9f2c1ab
lab:    3d7e0f1
result: pass
```

Nothing links to a gate and no lab vendors one. Running the same pinned gate is what makes two labs
comparable, on one machine or across many.

The bench gate lives in [gates](gates/README.md). It reads the board table and the tool ledger in
that directory and delegates port resolution, flashing, and console capture to the units in this
tree. A topic calls it at a pinned commit; its verdict cites the gate commit and the lab commit.

## Naming

A unit names a capability first. An implementation that one part needs goes under that capability,
in a directory named for the part's official name.

```
tools/console/capture.py              the console reader every part uses
tools/toolchain/esp32-s3/resolve.sh   the Xtensa lookup for one part
```

The shared file carries no part name. A part directory carries the part's official name, not a
vendor's product line.

## Units and image

A unit in this tree is source a lab copies and owns. The image built from [Dockerfile](Dockerfile)
is the environment. Put a tool in this tree when a lab would open its copy and edit it; put it in
the image when a lab would install it and never read it.

The two are pinned differently. A unit has no version, and the commit is the lockfile. The image
has a digest, and the digest is the lockfile. A fix in a copy stays in the copy; a fix in the image
reaches every lab at once.

## Toolbox image

One image with the toolset a bare-metal experiment needs: the compilers, the emulators, the
flashers, and the host utilities. A developer starts a container and the bench is already
provisioned. The image is published, so a lab composes on a stage instead of building a toolchain
of its own.

Pull:

    docker pull ghcr.io/ssccsorg/osless/toolbox:cad

Build locally from a change to `Dockerfile`:

    docker build -t osless/toolbox .
    docker build -t osless/toolbox:cad --target cad .

The stages are `core`, `cad`, `riscv`, `rust`, and `toolbox` (the default). Each is published as
`ghcr.io/ssccsorg/osless/toolbox:<stage>`, and `latest` is `toolbox`. The publish workflow
(`.github/workflows/images.yml`) builds them for linux/amd64 and writes inline cache metadata, so
the published image is also the build cache. A `ci.json` cell names a stage, so a cell builds only
the layers its bench reads.

Probe:

    docker run --rm -v ../tools:/tools:ro osless/toolbox sh -c \
        '. /tools/toolchain/esp32-s3/resolve.sh; esp_toolchain; espflash --version'

The first line is the Xtensa linker, resolved by the unit from a shell that did not source
`export-esp.sh`.

Run against a work directory:

    ./run.sh ../labs/metasmile/execution-witness
    ./run.sh ../labs/metasmile/execution-witness make synth

The directory is mounted at `/work`, and the container starts there.

### What runs where

- Builds, emulators, and host harnesses run in the container on any host. A bitstream is a build,
  so it is made here; loading it onto a part needs the USB bus and belongs to the step after.
- A physical board needs the USB bus. `run.sh` passes `/dev/bus/usb` on a Linux host. Docker on
  macOS does not expose a serial device, so there the flasher runs on the host and the container
  covers builds and emulation.

### Pinning a host-side tool

The image is one pin on Linux and two on macOS. On Linux the bus is passed through, so the flasher
in the image reaches the board and the digest covers it. On macOS the container cannot reach a
serial device, so the flasher runs on the host and the image digest covers only the compute side.
A host-side flasher is therefore pinned by the unit that needs it, not by the image: the unit README
names the tool and the version it was checked against, and a release digest goes beside it when the
vendor publishes one per architecture.

| tool | source on this host | version checked |
|---|---|---|
| `openocd` | Homebrew | 0.12.0 |
| `espflash` | cargo | 4.7.0 |
| `icesprog` | built from the programmer's source | 1.1b |

A vendor that publishes only a formula or a branch leaves the version string as the record. The
unit says so rather than implying a digest it does not have.

### Contents

- Rust with `thumbv7em-none-eabihf` and `riscv32imac-unknown-none-elf`, `rust-src`, and
  `llvm-tools-preview`.
- `riscv64-unknown-elf-gcc`, `spike`, and `pk` for the RISC-V bench. The compiler is the xpack
  newlib build, pinned by version and archive digest, wrapped so the bare-metal name passes
  `-march=rv64gc -mabi=lp64d`. Spike and pk build from pinned revisions; pk's build links with the
  Debian Linux-ABI compiler because its revision predates the current CSR names.
- `binutils-riscv64-linux-gnu`, `libc6-dev-riscv64-cross`, `device-tree-compiler`, `cmake`,
  `clang`, and `file`, which those two builds read.
- The Xtensa toolchain from `espup`, with `/root/export-esp.sh` present for
  `tools/toolchain/esp32-s3`.
- `espflash`, `probe-rs`, `openocd`, and `adafruit-nrfutil` for a Nordic bootloader's serial DFU.
- OSS CAD Suite: `yosys`, `nextpnr-ecp5`, `nextpnr-ice40`, `ecppack`, `ecppll`, `icetime`,
  and `icepack`, for building an ECP5 or iCE40 bitstream, and `icesprog` for the iCESugar
  programmer's flash and pins.
- OSS CAD Suite also carries `verilator`, `iverilog`, and `dfu-util`, so a simulator and a
  USB DFU writer are on the same path.
- `qemu-system-arm` and `qemu-system-misc` for RISC-V and Xtensa, with `qemu-system-riscv32` and
  `qemu-system-riscv64` in the latter, plus `mtools`, `picocom`, `socat`, `uhubctl`, `jq`, `perl`,
  and `python3`.

### Gate

The image pools the build tools. Host-side bench operations use the central gate at
`tools/gates/bench.py`: it checks the tool ledger, resolves a board's serial port by USB identity,
and calls the units for flashing and console capture. A topic Makefile takes its tool search path
from the gate, and `ci.json` selects the image stage for each build cell.

### Known limits

- Every stage was built on linux/arm64 and probed inside the container: the apt layer, OSS CAD
  Suite, the newlib RISC-V bench, the bare-metal Rust targets, `espflash 4.7.0`, `probe-rs 0.32.0`,
  `adafruit-nrfutil 0.5.3.post16`, and the Xtensa GCC that `tools/toolchain/esp32-s3` finds from a
  shell that never sourced `export-esp.sh`. The published image is built for linux/amd64 by the
  publish workflow.
- `libudev-dev`, `libusb-1.0-0-dev`, and `libssl-dev` are present because the flashers link
  against them on Linux.
- The first build downloads the Rust toolchain, the Xtensa toolchain, and the crates, so it is slow
  once and cached after.
- The image carries OSS CAD Suite's Verilator, which reads IEEE 1800-2023 declaration order. The
  execution-witness RTL declares `d_count` above the function that reads it, so the lab runs on the
  same Verilator as every other stage.
- `uhubctl` switches a hub port, which needs `sudo -n` inside the container and a hub that can
  switch. A hub the host cannot switch stays unswitchable here.
- A device path, a port, or a disk number is still forbidden inside the container. The utilities in
  `tools/` resolve a device by identity, and the rule travels with them.

## Composition

A unit is picked by what the experiment needs, not by what the tree holds. Each unit states what it
needs, what it takes and gives, and what it leaves out, so two units join without a shared build.

A scenario is a manifest, not a script. It names the roles, the part each role runs on, and the
units each role needs; [compose](compose/README.md) checks the tree against it and lists what is
missing. The dimensions are the capability, the part, and the transport the part flashes over, so
one unit serves every part that shares the capability and a new part adds a row rather than a copy.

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
        binaries[espflash, probe-rs, Xtensa GCC, openocd, perl, icesprog]
        host[python3, mtools, uhubctl, qemu]
    end

    swd --> binaries
    espflash --> binaries
    xtensa --> binaries
    shared --> host
    pins --> binaries
```

A cold-start console read is `power` plus `console`. A UF2 image is `flash` plus whatever copies it
onto the drive. An Xtensa build is `toolchain/esp32-s3` plus the image that installed the compiler.

Copy the units a scenario uses; leave the rest.

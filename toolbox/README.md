# toolbox

One image with the toolset a bare-metal experiment needs: the compilers, the emulators, the
flashers, and the host utilities. A developer starts a container and the bench is already
provisioned.

A shelf entry is source a lab copies and owns. The toolbox is the other half: one image with the
compilers, emulators, and flashers installed, run rather than copied and pinned by digest. Put a
tool here when a lab would open its copy and edit it; put it in the image when a lab would install
it and never read it. A shelf entry has no version, and the commit is the lockfile. The image has a
digest, and the digest is the lockfile.

## Build

    docker build -t osless/toolbox .
    docker build -t osless/toolbox:cad --target cad .

The stages are `core`, `cad`, `riscv`, `rust`, and `toolbox` (the default). A `ci.json` cell that
names an image other than `topic` names one of them, so a cell builds only the layers its bench
reads.

## Probe

    docker run --rm -v ../libs:/libs:ro osless/toolbox sh -c \
        '. /libs/toolchain/esp32-s3/resolve.sh; esp_toolchain; espflash --version'

The first line is the Xtensa linker, resolved by the shelf unit from a shell that did not source
`export-esp.sh`.

## Run against a work directory

    ./run.sh ../labs/metasmile/execution-witness
    ./run.sh ../labs/metasmile/execution-witness make synth

The directory is mounted at `/work`, and the container starts there.

## What runs where

- Builds, emulators, and host harnesses run in the container on any host. A bitstream is a build,
  so it is made here; loading it onto a part needs the USB bus and belongs to the step after.
- A physical board needs the USB bus. `run.sh` passes `/dev/bus/usb` on a Linux host. Docker on
  macOS does not expose a serial device, so there the flasher runs on the host and the container
  covers builds and emulation.

## Pinning a host-side tool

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

## Contents

- Rust with `thumbv7em-none-eabihf` and `riscv32imac-unknown-none-elf`, `rust-src`, and
  `llvm-tools-preview`.
- `riscv64-unknown-elf-gcc`, `spike`, and `pk` for the RISC-V bench. The compiler is the xpack
  newlib build, pinned by version and archive digest, wrapped so the bare-metal name passes
  `-march=rv64gc -mabi=lp64d`. Spike and pk build from pinned revisions; pk's build links with the
  Debian Linux-ABI compiler because its revision predates the current CSR names.
- `binutils-riscv64-linux-gnu`, `libc6-dev-riscv64-cross`, `device-tree-compiler`, `cmake`,
  `clang`, and `file`, which those two builds read.
- The Xtensa toolchain from `espup`, with `/root/export-esp.sh` present for
  `libs/toolchain/esp32-s3`.
- `espflash`, `probe-rs`, `openocd`, and `adafruit-nrfutil` for a Nordic bootloader's serial DFU.
- OSS CAD Suite: `yosys`, `nextpnr-ecp5`, `nextpnr-ice40`, `ecppack`, `ecppll`, `icetime`,
  and `icepack`, for building an ECP5 or iCE40 bitstream, and `icesprog` for the iCESugar
  programmer's flash and pins.
- OSS CAD Suite also carries `verilator`, `iverilog`, and `dfu-util`, so a simulator and a
  USB DFU writer are on the same path.
- `qemu-system-arm` and `qemu-system-misc` for RISC-V and Xtensa, with `qemu-system-riscv32` and
  `qemu-system-riscv64` in the latter, plus `mtools`, `picocom`, `socat`, `uhubctl`, `jq`, `perl`,
  and `python3`.

## Gate

The image pools the build tools. Host-side bench operations use the central gate at
`libs/gates/bench.py`: it checks the tool ledger, resolves a board's serial port by USB
identity, and calls the shelf flashers and console capture. A topic Makefile takes its tool
search path from the gate, and `ci.json` selects the image stage for each build cell.

## Known limits

- Every stage was built on linux/arm64 and probed inside the container: the apt layer, OSS CAD
  Suite, the newlib RISC-V bench, the bare-metal Rust targets, `espflash 4.7.0`, `probe-rs 0.32.0`,
  `adafruit-nrfutil 0.5.3.post16`, and the Xtensa GCC that `libs/toolchain/esp32-s3` finds from a
  shell that never sourced `export-esp.sh`. The image has not been built for linux/amd64 here.
- `libudev-dev`, `libusb-1.0-0-dev`, and `libssl-dev` are present because the flashers link
  against them on Linux.
- The first build downloads the Rust toolchain, the Xtensa toolchain, and the crates, so it is slow
  once and cached after.
- The image carries OSS CAD Suite's Verilator, which reads IEEE 1800-2023 declaration order. A lab
  written against an older Verilator stops on `USEBEFOREDECL`: `make sim` in
  `labs/metasmile/execution-witness` fails here and passes in that topic's own image, while
  `make synth` runs here.
- `uhubctl` switches a hub port, which needs `sudo -n` inside the container and a hub that can
  switch. A hub the host cannot switch stays unswitchable here.
- A device path, a port, or a disk number is still forbidden inside the container. The utilities
  in `libs/` resolve a device by identity, and the rule travels with them.

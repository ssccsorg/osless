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

## Run against a work directory

    ./run.sh ../../labs/metasmile/hello
    ./run.sh ../../labs/metasmile/hello cargo test

The directory is mounted at `/work`, and the container starts there.

## What runs where

- Builds, emulators, and host harnesses run in the container on any host.
- A physical board needs the USB bus. `run.sh` passes `/dev/bus/usb` on a Linux host. Docker on
  macOS does not expose a serial device, so there the flasher runs on the host and the container
  covers builds and emulation.

## Contents

- Rust with `thumbv7em-none-eabihf` and `riscv32imac-unknown-none-elf`, `rust-src`, and
  `llvm-tools-preview`.
- The Xtensa toolchain from `espup`, with `/root/export-esp.sh` present for
  `libs/toolchain/esp32-s3`.
- `espflash`, `probe-rs`, `openocd`.
- `qemu-system-arm` and `qemu-system-misc` for RISC-V and Xtensa, plus `mtools`, `picocom`,
  `socat`, `uhubctl`, `jq`, and `python3`.

## Known limits

- The apt and Rust layers were checked in a container; the `cargo install` and `espup install`
  layers were not. `libudev-dev`, `libusb-1.0-0-dev`, and `libssl-dev` are present because the
  flashers link against them on Linux.
- The first build downloads the Rust toolchain, the Xtensa toolchain, and the crates, so it is slow
  once and cached after.
- `uhubctl` switches a hub port, which needs `sudo -n` inside the container and a hub that can
  switch. A hub the host cannot switch stays unswitchable here.
- A device path, a port, or a disk number is still forbidden inside the container. The utilities
  in `libs/` resolve a device by identity, and the rule travels with them.

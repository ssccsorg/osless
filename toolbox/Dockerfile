# syntax=docker/dockerfile:1.7
# The toolset a bare-metal experiment needs, in one image.
#
# It builds firmware, runs the emulators, and carries the host utilities. A physical board needs the
# USB bus, which a Linux host can pass through and other hosts cannot.

FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        git \
        jq \
        libssl-dev \
        libudev-dev \
        libusb-1.0-0-dev \
        mtools \
        dosfstools \
        openocd \
        perl \
        picocom \
        pkg-config \
        python3 \
        python3-serial \
        qemu-system-arm \
        qemu-system-misc \
        socat \
        uhubctl \
    && rm -rf /var/lib/apt/lists/*

ENV RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo \
    PATH=/usr/local/cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# The bare-metal targets, rust-src for a no-std build without a precompiled core, and the LLVM
# tools that size the result.
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
        | sh -s -- -y --profile minimal --default-toolchain stable \
    && rustup target add thumbv7em-none-eabihf riscv32imac-unknown-none-elf \
    && rustup component add rust-src llvm-tools-preview

# The Xtensa toolchain and the flashers. espup writes /root/export-esp.sh, which
# libs/toolchain/esp32-s3 sources when the linker is not already on the path.
RUN cargo install --locked espup espflash probe-rs-tools \
    && espup install \
    && test -f /root/export-esp.sh

WORKDIR /work
CMD ["bash"]

# syntax=docker/dockerfile:1.7
# The toolset a bare-metal experiment needs, in one image.
#
# It builds firmware, runs the emulators, and carries the host utilities. A physical board needs the
# USB bus, which a Linux host can pass through and other hosts cannot.
#
# A caller builds a stage with --target: core holds the apt tools, cad adds OSS CAD Suite, rust adds
# the bare-metal targets, and toolbox, the default, adds the Xtensa toolchain and the flashers.

FROM debian:bookworm-slim AS core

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

FROM core AS cad

# The CAD tools a die is built with: synthesis, place and route, the bitstream packer, and the
# programmer that loads the result onto an iCE40. They compute, and a compute step lives in the
# image; the probe that loads the result is on the host.
ARG OSS_CAD_RELEASE=2026-12-10
ARG OSS_CAD_TAG=20261210
RUN set -eux; \
    case "${TARGETARCH:-amd64}" in \
        amd64) cad_arch=x64 ;; \
        arm64) cad_arch=arm64 ;; \
        *) echo "no oss-cad-suite build for ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl --proto '=https' --tlsv1.2 -fsSL -o /tmp/oss-cad-suite.tgz \
        "https://github.com/YosysHQ/oss-cad-suite-build/releases/download/${OSS_CAD_RELEASE}/oss-cad-suite-linux-${cad_arch}-${OSS_CAD_TAG}.tgz"; \
    tar -xzf /tmp/oss-cad-suite.tgz -C /opt; \
    rm -f /tmp/oss-cad-suite.tgz; \
    for tool in yosys nextpnr-ecp5 nextpnr-ice40 ecppack ecppll icetime icepack icesprog verilator iverilog dfu-util; do \
        test -x "/opt/oss-cad-suite/bin/$tool"; \
    done; \
    /opt/oss-cad-suite/bin/yosys -V

ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/oss-cad-suite/bin

FROM cad AS rust

ENV RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo \
    PATH=/usr/local/cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/oss-cad-suite/bin

# The bare-metal targets, rust-src for a no-std build without a precompiled core, and the LLVM
# tools that size the result.
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
        | sh -s -- -y --profile minimal --default-toolchain stable \
    && rustup target add thumbv7em-none-eabihf riscv32imac-unknown-none-elf \
    && rustup component add rust-src llvm-tools-preview

FROM rust AS toolbox

# The Xtensa toolchain and the flashers. espup writes /root/export-esp.sh, which
# libs/toolchain/esp32-s3 sources when the linker is not already on the path.
RUN cargo install --locked espup espflash probe-rs-tools \
    && espup install \
    && test -f /root/export-esp.sh

WORKDIR /work
CMD ["bash"]

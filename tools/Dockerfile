# syntax=docker/dockerfile:1.7
# The toolset a bare-metal experiment needs, in one image.
#
# It builds firmware, runs the emulators, and carries the host utilities. A physical board needs the
# USB bus, which a Linux host can pass through and other hosts cannot.
#
# A caller builds a stage with --target: core holds the apt tools, cad adds OSS CAD Suite, riscv adds
# the newlib toolchain, spike, and pk, rust adds the bare-metal targets, and toolbox, the default,
# adds the Xtensa toolchain and the flashers.

FROM debian:bookworm-slim AS core

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        dosfstools \
        git \
        jq \
        libssl-dev \
        libudev-dev \
        libusb-1.0-0-dev \
        mtools \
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
    case "$(uname -m)" in \
        x86_64|amd64) cad_arch=x64 ;; \
        aarch64|arm64) cad_arch=arm64 ;; \
        *) echo "no oss-cad-suite build for $(uname -m)" >&2; exit 1 ;; \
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

FROM cad AS riscv

# Spike and pk build from source, so their build inputs stay out of core and cad, which are also
# selected as CI images on their own. pk's pinned revision links with the Linux-ABI compiler.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        binutils-riscv64-linux-gnu \
        clang \
        cmake \
        device-tree-compiler \
        file \
        gcc-riscv64-linux-gnu \
        libc6-dev-riscv64-cross \
    && rm -rf /var/lib/apt/lists/*

# The newlib toolchain is what a lab compiles with and what pk runs. The xpack
# release is pinned by version and by the digest of its archive.
ARG XPAK=15.2.0-1
RUN set -eux; \
    case "$(uname -m)" in \
        x86_64|amd64) xpack_arch=x64; xpack_sha=aaaa8060c914851a3e5ee1ba82cc3d6f80972f90638a05c6e823a37557a33758 ;; \
        aarch64|arm64) xpack_arch=arm64; xpack_sha=4e60e2a54c16385e4e2476d08240f857495d5a61609d97e1ee49f72875a6ec1e ;; \
        *) echo "no xpack build for $(uname -m)" >&2; exit 1 ;; \
    esac; \
    asset="xpack-riscv-none-elf-gcc-${XPAK}-linux-${xpack_arch}.tar.gz"; \
    curl --proto '=https' --tlsv1.2 -fsSL -o /tmp/xpack.tgz \
        "https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases/download/v${XPAK}/${asset}"; \
    echo "${xpack_sha}  /tmp/xpack.tgz" | sha256sum -c -; \
    tar -xzf /tmp/xpack.tgz -C /opt; \
    rm -f /tmp/xpack.tgz; \
    ln -s "/opt/xpack-riscv-none-elf-gcc-${XPAK}" /opt/riscv; \
    for tool in ar as ld nm objcopy objdump ranlib readelf strip; do \
        ln -sf "riscv-none-elf-$tool" "/opt/riscv/bin/riscv64-unknown-elf-$tool"; \
    done; \
    printf '%s\n' '#!/bin/sh' \
        'exec /opt/riscv/bin/riscv-none-elf-gcc -march=rv64gc -mabi=lp64d "$@"' \
        > /usr/local/bin/riscv64-unknown-elf-gcc; \
    printf '%s\n' '#!/bin/sh' \
        'exec /opt/riscv/bin/riscv-none-elf-g++ -march=rv64gc -mabi=lp64d "$@"' \
        > /usr/local/bin/riscv64-unknown-elf-g++; \
    chmod +x /usr/local/bin/riscv64-unknown-elf-gcc /usr/local/bin/riscv64-unknown-elf-g++; \
    riscv64-unknown-elf-gcc --version | head -n 1

ENV PATH=/opt/riscv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/oss-cad-suite/bin

# The simulator and the proxy kernel are not packaged, so they build from pinned revisions.
# device-tree-compiler is what spike's build reads. pk's pinned revision uses the older CSR names,
# which the Debian binutils still accepts and the newer newlib binutils does not, so pk builds with
# the Linux-ABI compiler while a lab compiles with the newlib one.
ARG SPIKE_REV=530af85d83781a3dae31a4ace84a573ec255fefa
ARG PK_REV=fafaedd2825054222ce2874bf4a90164b5b071d4
RUN set -eux; \
    git clone https://github.com/riscv-software-src/riscv-isa-sim.git /tmp/spike; \
    git -C /tmp/spike checkout "${SPIKE_REV}"; \
    git -C /tmp/spike submodule update --init --recursive; \
    mkdir /tmp/spike/build; \
    cd /tmp/spike/build; \
    ../configure --prefix=/usr/local; \
    make -j"$(nproc)"; \
    make install; \
    cd /; \
    rm -rf /tmp/spike; \
    git clone https://github.com/riscv-software-src/riscv-pk.git /tmp/pk; \
    git -C /tmp/pk checkout "${PK_REV}"; \
    mkdir /tmp/pk/build; \
    cd /tmp/pk/build; \
    CC=riscv64-linux-gnu-gcc ../configure --prefix=/usr/local --host=riscv64-unknown-elf \
        || { tail -40 config.log; exit 1; }; \
    make -j"$(nproc)"; \
    make install; \
    cd /; \
    rm -rf /tmp/pk; \
    test -x /usr/local/bin/spike; \
    test -f /usr/local/riscv64-unknown-elf/bin/pk; \
    printf '%s\n' '#include <stdio.h>' 'int main(void){printf("bench ok\n");return 0;}' > /tmp/bench.c; \
    riscv64-unknown-elf-gcc -static -o /tmp/bench /tmp/bench.c; \
    spike /usr/local/riscv64-unknown-elf/bin/pk /tmp/bench | grep -qx 'bench ok'; \
    rm -f /tmp/bench.c /tmp/bench; \
    riscv64-unknown-elf-gcc --version | head -n 1; \
    qemu-system-riscv64 --version | head -n 1

FROM riscv AS rust

ENV RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo \
    PATH=/usr/local/cargo/bin:/opt/riscv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/oss-cad-suite/bin

# The bare-metal targets, rust-src for a no-std build without a precompiled core, and the LLVM
# tools that size the result.
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
        | sh -s -- -y --profile minimal --default-toolchain stable \
    && rustup target add thumbv7em-none-eabihf riscv32imac-unknown-none-elf \
    && rustup component add rust-src llvm-tools-preview

FROM rust AS toolbox

# The Xtensa toolchain and the flashers. espup writes /root/export-esp.sh, which
# tools/toolchain/esp32-s3 sources when the linker is not already on the path.
RUN cargo install --locked espup espflash probe-rs-tools \
    && espup install \
    && test -f /root/export-esp.sh

# The Nordic DFU transport. A port is on the host; the tool is not.
RUN apt-get update \
    && apt-get install -y --no-install-recommends python3-pip \
    && pip3 install --no-cache-dir --break-system-packages adafruit-nrfutil \
    && rm -rf /var/lib/apt/lists/* \
    && adafruit-nrfutil version

WORKDIR /work
CMD ["bash"]

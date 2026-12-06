# Verification toolchain for this topic. Built once, then run without a network.
FROM debian:bookworm-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential ca-certificates python3 verilator yosys \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /work

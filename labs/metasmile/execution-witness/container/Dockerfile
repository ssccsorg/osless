# Verification toolchain for this topic, built once and then run without a
# network. Compose mounts the lab at run time and nothing is copied in, so
# editing the lab never invalidates this image; only this file and the base tag
# do. Everything needed is one apt layer, which is why a rebuild is one layer
# deep when the base moves and zero when it does not.
FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential ca-certificates python3 verilator yosys \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /work

SHELL := /bin/bash

GATE   ?= ../../../tools/gates/bench.py
GATE_PATH := $(shell python3 $(GATE) path 2>/dev/null)
ifneq ($(GATE_PATH),)
export PATH := $(GATE_PATH)
endif

CORES  ?= 4
TEST   ?= 0
DEVICE ?= --25k --package CABGA256 --speed 6

.PHONY: check test build-c6 lint synth pnr bitstream program-ecp5 hw-check-ecp5 seed-check-ecp5 flash-c6 hw-check-c6 clean

check:
	python3 $(GATE) check --need all --need cad --need rust --need icelink --need usb-serial

test:
	cargo test --release --manifest-path esp32-c6/Cargo.toml

build-c6:
	cargo build --release --manifest-path esp32-c6/Cargo.toml --target riscv32imac-unknown-none-elf --bin shrincs-c6

lint:
	$(MAKE) -C icesugar-pro lint

synth:
	$(MAKE) -C icesugar-pro synth CORES=$(CORES) TEST=$(TEST)

pnr:
	$(MAKE) -C icesugar-pro pnr CORES=$(CORES) TEST=$(TEST) DEVICE="$(DEVICE)"

bitstream:
	$(MAKE) -C icesugar-pro bitstream CORES=$(CORES) TEST=$(TEST) DEVICE="$(DEVICE)"

program-ecp5:
	$(MAKE) -C icesugar-pro program CORES=$(CORES) TEST=$(TEST) DEVICE="$(DEVICE)"

hw-check-ecp5:
	$(MAKE) -C icesugar-pro hw-check CORES=$(CORES) TEST=$(TEST) DEVICE="$(DEVICE)"

seed-check-ecp5:
	$(MAKE) -C icesugar-pro program CORES=$(CORES) TEST=1 DEVICE="$(DEVICE)"
	python3 icesugar-pro/tools/seed_check.py --samples 64
	$(MAKE) -C icesugar-pro program CORES=$(CORES) TEST=0 DEVICE="$(DEVICE)"

flash-c6: build-c6
	python3 $(GATE) flash esp32-c6 --elf esp32-c6/target/riscv32imac-unknown-none-elf/release/shrincs-c6

hw-check-c6: flash-c6
	python3 esp32-c6/tools/hw_check.py --timeout 180

clean:
	$(MAKE) -C icesugar-pro clean
	cargo clean --manifest-path esp32-c6/Cargo.toml

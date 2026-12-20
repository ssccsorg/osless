SHELL     := /bin/bash
VERILATOR ?= verilator
YOSYS     ?= yosys
NEXTPNR   ?= nextpnr-ecp5
ECPPACK   ?= ecppack
GATE      ?= ../../../tools/gates/bench.py
GATE_PATH := $(shell python3 $(GATE) path 2>/dev/null)
ifneq ($(GATE_PATH),)
export PATH := $(GATE_PATH)
endif

BUILD := build
DEVICE ?= --25k --package CABGA256 --speed 6

PROOF_RTL := \
	rtl/sha256_stream.v rtl/base11172.v rtl/fact_engine.v \
	rtl/fixture_loader.v rtl/framebuf.v rtl/st7735_fb.v \
	rtl/uart_tx.v rtl/uart_report.v rtl/media_fact_top.v
CAMERA_RTL := \
	rtl/sccb_master.v rtl/ov2640_cfg.v rtl/pll24.v rtl/cam_capture.v \
	rtl/framebuf.v rtl/st7735_fb.v rtl/uart_frame.v rtl/camera_view_top.v

LINT_FLAGS := -Wall -Wno-fatal -Wno-PINMISSING -Wno-UNUSEDSIGNAL -Wno-DECLFILENAME \
	-Wno-PINCONNECTEMPTY -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC
SIM_RTL := rtl/sha256_stream.v rtl/base11172.v rtl/fact_engine.v

.PHONY: all lint test vectors synth bitstream bitstreams camera-bitstream program hw-check pins container-check container-test clean

# The expected ROM is shared by the three fixture builds, and the LCD init ROM
# is read from one path, so parallel goals would race over the same file.
.NOTPARALLEL:
# Keep the synthesis and place-and-route intermediates so an unchanged image
# is not rebuilt on every `make bitstreams`.
MEDIA_FACT_CASES := good origin_b flip
MEDIA_FACT_JSONS := $(addprefix $(BUILD)/media_fact_,$(addsuffix .json,$(MEDIA_FACT_CASES)))
MEDIA_FACT_CONFIGS := $(addprefix $(BUILD)/media_fact_,$(addsuffix .config,$(MEDIA_FACT_CASES)))
.SECONDARY: $(MEDIA_FACT_JSONS) $(MEDIA_FACT_CONFIGS)

all: lint test synth

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/vectors.json: tools/vectors.py tests/ktema_identity_vectors.json | $(BUILD)
	python3 tools/vectors.py --out-dir $(BUILD)

vectors: $(BUILD)/vectors.json

$(BUILD)/obj_sha/tb_sha256: sim/tb_sha256.sv rtl/sha256_stream.v | $(BUILD)
	$(VERILATOR) --binary --timing -Wno-fatal -O2 --top-module tb_sha256 \
		--Mdir $(BUILD)/obj_sha sim/tb_sha256.sv rtl/sha256_stream.v -o tb_sha256

$(BUILD)/obj_base/tb_base11172: sim/tb_base11172.sv rtl/base11172.v | $(BUILD)
	$(VERILATOR) --binary --timing -Wno-fatal -O2 --top-module tb_base11172 \
		--Mdir $(BUILD)/obj_base sim/tb_base11172.sv rtl/base11172.v -o tb_base11172

$(BUILD)/obj_fact_image/tb_fact: sim/tb_fact_engine.sv $(SIM_RTL) | $(BUILD)
	$(VERILATOR) --binary --timing -Wno-fatal -O2 --top-module tb_fact_engine \
		--Mdir $(BUILD)/obj_fact_image sim/tb_fact_engine.sv $(SIM_RTL) -o tb_fact

$(BUILD)/obj_fact_media/tb_fact: sim/tb_fact_engine.sv $(SIM_RTL) | $(BUILD)
	$(VERILATOR) --binary --timing -Wno-fatal -O2 --top-module tb_fact_engine \
		-GORIGIN_SEL=1 --Mdir $(BUILD)/obj_fact_media sim/tb_fact_engine.sv $(SIM_RTL) -o tb_fact

$(BUILD)/obj_fixture/tb_fixture: sim/tb_fixture.sv rtl/fixture_loader.v | $(BUILD)
	$(VERILATOR) --binary --timing -Wno-fatal -O2 --top-module tb_fixture \
		--Mdir $(BUILD)/obj_fixture sim/tb_fixture.sv rtl/fixture_loader.v -o tb_fixture

$(BUILD)/obj_top_good/tb_media_fact: sim/tb_media_fact.sv $(PROOF_RTL) | $(BUILD)
	$(VERILATOR) --binary --timing -Wno-fatal -O2 --top-module tb_media_fact \
		-GFLIP_ENABLE=0 --Mdir $(BUILD)/obj_top_good sim/tb_media_fact.sv $(PROOF_RTL) -o tb_media_fact

$(BUILD)/obj_top_flip/tb_media_fact: sim/tb_media_fact.sv $(PROOF_RTL) | $(BUILD)
	$(VERILATOR) --binary --timing -Wno-fatal -O2 --top-module tb_media_fact \
		-GFLIP_ENABLE=1 --Mdir $(BUILD)/obj_top_flip sim/tb_media_fact.sv $(PROOF_RTL) -o tb_media_fact

test: $(BUILD)/vectors.json $(BUILD)/obj_sha/tb_sha256 $(BUILD)/obj_base/tb_base11172 \
      $(BUILD)/obj_fact_image/tb_fact $(BUILD)/obj_fact_media/tb_fact $(BUILD)/obj_fixture/tb_fixture \
      $(BUILD)/obj_top_good/tb_media_fact $(BUILD)/obj_top_flip/tb_media_fact
	python3 tools/test_all.py

pins:
	python3 tools/check_pins.py rtl/media_fact_top.v rtl/media_fact.lpf
	python3 tools/check_pins.py rtl/camera_view_top.v rtl/camera_view.lpf

container-check:
	python3 tools/check_container.py container/compose.yaml metasmile mediafact

container-test: container-check
	docker compose -f container/compose.yaml run --rm gate

lint: pins container-check $(BUILD)/vectors.json
	$(VERILATOR) --lint-only $(LINT_FLAGS) --top-module media_fact_top \
		-Irtl $(PROOF_RTL)
	$(VERILATOR) --lint-only $(LINT_FLAGS) --top-module camera_view_top \
		-Irtl $(CAMERA_RTL) sim/ecp5_pll_sim.v

# Build one fixture proof image. The target name selects the fixture image
# and the expected ROM: good, origin_b, or flip.
$(BUILD)/media_fact_%.json: $(BUILD)/vectors.json $(PROOF_RTL) | $(BUILD)
	@set -e; case "$*" in \
		good) flip=0; origin=0; expected=expected_good.hex ;; \
		origin_b) flip=0; origin=1; expected=expected_origin_b.hex ;; \
		flip) flip=1; origin=0; expected=expected_good.hex ;; \
		*) echo "unknown case $*; expected good, origin_b, or flip" >&2; exit 1 ;; \
	esac; \
	cp "$(BUILD)/$$expected" "$(BUILD)/expected.hex"; \
	$(YOSYS) -q -p "read_verilog -sv $(PROOF_RTL); \
		chparam -set FLIP_ENABLE $$flip -set ORIGIN_SEL $$origin media_fact_top; \
		synth_ecp5 -top media_fact_top -json $@"; \
	$(YOSYS) -p "read_json $@; stat" 2>&1 | tail -20

synth: $(BUILD)/media_fact_good.json

$(BUILD)/media_fact_%.config: $(BUILD)/media_fact_%.json rtl/media_fact.lpf
	$(NEXTPNR) $(DEVICE) --json $< --lpf rtl/media_fact.lpf --textcfg $@ --freq 25 2>&1 | tail -20

$(BUILD)/media_fact_%.bit: $(BUILD)/media_fact_%.config
	$(ECPPACK) --compress $< $@

bitstream: $(BUILD)/media_fact_good.bit
bitstreams: $(BUILD)/media_fact_good.bit $(BUILD)/media_fact_origin_b.bit $(BUILD)/media_fact_flip.bit

$(BUILD)/camera_view.json: $(CAMERA_RTL) | $(BUILD)
	$(YOSYS) -q -p "read_verilog -sv $(CAMERA_RTL); synth_ecp5 -top camera_view_top -json $@"

$(BUILD)/camera_view.config: $(BUILD)/camera_view.json rtl/camera_view.lpf
	$(NEXTPNR) $(DEVICE) --json $< --lpf rtl/camera_view.lpf --textcfg $@ --freq 25 2>&1 | tail -20

$(BUILD)/camera_view.bit: $(BUILD)/camera_view.config
	$(ECPPACK) --compress $< $@

camera-bitstream: $(BUILD)/camera_view.bit

program: bitstream
	python3 $(GATE) flash icesugar-pro --bitstream $(BUILD)/media_fact_good.bit

hw-check: bitstreams
	python3 tools/hw_check.py --all

clean:
	rm -rf $(BUILD)/*

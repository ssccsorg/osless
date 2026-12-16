SHELL := /bin/bash

YOSYS     ?= yosys
NEXTPNR   ?= nextpnr-ecp5
ECPPACK   ?= ecppack
VERILATOR ?= verilator

ROOT      := $(abspath .)
UPSTREAM  := $(ROOT)/upstream
RTL       := $(ROOT)/rtl
SIM       := $(ROOT)/sim
BUILD     := $(ROOT)/build
LOGS      := $(ROOT)/logs

CORES     ?= 4
TEST      ?= 0
NAME      := shrincs_icesugar_pro_c$(CORES)$(if $(filter-out 0,$(TEST)),_test,)
DEVICE    ?= --25k --package CABGA256 --speed 6
LPF       := $(RTL)/pins.lpf
GATE      ?= ../../../../tools/gates/bench.py
GATE_PATH := $(shell python3 $(GATE) path 2>/dev/null)
ifneq ($(GATE_PATH),)
export PATH := $(GATE_PATH)
endif

UPSTREAM_RTL := \
	$(UPSTREAM)/rtl/signer_card.v \
	$(UPSTREAM)/rtl/card_page.v \
	$(UPSTREAM)/rtl/rec_window.v \
	$(UPSTREAM)/rtl/signer_app.v \
	$(UPSTREAM)/rtl/rec_codec.v \
	$(UPSTREAM)/rtl/signer_ctl.v \
	$(UPSTREAM)/rtl/key_maker.v \
	$(UPSTREAM)/rtl/signer_page.v \
	$(UPSTREAM)/rtl/seed_source.v \
	$(UPSTREAM)/rtl/axi/axil_decoder.v \
	$(filter-out $(UPSTREAM)/rtl/regio/regio_rtu_rx.v,$(wildcard $(UPSTREAM)/rtl/regio/regio_*.v)) \
	$(UPSTREAM)/rtl/store.v \
	$(UPSTREAM)/rtl/key_mem.v \
	$(UPSTREAM)/rtl/signer.v \
	$(UPSTREAM)/rtl/control.v \
	$(UPSTREAM)/rtl/key_port.v \
	$(UPSTREAM)/rtl/msg_hash.v \
	$(UPSTREAM)/rtl/sf_words.v \
	$(UPSTREAM)/rtl/chains.v \
	$(UPSTREAM)/rtl/tree.v \
	$(UPSTREAM)/rtl/spine.v \
	$(UPSTREAM)/rtl/signature.v \
	$(UPSTREAM)/rtl/hash_engine.v \
	$(UPSTREAM)/rtl/msg_former.v \
	$(UPSTREAM)/rtl/req_sender.v \
	$(UPSTREAM)/rtl/words_out.v \
	$(UPSTREAM)/rtl/sha_pool.v \
	$(UPSTREAM)/rtl/sha_core.v \
	$(wildcard $(UPSTREAM)/rtl/axi/axis_*.v) \
	$(UPSTREAM)/rtl/byte_ram.v \
	$(UPSTREAM)/rtl/node_ram.v

RO_BANK  ?= $(RTL)/ro_bank_ecp5.v
PORT_RTL := $(RTL)/top.v $(RO_BANK) $(RTL)/regio_rtu_rx.v $(RTL)/flash_spi.v $(RTL)/flash_store.v
SOURCES  := $(PORT_RTL) $(UPSTREAM_RTL)

JSON := $(BUILD)/$(NAME).json
CFG  := $(BUILD)/$(NAME).config
BIT  := $(BUILD)/$(NAME).bit

.PHONY: all lint synth pnr bitstream program hw-check seed-check entropy-check clean

all: bitstream

$(BUILD) $(LOGS):
	mkdir -p $@

lint: | $(LOGS)
	$(VERILATOR) --lint-only -Wall --top-module shrincs_icesugar_pro \
		-I$(UPSTREAM)/rtl -I$(RTL) \
		$(SIM)/lint.vlt $(SIM)/ecp5_lut4_sim.v $(SOURCES) \
		> $(LOGS)/verilator_lint.log 2>&1; \
	status=$$?; cat $(LOGS)/verilator_lint.log; exit $$status

$(JSON): $(SOURCES) $(LPF) | $(BUILD) $(LOGS)
	$(YOSYS) -l $(LOGS)/synth_cores$(CORES).log -p \
		"read_verilog -I$(UPSTREAM)/rtl $(SOURCES); \
		 chparam -set CORES $(CORES) shrincs_icesugar_pro; \
		 chparam -set TEST $(TEST) shrincs_icesugar_pro; \
		 synth_ecp5 -top shrincs_icesugar_pro -json $@; \
		 stat -width" > /dev/null 2>&1; \
	status=$$?; tail -n 30 $(LOGS)/synth_cores$(CORES).log; exit $$status

synth: $(JSON)

$(CFG): $(JSON) $(LPF) | $(LOGS)
	$(NEXTPNR) $(DEVICE) --json $< --lpf $(LPF) --ignore-loops --textcfg $@ \
		> $(LOGS)/nextpnr_cores$(CORES).log 2>&1; \
	status=$$?; tail -n 35 $(LOGS)/nextpnr_cores$(CORES).log; exit $$status

pnr: $(CFG)

$(BIT): $(CFG) | $(LOGS)
	$(ECPPACK) --compress $< $@ > $(LOGS)/ecppack_cores$(CORES).log 2>&1; \
	status=$$?; cat $(LOGS)/ecppack_cores$(CORES).log; exit $$status

bitstream: $(BIT)

program: $(BIT)
	python3 $(GATE) flash icesugar-pro --bitstream $(BIT)

hw-check: program
	python3 tools/hw_check.py

seed-check:
	python3 tools/seed_check.py --samples 64

entropy-check:
	python3 tools/entropy_check.py --words 32768

clean:
	rm -rf $(BUILD)/* $(LOGS)/*

SHELL     := /bin/sh
VERILATOR ?= verilator
YOSYS     ?= yosys
CC        ?= cc

BUILD := build
RTL   := rtl/w_top.v rtl/w_core.v rtl/w_ring.v rtl/w_crc32.v rtl/w_uart_tx.v rtl/w_uart_rx.v
# Absolute paths: older Verilator resolves object deps from the build directory.
RTL_ABS := $(abspath $(RTL))
SIM_ABS := $(abspath sim/tb_witness.cpp)

# Simulation runs the link fast: DIV = CLK_HZ / BAUD = 16.
SIM_DIV  := 16
SIM_CLK  := 1843200
SIM_BAUD := 115200

# Board clock for synthesis. Set per carrier board.
BOARD_CLK := 25000000
DEVICE    := --25k --package CABGA256 --speed 6
LPF       := rtl/w_pins.lpf
NEXTPNR   ?= nextpnr-ecp5
ECPPACK   ?= ecppack
ICELINK   ?= /Volumes/iCELink
OCD       ?= openocd
IDCODE    ?= 0x41111043
CONTAINER := container
COMPOSE   := docker compose -f $(CONTAINER)/compose.yaml

# Clock probe: the candidate clock ball is the only thing that changes per run,
# and it is part of the artifact name so a changed ball cannot reuse an old
# build.
PROBE_CLK_SITE ?= P6
PROBE_LPF := $(BUILD)/clock_probe_$(PROBE_CLK_SITE).lpf
PROBE_SVF := $(BUILD)/clock_probe_$(PROBE_CLK_SITE).svf

# Event injector: used when no board drives the pins. Proves the datapath.
SELFTEST_EVENTS ?= 1200
ST_JSON := $(BUILD)/selftest_$(SELFTEST_EVENTS).json
ST_CFG  := $(BUILD)/selftest_$(SELFTEST_EVENTS).config
ST_SVF  := $(BUILD)/selftest_$(SELFTEST_EVENTS).svf

OCD_ARGS := -f interface/cmsis-dap.cfg \
            -c "transport select jtag" -c "adapter speed 1000" \
            -c "jtag newtap ecp5 tap -irlen 8 -expected-id $(IDCODE)" -c "init"

LINT_FLAGS := -Wall -Wno-fatal -Wno-PINMISSING -Wno-UNUSEDSIGNAL -Wno-DECLFILENAME

.PHONY: all lint sim test synth clean pins place bitstream svf jtag program clock-probe jtag-clock-probe selftest jtag-selftest container-check container-build container-test

all: lint sim test

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/obj_dir/witness_sim: $(RTL) sim/tb_witness.cpp | $(BUILD)
	$(VERILATOR) --cc --exe --build -O3 -j 0 $(LINT_FLAGS) \
		--top-module w_top -GCLK_HZ=$(SIM_CLK) -GBAUD=$(SIM_BAUD) \
		-CFLAGS "-DTB_DIV=$(SIM_DIV)" \
		-Mdir $(BUILD)/obj_dir $(RTL_ABS) $(SIM_ABS) -o witness_sim

lint: pins container-check
	$(VERILATOR) --lint-only $(LINT_FLAGS) --top-module w_top $(RTL_ABS)
	$(VERILATOR) --lint-only $(LINT_FLAGS) --top-module w_clock_probe \
		$(abspath rtl/w_clock_probe.v)

sim: $(BUILD)/obj_dir/witness_sim
	./$(BUILD)/obj_dir/witness_sim

$(BUILD)/witness: host/witness.c host/witness.h | $(BUILD)
	$(CC) -std=c11 -O2 -Wall -Wextra -o $@ host/witness.c

$(BUILD)/test_witness: host/witness.c host/witness.h tests/test_witness.c | $(BUILD)
	$(CC) -std=c11 -O2 -Wall -Wextra -DW_NO_MAIN -o $@ host/witness.c tests/test_witness.c

test: $(BUILD)/test_witness $(BUILD)/witness sim
	./$(BUILD)/test_witness
	./$(BUILD)/witness baseline $(BUILD)/capture.bin --out $(BUILD)/capture.json
	./$(BUILD)/witness verify $(BUILD)/capture.bin --baseline $(BUILD)/capture.json

$(BUILD)/witness.json: $(RTL) | $(BUILD)
	$(YOSYS) -q -p "read_verilog $(RTL); synth_ecp5 -top w_top -json $(BUILD)/witness.json"

synth: $(BUILD)/witness.json
	$(YOSYS) -p "read_verilog $(RTL); synth_ecp5 -top w_top -json $(BUILD)/witness.json" 2>&1 | tail -30

pins:
	python3 tools/check_pins.py rtl/w_top.v $(LPF) firmware/esp32/main/witness_probe.c

container-check:
	python3 tools/check_container.py $(CONTAINER)/compose.yaml metasmile execution-witness

container-build: container-check
	$(COMPOSE) build

container-test: container-build
	$(COMPOSE) run --rm gate

$(BUILD)/witness.config: $(BUILD)/witness.json $(LPF)
	@command -v $(NEXTPNR) >/dev/null 2>&1 || { \
		echo "$(NEXTPNR) is required for place and route; see docs/board.md"; exit 1; }
	$(NEXTPNR) $(DEVICE) --json $< --lpf $(LPF) --textcfg $@

$(BUILD)/witness.bit: $(BUILD)/witness.config
	@command -v $(ECPPACK) >/dev/null 2>&1 || { \
		echo "$(ECPPACK) is required for the bitstream"; exit 1; }
	$(ECPPACK) --compress $< $@

$(BUILD)/witness.svf: $(BUILD)/witness.config
	$(ECPPACK) --svf $@ $<

place: $(BUILD)/witness.config
bitstream: $(BUILD)/witness.bit
svf: $(BUILD)/witness.svf

jtag: $(BUILD)/witness.svf
	$(OCD) $(OCD_ARGS) -c "svf $<" -c "shutdown"

$(PROBE_LPF): rtl/w_clock_probe.lpf.in | $(BUILD)
	sed 's/@CLK_SITE@/$(PROBE_CLK_SITE)/' $< > $@

$(BUILD)/clock_probe.json: rtl/w_clock_probe.v | $(BUILD)
	$(YOSYS) -q -p "read_verilog $<; synth_ecp5 -top w_clock_probe -json $@"

$(PROBE_SVF:.svf=.config): $(BUILD)/clock_probe.json $(PROBE_LPF)
	@command -v $(NEXTPNR) >/dev/null 2>&1 || { \
		echo "$(NEXTPNR) is required for place and route; see docs/board.md"; exit 1; }
	$(NEXTPNR) $(DEVICE) --json $< --lpf $(PROBE_LPF) --textcfg $@

$(PROBE_SVF): $(PROBE_SVF:.svf=.config)
	$(ECPPACK) --svf $@ $<

clock-probe: $(PROBE_SVF)

jtag-clock-probe: $(PROBE_SVF)
	$(OCD) $(OCD_ARGS) -c "svf $<" -c "shutdown"

$(ST_JSON): $(RTL) | $(BUILD)
	$(YOSYS) -q -p "read_verilog $(RTL); \
		chparam -set SELFTEST 1 -set SELFTEST_EVENTS $(SELFTEST_EVENTS) w_top; \
		synth_ecp5 -top w_top -json $@"

$(ST_CFG): $(ST_JSON) $(LPF)
	@command -v $(NEXTPNR) >/dev/null 2>&1 || { \
		echo "$(NEXTPNR) is required for place and route; see docs/board.md"; exit 1; }
	$(NEXTPNR) $(DEVICE) --json $< --lpf $(LPF) --textcfg $@

$(ST_SVF): $(ST_CFG)
	$(ECPPACK) --svf $@ $<

selftest: $(ST_SVF)

jtag-selftest: $(ST_SVF)
	$(OCD) $(OCD_ARGS) -c "svf $<" -c "shutdown"

program: bitstream
	@test -d $(ICELINK) || { \
		echo "mount the iCELink disk first; expected at $(ICELINK)"; exit 1; }
	cp $(BUILD)/witness.bit $(ICELINK)/witness.bit
	@echo "copied to $(ICELINK); the iCELink programs on write"

clean:
	rm -rf $(BUILD)/*

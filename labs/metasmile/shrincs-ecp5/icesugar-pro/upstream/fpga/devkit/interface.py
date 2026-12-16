#!/usr/bin/env python3
"""
Periphery for the signer on the Efinix Ti375N1156 development kit, written
with the Efinity Interface Designer Python API. This file is the source of
truth; the .peri.xml and .pt.sdc it writes are build products.

    $EFINITY_HOME/bin/python3 interface.py <output dir> <clock MHz>

Board facts (from the vendor's example design for this kit): 25 MHz
reference on ball M23 into PLL_TR1 (external clock 1), LEDs on N6 M4 M3 T4
V2 U2, and the USB serial port on balls AC9 (FPGA to host) and AE10 (host
to FPGA).

Prints the PLL output frequency actually obtained, in Hz, on the last line.
"""
import os
import sys

PROJECT = "signer_devkit"
DEVICE = "Ti375N1156"
out_dir, target_mhz = sys.argv[1], float(sys.argv[2])

pt_home = os.environ.get("EFXPT_HOME", os.environ.get("EFINITY_HOME", "") + "/pt")
sys.path.append(pt_home + "/bin")
from api_service.design import DesignAPI                 # noqa: E402
from api_service.device import DeviceAPI                 # noqa: E402
import api_service.excp.design_excp as APIExcp           # noqa: E402

design = DesignAPI(is_verbose=True)
DeviceAPI(is_verbose=True)
design.create(PROJECT, DEVICE, out_dir)

# Every bank needs its mode select and voltage, or its pads stay off.
BANKS_1V8 = ["2A", "2B", "2C", "2D", "2E", "4A", "4B", "4C", "4D", "TR0"]
BANKS_3V3 = ["BL0", "BL1", "BL2", "BL3", "BR0", "BR1", "BR3", "BR4",
             "TL0", "TR1", "TR2", "TR3", "TR5"]
for bank, volts in [(b, "1.8") for b in BANKS_1V8] + [(b, "3.3") for b in BANKS_3V3]:
    design.set_device_property(bank, "DYNAMIC_VOLTAGE", "0", "IOBANK")
    design.set_mode_sel_name(bank, bank + "_MODE_SEL", bank)
    design.set_device_property(bank, "VOLTAGE", volts, "IOBANK")
design.set_device_property("TL1_TL5", "DYNAMIC_VOLTAGE", "0", "IOBANK")
design.set_mode_sel_name("TL1_TL5", "TL1_MODE_SEL", "TL1")
design.set_mode_sel_name("TL1_TL5", "TL5_MODE_SEL", "TL5")
design.set_device_property("TL1_TL5", "VOLTAGE", "1.8", "IOBANK")

# Outputs.
design.create_output_gpio("led", 5, 0)
for i, ball in enumerate(["N6", "M4", "M3", "T4", "V2", "U2"]):
    design.assign_pkg_pin("led[%d]" % i, ball)
design.create_output_gpio("uart_txd")
design.assign_pkg_pin("uart_txd", "AC9")
design.set_property("uart_txd", "IO_STANDARD", "3.3_V_LVCMOS")       # AC9 is in a 3.3 V bank
design.create_input_gpio("uart_rxd")
design.assign_pkg_pin("uart_rxd", "AE10")
design.set_property("uart_rxd", "IO_STANDARD", "3.3_V_LVCMOS")
design.set_property("uart_rxd", "PULL_OPTION", "WEAK_PULLUP")       # idle when nothing drives it

# PLL. Output 0 closes the feedback loop, so its frequency is fixed by the
# multiplier and its divider is not a way to change it. The design clock
# is output 1, which has a divider of its own. The calculator must run (it
# fills in settings nothing else does): it is asked for 100 and 250 MHz,
# which gives a 5000 MHz VCO, and output 1's divider is then set for the
# wanted frequency. Obtainable: 2500 / n MHz.
design.create_block("pll0", block_type="PLL")
design.gen_pll_ref_clock("pll0", pll_res="PLL_TR1", refclk_src="EXTERNAL",
                         refclk_name="pll_refclk", ext_refclk_no="1")
design.set_property("pll0", {"REFCLK_FREQ": "25.0", "CLKOUT0_EN": "1", "CLKOUT1_EN": "1"},
                    block_type="PLL")
design.auto_calc_pll_clock("pll0", {"CLKOUT0_FREQ": "100.0", "CLKOUT1_FREQ": "250.0",
                                    "CLKOUT0_PHASE": "0", "CLKOUT1_PHASE": "0"})


def prop(name):
    value = design.get_property("pll0", name, "PLL")
    return value[name] if isinstance(value, dict) else value


vco, post = float(prop("VCO_FREQ")), int(prop("O"))
divider = max(1, round(vco / post / target_mhz))
design.set_property("pll0", "CLKOUT1_DIV", str(divider), "PLL")
design.set_property("pll0", "CLKOUT0_PIN", "clk_fb", "PLL")          # must be named even though unused
design.set_property("pll0", "CLKOUT1_PIN", "clk", "PLL")
design.set_property("pll0", "LOCKED_PIN", "pll_locked", "PLL")

try:
    design.generate(enable_bitstream=False)              # this is the validity check
except APIExcp.PTDsgCheckException as e:
    print("Design check failed: %s" % e.get_msg(), file=sys.stderr)
    sys.exit(1)
design.save()

freq = float(prop("CLKOUT1_FREQ"))
print("PLL: VCO %s MHz, output divider %d, M %s N %s O %s" % (vco, divider, prop("M"), prop("N"), post))
print("CLK_HZ %d" % round(freq * 1e6))

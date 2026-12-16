#!/usr/bin/env python3
"""
Periphery for the signer on the Blitz V0.4 card (Ti375N484), written
with the Efinity Interface Designer Python API. This file is the source
of truth; the .peri.xml and .pt.sdc it writes are build products.

    $EFINITY_HOME/bin/python3 interface.py <output dir> <clock MHz>

Board facts: 33.3333 MHz reference on ball K6 into PLL_BR1 (external
clock 1); UART to the USB serial chip, FPGA transmit on F4 and receive on
F5; LEDs red L21, green L22, blue G6, active high; D2 controls the switch
between the FPGA and the board watchdog, high = open = watchdog disarmed;
the I2C bus (3.3 V, pulled up on the board) with the FRAM at address 0x57:
clock N20, data N22. The data net also reaches ball M22, which is left
alone, and the same bus goes to the USB serial chip's first channel, which
must not be driving it while the FPGA does.

Prints the PLL output frequency actually obtained, in Hz, on the last line.
"""
import os
import sys

PROJECT = "signer_blitz_v04"
DEVICE = "Ti375N484"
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
for bank, subs in (("BR0", ["BR0"]), ("BR3_BR4", ["BR3", "BR4"]), ("TR1", ["TR1"])):
    design.set_device_property(bank, "DYNAMIC_VOLTAGE", "0", "IOBANK")
    for sub in subs:
        design.set_mode_sel_name(bank, sub + "_MODE_SEL", sub)
    design.set_device_property(bank, "VOLTAGE", "3.3", "IOBANK")
for bank in ("4A_4B", "4C", "2D"):
    design.set_iobank_voltage(bank, "1.8")

V33, V18 = "3.3 V LVCMOS", "1.8 V LVCMOS"
for name, ball, std in (("led_r", "L21", V33), ("led_g", "L22", V33), ("led_b", "G6", V33),
                        ("uart_txd", "F4", V33), ("wdi_dis", "D2", V18)):
    design.create_output_gpio(name)
    design.set_property(name, "IO_STANDARD", std)
    design.assign_pkg_pin(name, ball)
design.create_input_gpio("uart_rxd")
design.set_property("uart_rxd", "IO_STANDARD", V33)
design.set_property("uart_rxd", "PULL_OPTION", "WEAK_PULLUP")
design.assign_pkg_pin("uart_rxd", "F5")

# The I2C bus: open drain, so each line is an input, an output held at 0, and an enable.
for name, ball in (("i2c_scl", "N20"), ("i2c_sda", "N22")):
    design.create_inout_gpio(name)
    design.set_property(name, "IO_STANDARD", V33)
    design.set_property(name, "IN_PIN", name + "_in")
    design.set_property(name, "OUT_PIN", name + "_out")
    design.set_property(name, "OE_PIN", name + "_oe")
    design.assign_pkg_pin(name, ball)

# PLL. Output 0 closes the feedback loop, so its frequency is fixed by the
# multiplier; the design clock is output 1, which has a divider of its own.
# The calculator must run (it fills in settings nothing else does): it is
# asked for 133.3333 and 250 MHz, and output 1's divider is then set for
# the wanted frequency.
design.create_block("pll0", block_type="PLL")
design.gen_pll_ref_clock("pll0", pll_res="PLL_BR1", refclk_src="EXTERNAL",
                         refclk_name="pll_refclk", ext_refclk_no="1")
design.set_property("pll_refclk", "IO_STANDARD", V33)
design.set_property("pll0", {"REFCLK_FREQ": "33.3333", "CLKOUT0_EN": "1", "CLKOUT1_EN": "1"},
                    block_type="PLL")
design.auto_calc_pll_clock("pll0", {"CLKOUT0_FREQ": "133.3333", "CLKOUT1_FREQ": "250.0",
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

#!/usr/bin/env python3
"""
Periphery for the signer on an Efinix Trion T20: A BUILD WITH NO BOARD
BEHIND IT, for size and timing only. PACKAGE in the environment names
the package: F256 (the default) or Q144.

    $EFINITY_HOME/bin/python3 interface.py <output dir> <clock MHz>

The clock comes straight in on a global clock pin (the pad GPIOL_24,
which both packages bring out), at whatever
frequency the build asks timing to be met for; there is no PLL. Every
other signal is put on the first ordinary pins the device offers, in
order. Nothing here matches a real board: a board would need its own
directory with its own pins.

Prints the pins chosen, and the clock frequency in Hz on the last line.
"""
import os
import sys

PROJECT = "signer_trion_t20"
DEVICE = "T20" + os.environ.get("PACKAGE", "F256")
CLOCK_PAD = "GPIOL_24"              # a global clock input
out_dir, target_mhz = sys.argv[1], float(sys.argv[2])

pt_home = os.environ.get("EFXPT_HOME", os.environ.get("EFINITY_HOME", "") + "/pt")
sys.path.append(pt_home + "/bin")
from api_service.design import DesignAPI                 # noqa: E402
from api_service.device import DeviceAPI                 # noqa: E402
import api_service.excp.design_excp as APIExcp           # noqa: E402

design = DesignAPI(is_verbose=True)
device = DeviceAPI(is_verbose=True)
design.create(PROJECT, DEVICE, out_dir)

# Ordinary pins: no alternate function, and a pad name with nothing after its number
# (the others double as configuration or clock pins).
pads = device.get_gpio_resource()
ordinary = [d["PACKAGE_PIN"] for name, d in sorted(pads.items())
            if d["ALT_CONN"] == "None" and d["PAD"] == name and name.startswith("GPIOR_")]
pins = iter(ordinary)
CLOCK_PIN = pads[CLOCK_PAD]["PACKAGE_PIN"]

design.create_input_clock_gpio("clk")
design.assign_pkg_pin("clk", CLOCK_PIN)

chosen = [("clk", CLOCK_PIN)]
for name in ("uart_txd", "led_ready", "led_busy"):
    design.create_output_gpio(name)
    chosen.append((name, next(pins)))
    design.assign_pkg_pin(*chosen[-1])
design.create_input_gpio("uart_rxd")
design.set_property("uart_rxd", "PULL_OPTION", "WEAK_PULLUP")
chosen.append(("uart_rxd", next(pins)))
design.assign_pkg_pin(*chosen[-1])
for name in ("i2c_scl", "i2c_sda"):                      # open drain: in, out and output enable
    design.create_inout_gpio(name)
    design.set_property(name, "IN_PIN", name + "_in")
    design.set_property(name, "OUT_PIN", name + "_out")
    design.set_property(name, "OE_PIN", name + "_oe")
    chosen.append((name, next(pins)))
    design.assign_pkg_pin(*chosen[-1])

try:
    design.generate(enable_bitstream=False)              # this is the validity check
except APIExcp.PTDsgCheckException as e:
    print("Design check failed: %s" % e.get_msg(), file=sys.stderr)
    sys.exit(1)
design.save()

print("PLL: none; pins " + ", ".join("%s %s" % c for c in chosen))
print("CLK_HZ %d" % round(target_mhz * 1e6))

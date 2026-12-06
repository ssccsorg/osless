#!/usr/bin/env python3
"""Check that the top-level ports, the constraints, and the probe pins agree.

Run from the lab directory. Exits nonzero on the first disagreement that would
otherwise be found only after place and route, or on hardware.
"""
import re
import sys

# ESP32-S3: 26 to 32 are the in-package flash bus, 19 and 20 are native USB,
# and 0, 3, 45, 46 strap the boot mode. An event line cannot use any of them.
S3_FLASH = set(range(26, 33))
S3_USB = {19, 20}
S3_STRAP = {0, 3, 45, 46}


def fail(msg):
    print("FAIL: " + msg)
    sys.exit(1)


def rtl_ports(path):
    src = open(path, encoding="utf-8").read()
    m = re.search(r"module\s+w_top\b.*?\)\s*\((.*?)\);", src, re.S)
    if not m:
        fail("w_top port list not found in " + path)
    ports = {}
    pat = r"(input|output|inout)\s+wire\s+(?:\[\s*(\d+)\s*:\s*(\d+)\s*\]\s+)?([A-Za-z_]\w*)"
    for _kind, hi, lo, name in re.findall(pat, m.group(1)):
        ports[name] = abs(int(hi) - int(lo)) + 1 if hi else 1
    if not ports:
        fail("no ports parsed from " + path)
    return ports


def constraints(path):
    src = open(path, encoding="utf-8").read()
    locate = re.findall(r'LOCATE\s+COMP\s+"([^"]+)"\s+SITE\s+"([^"]+)"', src)
    iobuf = re.findall(r'IOBUF\s+PORT\s+"([^"]+)"', src)
    return locate, iobuf


def probe_pins(path):
    src = open(path, encoding="utf-8").read()
    defs = dict(re.findall(r"#define\s+(STROBE|ID[0-3]|TAG[0-7])\s+(\d+)", src))
    return {k: int(v) for k, v in defs.items()}


def main():
    if len(sys.argv) != 4:
        print(__doc__)
        return 2
    ports = rtl_ports(sys.argv[1])
    locate, iobuf = constraints(sys.argv[2])
    pins = probe_pins(sys.argv[3])

    def base(name):
        return name.split("[", 1)[0]

    seen = {}
    for name, site in locate:
        if name in seen:
            fail("%s is located twice" % name)
        seen[name] = site
        if base(name) not in ports:
            fail("%s is constrained but is not a w_top port" % name)

    bits = 0
    for name, width in ports.items():
        have = [n for n in seen if base(n) == name]
        if width == 1:
            if name not in seen:
                fail("%s has no LOCATE" % name)
            bits += 1
        else:
            if len(have) != width:
                fail("%s needs %d bits, has %d" % (name, width, len(have)))
            bits += width
    for name in iobuf:
        if name not in seen:
            fail("%s has an IOBUF but no LOCATE" % name)

    if len(set(seen.values())) != len(seen):
        fail("two ports share a site")

    if len(pins) != 13:
        fail("expected 13 probe pins, found %d" % len(pins))
    if len(set(pins.values())) != 13:
        fail("the probe pin map has a duplicate GPIO")
    if any(not 0 <= p <= 48 for p in pins.values()):
        fail("a probe pin is outside the ESP32-S3 GPIO range")
    for name, p in sorted(pins.items()):
        if p in S3_FLASH:
            fail("%s is on GPIO%d, the in-package flash bus" % (name, p))
        if p in S3_USB:
            fail("%s is on GPIO%d, which is native USB" % (name, p))
        if p in S3_STRAP:
            fail("%s is on GPIO%d, a boot strapping pin" % (name, p))

    print("ports %d, bits %d, sites %d unique, probe pins %d unique: ok"
          % (len(ports), bits, len(seen), len(pins)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

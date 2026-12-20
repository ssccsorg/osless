#!/usr/bin/env python3
"""Check that a top module's ports and its LPF constraints agree."""
import re
import sys


def fail(message):
    print("FAIL: " + message)
    sys.exit(1)


def ports_of(path):
    source = open(path, encoding="utf-8").read()
    match = re.search(r"module\s+\w+\s*(?:#\s*\(.*?\)\s*)?\((.*?)\);", source, re.S)
    if not match:
        fail("module port list not found in " + path)
    ports = {}
    pattern = r"(input|output|inout)\s+wire\s+(?:\[\s*(\d+)\s*:\s*(\d+)\s*\]\s+)?([A-Za-z_]\w*)"
    for _kind, hi, lo, name in re.findall(pattern, match.group(1)):
        ports[name] = abs(int(hi) - int(lo)) + 1 if hi else 1
    return ports


def constraints_of(path):
    source = open(path, encoding="utf-8").read()
    locate = re.findall(r'LOCATE\s+COMP\s+"([^"]+)"\s+SITE\s+"([^"]+)"', source)
    iobuf = re.findall(r'IOBUF\s+PORT\s+"([^"]+)"', source)
    return locate, iobuf


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    ports = ports_of(sys.argv[1])
    locate, iobuf = constraints_of(sys.argv[2])
    if not ports:
        fail("no ports parsed from " + sys.argv[1])

    def base(name):
        return name.split("[", 1)[0]

    seen = {}
    for name, site in locate:
        if name in seen:
            fail(f"{name} is located twice")
        seen[name] = site
        if base(name) not in ports:
            fail(f"{name} is constrained but is not a port")

    expected = set()
    for name, width in ports.items():
        if width == 1:
            expected.add(name)
        else:
            expected.update(f"{name}[{bit}]" for bit in range(width))
    missing = sorted(expected - set(seen))
    if missing:
        fail("unconstrained ports: " + ", ".join(missing))
    if len(set(seen.values())) != len(seen):
        fail("two ports share a site")
    for name in iobuf:
        if name not in seen:
            fail(f"{name} has an IOBUF but no LOCATE")
    print(f"pins {sys.argv[2]}: {len(ports)} ports, {len(seen)} bits, {len(seen)} unique sites ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())

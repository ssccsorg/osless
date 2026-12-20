#!/usr/bin/env python3
"""Flash a mediafact image, capture the UART report, and compare the die's
answer with the host reference. The board and port are resolved by the bench
gate, never named here.
"""
import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
BENCH = Path(os.environ.get("BENCH", ROOT / "../../../tools/gates/bench.py")).resolve()
REPORT_LEN = 107
EXPECTED_FLAGS = {"good": 0x1F, "origin_b": 0x5F, "flip": 0x21}


def load_vectors():
    path = BUILD / "vectors.json"
    if not path.is_file():
        raise SystemExit(f"missing {path}; run make vectors first")
    return json.loads(path.read_text(encoding="utf-8"))


def parse_reports(blob):
    reports = []
    pos = 0
    while True:
        start = blob.find(b"\xa5\x01", pos)
        if start < 0 or start + REPORT_LEN > len(blob):
            return reports
        raw = blob[start:start + REPORT_LEN]
        coords = [int.from_bytes(raw[67 + 2 * k:69 + 2 * k], "big") for k in range(20)]
        if all(coord < 11172 for coord in coords):
            reports.append({
                "flags": raw[2],
                "content_hash": raw[3:35].hex(),
                "content_id": raw[35:67].hex(),
                "coordinates": coords,
            })
        pos = start + 1


def find_report(reports, case):
    for report in reversed(reports):
        if (report["content_hash"] == case["content_hash"]
                and report["content_id"] == case["content_id"]
                and report["coordinates"] == case["coordinates"]):
            return report
    return None


def capture(bitstream, seconds, port, report_file, no_flash):
    if report_file:
        return Path(report_file).read_bytes()
    if not no_flash:
        command = [sys.executable, str(BENCH), "flash", "icesugar-pro", "--bitstream", str(bitstream)]
        subprocess.run(command, check=True)
    command = [sys.executable, str(BENCH), "capture", "icesugar-pro", "--seconds", str(seconds)]
    if port:
        command += ["--port", port]
    result = subprocess.run(command, capture_output=True)
    if result.returncode != 0:
        message = result.stderr.decode("utf-8", errors="replace").strip()
        raise SystemExit(message or "the bench capture failed")
    return result.stdout


def check_case(name, vectors, bitstream, report_file, seconds, port, no_flash):
    case = vectors["cases"][name]
    image = Path(bitstream) if bitstream else BUILD / f"media_fact_{name}.bit"
    if not report_file and not image.is_file():
        raise SystemExit(f"missing {image}; run make bitstreams first")
    blob = capture(image, seconds, port, report_file, no_flash)
    reports = parse_reports(blob)
    report = find_report(reports, case)
    if report is None:
        raise SystemExit(
            f"{name}: no report with the host identity in {len(blob)} captured bytes "
            f"({len(reports)} framed reports)")
    flags = report["flags"]
    if flags != EXPECTED_FLAGS[name]:
        raise SystemExit(f"{name}: flags {flags:02x}, expected {EXPECTED_FLAGS[name]:02x}")
    bits = [f"{label}={(flags >> bit) & 1}" for bit, label in (
        (0, "valid"), (1, "hash_match"), (2, "id_match"), (3, "coord_match"),
        (4, "all_match"), (5, "flip"), (6, "origin"))]
    try:
        shown = image.resolve().relative_to(ROOT)
    except ValueError:
        shown = image
    print(f"case: {name}")
    print(f"bitstream: {shown}")
    print(f"flags: 0x{flags:02x} " + " ".join(bits))
    print(f"content_hash: {report['content_hash']}")
    print(f"content_id: {report['content_id']}")
    print(f"identifier: {case['identifier']}")
    if name == "good":
        print("PASS good: report matches the host reference and the expected ROM")
    elif name == "origin_b":
        print("PASS origin_b: report matches the host reference for the second origin")
    else:
        print("PASS flip: report matches the flipped host bytes and the ROM comparison refuses them")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--case", choices=("good", "origin_b", "flip"), action="append")
    parser.add_argument("--all", action="store_true")
    parser.add_argument("--bitstream")
    parser.add_argument("--report", help="parse a saved raw capture instead of the board")
    parser.add_argument("--seconds", type=float, default=4.0)
    parser.add_argument("--port")
    parser.add_argument("--no-flash", action="store_true", help="capture the running image instead of flashing")
    args = parser.parse_args(argv)

    names = ["good", "origin_b", "flip"] if args.all or not args.case else args.case
    if len(names) > 1 and args.bitstream:
        raise SystemExit("--bitstream applies to one case; use --all without it")
    vectors = load_vectors()
    for name in names:
        check_case(name, vectors, args.bitstream, args.report, args.seconds, args.port, args.no_flash)
    return 0


if __name__ == "__main__":
    sys.exit(main())

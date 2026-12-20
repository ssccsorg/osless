#!/usr/bin/env python3
"""Run the Verilator simulations and compare them with the Python reference."""
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
os.chdir(ROOT)
sys.path.insert(0, str(ROOT / "tools"))
import vectors  # noqa: E402

BUILD = ROOT / "build"


def run(argv):
    result = subprocess.run(argv, cwd=ROOT, text=True, capture_output=True)
    if result.returncode != 0:
        raise SystemExit(f"failed: {' '.join(argv)}\n{result.stdout}{result.stderr}")
    return result.stdout


def write_bytes(path, payload):
    with open(path, "w", encoding="utf-8") as handle:
        for byte in payload:
            handle.write(f"{byte:02x}\n")


def parse_lines(text, prefixes):
    out = {}
    for line in text.splitlines():
        parts = line.split()
        if parts and parts[0] in prefixes:
            out.setdefault(parts[0], []).append(parts[1:])
    return out


def test_fixture():
    out0, out1 = BUILD / "fixture_0.txt", BUILD / "fixture_1.txt"
    run([str(BUILD / "obj_fixture" / "tb_fixture"), f"+out0={out0}", f"+out1={out1}"])
    for path, flip in ((out0, False), (out1, True)):
        expected = vectors.fixture_payload(flip)
        words = [int.from_bytes(expected[2 * i:2 * i + 2], "big") for i in range(len(expected) // 2)]
        rows = [line.split() for line in path.read_text().splitlines() if line.strip()]
        if len(rows) != len(words):
            raise SystemExit(f"fixture {path.name}: {len(rows)} words, expected {len(words)}")
        for i, row in enumerate(rows):
            addr, word = int(row[0]), int(row[1], 16)
            if addr != i or word != words[i]:
                raise SystemExit(f"fixture {path.name}: word {i} is addr {addr} data {word:04x}")
    print("fixture   ok: 12800 words match for normal and flipped")


def test_sha():
    exe = BUILD / "obj_sha" / "tb_sha256"
    messages = [b"", b"abc", bytes(range(256))]
    for n in (55, 56, 57, 63, 64, 65, 119, 120, 121):
        messages.append(bytes((i * 17 + n) & 0xFF for i in range(n)))
    messages.append(vectors.fixture_payload(False))
    for index, message in enumerate(messages):
        path = BUILD / f"sha_case_{index}.hex"
        write_bytes(path, message)
        out = run([str(exe), f"+in={path}", f"+len={len(message)}"])
        got = next(line.split()[1] for line in out.splitlines() if line.startswith("D "))
        want = hashlib.sha256(message).hexdigest()
        if got != want:
            raise SystemExit(f"sha256 length {len(message)}: got {got}, want {want}")
    print(f"sha256    ok: {len(messages)} vectors including 25600-byte fixture")


def test_base():
    exe = BUILD / "obj_base" / "tb_base11172"
    for label in (b"mediafact-base-a", b"mediafact-base-b"):
        digest = hashlib.sha256(label).digest()
        path = BUILD / "base_case.hex"
        with open(path, "w", encoding="utf-8") as handle:
            for i in range(8):
                handle.write(f"{int.from_bytes(digest[4*i:4*i+4], 'big'):08x}\n")
        out = run([str(exe), f"+in={path}"])
        got = [int(line.split()[2]) for line in out.splitlines() if line.startswith("C ")]
        want = vectors.coords_of(digest)
        if got != want:
            raise SystemExit(f"base11172 {label!r}: got {got}, want {want}")
    print("base11172 ok: digest to coordinates matches the reference")


def test_fact():
    summary = json.load(open(BUILD / "vectors.json", encoding="utf-8"))
    cases = (
        ("good", "obj_fact_image", "payload_good.hex"),
        ("origin_b", "obj_fact_media", "payload_good.hex"),
        ("flip", "obj_fact_image", "payload_flip.hex"),
    )
    for name, obj, payload in cases:
        exe = BUILD / obj / "tb_fact"
        out = run([str(exe), f"+in={BUILD / payload}", "+len=25600"])
        fields = parse_lines(out, {"H", "I", "C"})
        got_hash = fields["H"][0][0]
        got_id = fields["I"][0][0]
        got_coords = [int(row[1]) for row in fields["C"]]
        case = summary["cases"][name]
        if got_hash != case["content_hash"]:
            raise SystemExit(f"fact {name}: hash disagrees")
        if got_id != case["content_id"]:
            raise SystemExit(f"fact {name}: id disagrees")
        if got_coords != case["coordinates"]:
            raise SystemExit(f"fact {name}: coordinates disagree")
    print("fact      ok: good, origin_b, and flip agree with the reference")


def test_report():
    import hw_check
    summary = json.load(open(BUILD / "vectors.json", encoding="utf-8"))
    for name, flags in (("good", 0x1F), ("origin_b", 0x5F), ("flip", 0x21)):
        case = summary["cases"][name]
        raw = (bytes([0xA5, 0x01, flags]) + bytes.fromhex(case["content_hash"])
               + bytes.fromhex(case["content_id"])
               + b"".join(coord.to_bytes(2, "big") for coord in case["coordinates"]))
        reports = hw_check.parse_reports(b"junk" + raw + raw)
        found = hw_check.find_report(reports, case)
        if found is None or found["flags"] != flags:
            raise SystemExit(f"report {name}: parser did not recover the report")
    print("report    ok: framed reports parse for all three cases")


def test_top():
    cases = (
        ("good", "obj_top_good", "expected_good.hex", 0x1F),
        ("flip", "obj_top_flip", "expected_flip.hex", 0x21),
    )
    for name, obj, expected, flags in cases:
        exe = BUILD / obj / "tb_media_fact"
        out = run([str(exe), f"+expected={BUILD / expected}", f"+flags={flags}"])
        if "TOP ok" not in out:
            raise SystemExit(f"top {name}: no pass line in output")
    print("top       ok: LCD tap, ROM compare, and UART report agree for good and flip")


def main():
    test_fixture()
    test_sha()
    test_base()
    test_fact()
    test_report()
    test_top()
    print("PASS: mediafact reference and RTL agree")
    return 0


if __name__ == "__main__":
    sys.exit(main())

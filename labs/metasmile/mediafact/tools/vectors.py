#!/usr/bin/env python3
"""Host reference for the mediafact experiment.

Builds the 160x80 RGB565 fixture, its SHA-256 content hash, the FIH
content_id digest, and the twenty base-11172 coordinates. Writes the expected
ROM images the FPGA compares against and a JSON summary.
"""
import argparse
import hashlib
import json
import os
import struct
import sys

WIDTH = 160
HEIGHT = 80
PALETTE = (0xFFFF, 0xFFE0, 0x07FF, 0x07E0, 0xF81F, 0xF800, 0x001F, 0x0000)
FLIP_X = 80
FLIP_Y = 40
BASE = 11172
ALPHABET = "0123456789abcdefghijklmnopqrstuvwxyz"


def fixture_payload(flip=False):
    """Row-major RGB565 bytes in the order the LCD receives them."""
    out = bytearray()
    for y in range(HEIGHT):
        for x in range(WIDTH):
            colour = PALETTE[x // 20]
            if x == 0 or x == WIDTH - 1 or y == 0 or y == HEIGHT - 1:
                colour = 0xFFFF
            if flip and x == FLIP_X and y == FLIP_Y:
                colour ^= 0x0001
            out.append((colour >> 8) & 0xFF)
            out.append(colour & 0xFF)
    return bytes(out)


def coords_of(digest):
    value = int.from_bytes(digest, "big")
    lsd = []
    for _ in range(20):
        lsd.append(value % BASE)
        value //= BASE
    if value:
        raise ValueError("digest does not fit 20 base-11172 digits")
    return list(reversed(lsd))


def base36_3(n):
    return ALPHABET[n // (36 * 36)] + ALPHABET[(n // 36) % 36] + ALPHABET[n % 36]


def identifier_of(coords):
    return "".join(base36_3(c) for c in coords)


def derive(payload, origin, creator, entity=0):
    content_hash = hashlib.sha256(payload).digest()
    message = content_hash + struct.pack("<H", entity) + origin.encode() + creator.encode()
    content_id = hashlib.sha256(message).digest()
    coords = coords_of(content_id)
    return {
        "content_hash": content_hash.hex(),
        "content_id": content_id.hex(),
        "coordinates": coords,
        "identifier": identifier_of(coords),
        "origin": origin,
        "creator": creator,
        "entity": entity,
    }


def expected_words(case):
    """36 32-bit words: 8 hash, 8 id digest, 20 coordinates (MSB first)."""
    h = bytes.fromhex(case["content_hash"])
    i = bytes.fromhex(case["content_id"])
    words = []
    for k in range(8):
        words.append(int.from_bytes(h[4 * k:4 * k + 4], "big"))
    for k in range(8):
        words.append(int.from_bytes(i[4 * k:4 * k + 4], "big"))
    words.extend(case["coordinates"])
    return words


def write_expected(path, case):
    with open(path, "w", encoding="utf-8") as handle:
        for word in expected_words(case):
            handle.write(f"{word:08x}\n")


def write_bytes_hex(path, payload):
    with open(path, "w", encoding="utf-8") as handle:
        for byte in payload:
            handle.write(f"{byte:02x}\n")


def check_identity_vectors(root):
    path = os.path.join(root, "tests", "ktema_identity_vectors.json")
    vectors = json.load(open(path, encoding="utf-8"))
    for vector in vectors["vectors"]:
        request = vector["input"]
        if "payload_utf8" not in request:
            continue
        payload = request["payload_utf8"].encode()
        case = derive(payload, request["origin"], request["creator"], request.get("entity", 0))
        if case["content_hash"] != request["payload_sha256"]:
            raise SystemExit(f"vector {vector['name']}: content hash disagrees with the vector")
        if case["identifier"] != vector["identifier"]:
            raise SystemExit(f"vector {vector['name']}: identifier disagrees with the vector")
    return len(vectors["vectors"])


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out-dir", default="build")
    args = parser.parse_args(argv)
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out = os.path.join(root, args.out_dir)
    os.makedirs(out, exist_ok=True)

    vectors = check_identity_vectors(root)

    good_payload = fixture_payload(False)
    flip_payload = fixture_payload(True)
    good = derive(good_payload, "image", "ecp5")
    origin_b = derive(good_payload, "media", "ecp5")
    flip = derive(flip_payload, "image", "ecp5")

    if good_payload == flip_payload:
        raise SystemExit("the flipped fixture equals the original")
    if good["content_hash"] != origin_b["content_hash"]:
        raise SystemExit("origin change moved the content hash")
    if good["content_id"] == origin_b["content_id"]:
        raise SystemExit("origin change did not move the content id")
    if good["content_hash"] == flip["content_hash"]:
        raise SystemExit("one-pixel flip did not move the content hash")
    if good["content_id"] == flip["content_id"]:
        raise SystemExit("one-pixel flip did not move the content id")

    cases = {"good": good, "origin_b": origin_b, "flip": flip}
    for name, case in cases.items():
        case["expected_file"] = f"expected_{name}.hex"
        write_expected(os.path.join(out, f"expected_{name}.hex"), case)

    write_bytes_hex(os.path.join(out, "payload_good.hex"), good_payload)
    write_bytes_hex(os.path.join(out, "payload_flip.hex"), flip_payload)

    summary = {
        "format": "mediafact-vectors/0.1",
        "mime_type": "image/rgb565",
        "width": WIDTH,
        "height": HEIGHT,
        "bytes": len(good_payload),
        "fixture_flip": {"x": FLIP_X, "y": FLIP_Y, "xor": 1},
        "identity_vectors_checked": vectors,
        "cases": cases,
    }
    with open(os.path.join(out, "vectors.json"), "w", encoding="utf-8") as handle:
        json.dump(summary, handle, indent=2)
        handle.write("\n")

    for name in ("good", "origin_b", "flip"):
        case = cases[name]
        print(f"{name:8s} content_hash={case['content_hash']}")
        print(f"{'':8s} content_id  ={case['content_id']}")
        print(f"{'':8s} identifier  ={case['identifier']}")
    print("reference: fixture and identity vectors match the host derivation")
    return 0


if __name__ == "__main__":
    sys.exit(main())

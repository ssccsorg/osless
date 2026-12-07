"""Project the execution-witness capture into run lines.

The capture is the report the observer sent and the ring dump that followed it. A record is a fact at the
cycle it was taken; the report's aggregates are measurements; the gate is an intent over the last record.
"""

import struct
from pathlib import Path

REPORT = 160
RECORD = 10


def parse(data):
    """Read the report and its dump. Raises when the capture is not one."""
    if len(data) < REPORT + 4:
        raise ValueError("the capture is shorter than a report and a dump header")
    report = data[:REPORT]
    dump = data[REPORT:]
    if dump[0:1] != b"D":
        raise ValueError("the capture carries no dump")
    count = int.from_bytes(dump[2:4], "big")
    events = []
    at = 4
    for _ in range(count):
        if at + RECORD > len(dump):
            raise ValueError("the dump stopped before its count")
        cycle = int.from_bytes(dump[at:at + 8], "little")
        byte = dump[at + 8]
        events.append((cycle, byte & 0x0F, dump[at + 9], byte >> 4))
        at += RECORD
    phases = []
    for index in range(4):
        begin = 96 + index * 8
        phases.append(struct.unpack("<HHHH", report[begin:begin + 8]))
    return {
        "total": int.from_bytes(report[8:16], "little"),
        "head": int.from_bytes(report[16:24], "little"),
        "base": int.from_bytes(report[24:32], "little"),
        "order": int.from_bytes(report[40:42], "little"),
        "balance": int.from_bytes(report[42:44], "little"),
        "open": int.from_bytes(report[44:46], "little"),
        "deadline": int.from_bytes(report[48:52], "little"),
        "cycles": int.from_bytes(report[56:64], "little"),
        "events": events,
        "phases": phases,
    }


def run_lines(entry, artifact, ident):
    """The lines after `seed 0`: a fact per record, the aggregates, and the gate over the last one."""
    path = Path(artifact)
    if not path.is_file():
        raise FileNotFoundError("the witness capture is missing at {}".format(path))
    parsed = parse(path.read_bytes())
    lines = ["fact e{} 10 {}/event".format(cycle, ident) for cycle, number, tag, flags in parsed["events"]]
    lines.append("measured events {} events {}/report".format(parsed["total"], ident))
    lines.append("measured order-violations {} violations {}/report".format(parsed["order"], ident))
    lines.append("measured balance-violations {} violations {}/report".format(parsed["balance"], ident))
    lines.append("measured deadline-misses {} misses {}/report".format(parsed["deadline"], ident))
    lines.append("measured open-sections {} mask {}/report".format(parsed["open"], ident))
    for index, (smallest, largest, missed, warned) in enumerate(parsed["phases"]):
        if smallest == 0xFFFF:
            continue
        lines.append("measured phase-{}-min {} cycles {}/phase-{}".format(index, smallest, ident, index))
        lines.append("measured phase-{}-max {} cycles {}/phase-{}".format(index, largest, ident, index))
    if parsed["events"]:
        clean = parsed["order"] == 0 and parsed["balance"] == 0 and parsed["deadline"] == 0 and parsed["open"] == 0
        lines.append("intent verify e{} check-gate".format(parsed["events"][-1][0]))
        lines.append("claim verify witness")
        lines.append("conclude verify {}".format("pass" if clean else "fail"))
    return lines


def summary(parsed):
    """The observed line a record carries, read off the report's own numbers."""
    clean = parsed["order"] == 0 and parsed["balance"] == 0 and parsed["deadline"] == 0 and parsed["open"] == 0
    measured = [phase for phase in parsed["phases"] if phase[0] != 0xFFFF]
    if measured:
        smallest = min(phase[0] for phase in measured)
        largest = max(phase[1] for phase in measured)
        phases = "phases {}/{}".format(smallest, largest) if smallest == largest else "phases {}..{}".format(smallest, largest)
    else:
        phases = "no phases"
    return "{} cycles={}; {} events, {} records; order {}, balance {}, deadline {}, open {:04X}; {}; {}".format(
        "PASS" if clean else "FAIL",
        parsed["cycles"],
        parsed["total"],
        len(parsed["events"]),
        parsed["order"],
        parsed["balance"],
        parsed["deadline"],
        parsed["open"],
        phases,
        "ACCEPT ok" if clean else "ACCEPT refused",
    )

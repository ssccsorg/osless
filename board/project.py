#!/usr/bin/env python3
"""Project the community's lab records into a board index.

The index is the input to the board renderer. It reads the record block a lab
already writes and adds nothing the lab did not state. A topic without a record
block stays in the index with `record: false`, so nothing disappears.
"""

import argparse
import json
import re
import sys
from pathlib import Path

RECORD_KEYS = ("target", "toolchain", "commit", "command", "expected", "observed", "adapter", "artifact")
RECORD_LINE = re.compile(r"^\s*(%s)\s*:\s*(.*?)\s*$" % "|".join(RECORD_KEYS))
FORMAT = "board-index/1"


def parse_record(text):
    """Return the record fields a README states, or None when it states no record.

    A record needs an expected and an observed value. Keys are read on a line of
    their own, so prose that names one does not count.
    """
    fields = {}
    for line in text.splitlines():
        match = RECORD_LINE.match(line)
        if match is None:
            continue
        key, value = match.group(1), match.group(2)
        if value and key not in fields:
            fields[key] = value
    if "expected" in fields and "observed" in fields:
        return fields
    return None


def scan(root):
    """One entry per topic under labs/<lab>/<topic>, sorted by id."""
    projects = []
    labs = Path(root) / "labs"
    if not labs.is_dir():
        return projects
    for readme in sorted(labs.glob("*/*/README.md")):
        lab = readme.parent.parent.name
        topic = readme.parent.name
        fields = parse_record(readme.read_text(encoding="utf-8", errors="replace"))
        entry = {
            "id": "{}/{}".format(lab, topic),
            "lab": lab,
            "topic": topic,
            "record": fields is not None,
        }
        if fields is not None:
            entry.update(fields)
        projects.append(entry)
    projects.sort(key=lambda item: item["id"])
    return projects


def build(root, source):
    return {"format": FORMAT, "source": source, "projects": scan(root)}


def main(argv=None):
    parser = argparse.ArgumentParser(description="Emit the board index from lab records.")
    parser.add_argument("--root", default=".", help="repository root holding labs/")
    parser.add_argument("--out", default="-", help="output path, or - for stdout")
    parser.add_argument("--source", default="", help="the commit the index describes")
    args = parser.parse_args(argv)

    text = json.dumps(build(args.root, args.source), indent=2, sort_keys=True) + "\n"
    if args.out == "-":
        sys.stdout.write(text)
    else:
        out = Path(args.out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(text, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Project the community's lab records into a board index.

The index is the input to the board renderer. It reads the record blocks a lab
already writes and adds nothing the lab did not state. A topic is a perspective:
each block it states is a view of it, so a topic with two runs is two entries. A
topic without a record block stays in the index with `record: false`, so nothing
disappears.
"""

import argparse
import json
import re
import sys
from pathlib import Path

RECORD_KEYS = ("view", "verdict", "answers", "target", "toolchain", "commit", "command", "expected", "observed", "adapter", "artifact")
RECORD_LINE = re.compile(r"^\s*(%s)\s*:\s*(.*?)\s*$" % "|".join(RECORD_KEYS))
FORMAT = "board-index/1"


def key_blocks(text):
    """Every run of key lines a README states, with the lines it spans.

    A block ends at the first line that is not a key, blank or prose, and a key
    the block already holds starts another one, so two runs stay two blocks.
    """
    lines = text.splitlines()
    found = []
    fields = {}
    start = None
    for number, line in enumerate(lines):
        match = RECORD_LINE.match(line)
        if match is not None:
            key, value = match.group(1), match.group(2)
            if start is None:
                start = number
            elif key in fields:
                found.append({"fields": fields, "start": start, "end": number})
                fields, start = {}, number
            if value:
                fields[key] = value
            continue
        if fields:
            found.append({"fields": fields, "start": start, "end": number})
            fields, start = {}, None
    if fields:
        found.append({"fields": fields, "start": start, "end": len(lines)})
    return found


def blocks(text):
    """The blocks that state a run: an expectation and what was observed."""
    return [block for block in key_blocks(text) if "expected" in block["fields"] and "observed" in block["fields"]]


def claims(text):
    """The fields of each block that states a question and no run yet."""
    return [
        block["fields"]
        for block in key_blocks(text)
        if "expected" in block["fields"] and "observed" not in block["fields"]
    ]


def records(text):
    """The record fields of each block, in the order the README states them."""
    return [block["fields"] for block in blocks(text)]


def scan(root):
    """One entry per view under labs/<lab>/<topic>, sorted by topic and view number.

    A record block is a run. A block that states an expectation and no run is a
    claim, and it is a view too: the question the lab has not answered yet. The
    runs come first, so a project opens on work rather than on a declaration.
    """
    projects = []
    labs = Path(root) / "labs"
    if not labs.is_dir():
        return projects
    for readme in sorted(labs.glob("*/*/README.md")):
        lab = readme.parent.parent.name
        topic = readme.parent.name
        topic_id = "{}/{}".format(lab, topic)
        text = readme.read_text(encoding="utf-8", errors="replace")
        for block in key_blocks(text):
            held = block["fields"]
            if "observed" in held and "expected" not in held:
                raise ValueError("{}: states an observation and no expectation".format(readme))
        views = [{"fields": fields, "record": True} for fields in records(text)]
        views += [{"fields": fields, "record": False, "claim": True} for fields in claims(text)]
        if not views:
            views = [{"fields": None, "record": False}]
        for number, view in enumerate(views, start=1):
            entry = {
                "id": topic_id if number == 1 else "{}#{}".format(topic_id, number),
                "topic_id": topic_id,
                "lab": lab,
                "topic": topic,
                "projection": number,
                "projections": len(views),
                "record": view["record"],
                "claim": view.get("claim", False),
            }
            if view["fields"] is not None:
                entry.update(view["fields"])
            projects.append(entry)
    projects.sort(key=lambda item: (item["topic_id"], item["projection"]))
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

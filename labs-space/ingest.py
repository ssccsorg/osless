#!/usr/bin/env python3
"""Write a lab's run into its record, so the lab space reads the run and not a hand copy.

The record block names an adapter; the adapter parses the capture and states the observed line. A topic may state
more than one view, so the capture selects the block that names it and only that block is rewritten.
"""

import argparse
import importlib
import re
import shutil
from pathlib import Path

import project


def adapter_named(name):
    return importlib.import_module("adapters." + name)


def block_of(blocks, capture):
    """The block the capture belongs to: the one whose artifact has the capture's file name."""
    held = [block for block in blocks if Path(block["fields"].get("artifact", "")).name == Path(capture).name]
    if len(held) != 1:
        stated = ", ".join(block["fields"].get("artifact", "no artifact") for block in blocks)
        raise ValueError("{} names no single record: {}".format(Path(capture).name, stated))
    return held[0]


def set_field(lines, block, key, value):
    """Set one `key: value` line inside a block, keeping the alignment the record uses."""
    pattern = re.compile(r"^(\s*%s\s*:\s*)(.*?)\s*$" % key)
    for number in range(block["start"], block["end"]):
        match = pattern.match(lines[number])
        if match is not None:
            lines[number] = match.group(1) + value
            return
    raise ValueError("the record has no {} line".format(key))


def ingest(topic, capture, commit):
    topic = Path(topic)
    capture = Path(capture)
    readme = topic / "README.md"
    text = readme.read_text(encoding="utf-8")
    blocks = project.blocks(text)
    if not blocks:
        raise ValueError("{}: states no record".format(readme))
    block = block_of(blocks, capture)
    fields = block["fields"]
    if not fields.get("adapter") or not fields.get("artifact"):
        raise ValueError("{}: the record names no adapter and artifact".format(readme))
    adapter = adapter_named(fields["adapter"])
    observed = adapter.summary(adapter.parse(capture.read_bytes()))
    lines = text.splitlines()
    set_field(lines, block, "commit", commit)
    set_field(lines, block, "observed", observed)
    readme.write_text("\n".join(lines) + "\n", encoding="utf-8")
    artifact = topic / fields["artifact"]
    artifact.parent.mkdir(parents=True, exist_ok=True)
    if artifact.resolve() != capture.resolve():
        shutil.copyfile(capture, artifact)
    return observed


def main(argv=None):
    parser = argparse.ArgumentParser(description="Write a lab run into its record.")
    parser.add_argument("--topic", required=True, help="the topic directory")
    parser.add_argument("--capture", required=True, help="the capture the gate wrote")
    parser.add_argument("--commit", required=True, help="the commit the run was made at")
    args = parser.parse_args(argv)
    print(ingest(args.topic, args.capture, args.commit))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

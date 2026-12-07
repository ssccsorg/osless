#!/usr/bin/env python3
"""Write a lab's run into its record, so the board reads the run and not a hand copy.

The record block names an adapter; the adapter parses the capture and states the observed line. This rewrites
the `commit` and `observed` lines and copies the capture the record's `artifact` names.
"""

import argparse
import importlib
import re
import shutil
from pathlib import Path

import project


def adapter_named(name):
    return importlib.import_module("adapters." + name)


def rewrite(text, key, value):
    """Set one `key: value` line, keeping the alignment the record uses."""
    pattern = re.compile(r"^(\s*%s\s*:\s*)(.*)$" % key, re.M)
    if not pattern.search(text):
        raise ValueError("the record has no {} line".format(key))
    return pattern.sub(lambda match: match.group(1) + value, text, count=1)


def ingest(topic, capture, commit):
    topic = Path(topic)
    capture = Path(capture)
    readme = topic / "README.md"
    text = readme.read_text(encoding="utf-8")
    fields = project.parse_record(text)
    if not fields or not fields.get("adapter"):
        raise ValueError("{}: the record names no adapter".format(readme))
    adapter = adapter_named(fields["adapter"])
    observed = adapter.summary(adapter.parse(capture.read_bytes()))
    text = rewrite(text, "commit", commit)
    text = rewrite(text, "observed", observed)
    readme.write_text(text, encoding="utf-8")
    record = topic / "record"
    record.mkdir(exist_ok=True)
    shutil.copyfile(capture, record / "capture.bin")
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

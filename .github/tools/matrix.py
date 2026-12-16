#!/usr/bin/env python3
"""Join each topic's ci.json into one GitHub Actions matrix.

A topic states its cells in `labs/<lab>/<topic>/ci.json`. Each cell is an entry
for `strategy.matrix.include`, so the file is the map and this script only joins
the cells and selects the ones a change touched.

    matrix.py --changed changed.txt >> "$GITHUB_OUTPUT"
    matrix.py --all-scopes --json

A cell states:

    id         unique in the topic
    runner     the GitHub runner label
    image      `topic` for the topic's container, or a toolbox stage
    target     the make targets the cell runs
    scope      `software`, or `hardware` for a cell that needs a board
    platform   the build platform, default linux/amd64
    device     optional, the part the cell builds or drives
    transport  optional, how the cell talks to the part

A change under `labs/<lab>/<topic>/` selects that topic. A change under
`tools/`, `libs/`, or `.github/` selects every topic, because shared units,
shared libraries, or the plan itself moved. No changed file selects every topic,
which is what a manual run uses.
"""

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REQUIRED = ("id", "runner", "image", "target", "scope")
IMAGES = {"topic", "core", "cad", "riscv", "rust", "toolbox"}
SCOPES = {"software", "hardware"}
SHARED = ("tools/", "libs/", ".github/")
KEEP = ("id", "runner", "image", "target", "scope", "platform", "device", "transport")


def cells_of(path):
    data = json.loads(path.read_text(encoding="utf-8"))
    topic = path.parent.relative_to(ROOT).as_posix()
    held = []
    seen = set()
    for cell in data.get("cells", []):
        missing = [key for key in REQUIRED if not cell.get(key)]
        if missing:
            raise SystemExit("%s: a cell needs %s" % (path, ", ".join(missing)))
        if cell["id"] in seen:
            raise SystemExit("%s: id %s is stated twice" % (path, cell["id"]))
        seen.add(cell["id"])
        if cell["image"] not in IMAGES:
            raise SystemExit(
                "%s: image %s is not one of %s"
                % (path, cell["image"], ", ".join(sorted(IMAGES)))
            )
        if cell["scope"] not in SCOPES:
            raise SystemExit(
                "%s: scope %s is not one of %s"
                % (path, cell["scope"], ", ".join(sorted(SCOPES)))
            )
        entry = {"topic": topic}
        for key in KEEP:
            value = cell.get(key)
            if key == "platform" and not value:
                value = "linux/amd64"
            if value:
                entry[key] = value
        held.append(entry)
    return held


def changed_paths(path):
    if path is None:
        return []
    return [line.strip() for line in Path(path).read_text(encoding="utf-8").splitlines() if line.strip()]


def main():
    parser = argparse.ArgumentParser(description="Emit the Actions matrix for the topics.")
    parser.add_argument("--changed", help="a file of changed paths, one per line")
    parser.add_argument("--all-scopes", action="store_true", help="include the hardware cells")
    parser.add_argument("--json", action="store_true", help="write the matrix object and nothing else")
    args = parser.parse_args()

    touched = changed_paths(args.changed)
    everything = any(path.startswith(SHARED) for path in touched)

    held = []
    for path in sorted(ROOT.glob("labs/*/*/ci.json")):
        topic = path.parent.relative_to(ROOT).as_posix()
        if touched and not everything and not any(
            path == topic or path.startswith(topic + "/") for path in touched
        ):
            continue
        for cell in cells_of(path):
            if not args.all_scopes and cell["scope"] != "software":
                continue
            held.append(cell)

    matrix = {"include": held}
    # One cell per image writes the build cache. Two cells building the same target would export
    # the same layers twice, and the second export cannot improve on the first.
    written = set()
    for cell in held:
        if cell["image"] == "topic" or cell["image"] in written:
            continue
        written.add(cell["image"])
        cell["cache_to"] = "true"

    if args.json:
        json.dump(matrix, sys.stdout, separators=(",", ":"))
        sys.stdout.write("\n")
        return 0
    print("matrix=" + json.dumps(matrix, separators=(",", ":")))
    print("any=" + ("true" if held else "false"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

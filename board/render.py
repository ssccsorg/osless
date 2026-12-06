#!/usr/bin/env python3
"""Render the board index as a skene board.

The board is a set of projects over the records the labs state. The run text
carries the structure; the prose (expected and observed) is a unit's own facts,
because a run's line is tokens and a sentence is not one.
"""

import argparse
import importlib
import json
import sys
from pathlib import Path

import project

FORMAT = "project/1"
MANIFEST_FORMAT = "board-manifest/1"
KNOWN_RESOURCES = {
    "channel", "kinds", "sims", "policy", "sources", "layout", "views", "words",
    "abilities", "record", "status", "clock", "place", "campaigns", "project",
}
VIEW = [0, 0, 640, 360]
AT = [320, 180]
MEMBER_PANEL = "osless-record"


def board_id(entry):
    """The address a unit and a record's origin share: a lab and a topic with no slash."""
    return "{}__{}".format(entry["lab"], entry["topic"])


def adapter_named(name):
    """The module a record names, loaded from the adapters beside this file."""
    return importlib.import_module("adapters." + name)


def run_text(entry, root="."):
    """One topic's run: the structure as tokens, the prose kept to the place."""
    ident = board_id(entry)
    lines = ["# {}/{}".format(entry["lab"], entry["topic"]), "seed 0"]
    if entry.get("adapter"):
        artifact = entry.get("artifact")
        if not artifact:
            raise ValueError("{}: an adapter without an artifact".format(ident))
        topic = Path(root) / "labs" / entry["lab"] / entry["topic"]
        lines.extend(adapter_named(entry["adapter"]).run_lines(entry, topic / artifact, ident))
    elif entry["record"]:
        size = len(entry["observed"].encode("utf-8"))
        lines.append("fact observed {} {}/observed".format(size, ident))
        lines.append("intent verify observed check-gate")
    else:
        lines.append("hint record none")
    return "\n".join(lines) + "\n"


def facts(entry):
    if not entry["record"]:
        return []
    return [
        {"label": key, "value": entry[key]}
        for key in ("target", "toolchain", "commit", "command", "expected", "observed")
        if entry.get(key)
    ]


def unit(entry):
    one = {"label": "{}/{}".format(entry["lab"], entry["topic"]), "at": {"record": list(AT)}}
    held = facts(entry)
    if held:
        one["icon"] = "reader"
        one["attributes"] = {"facts": held}
    return one


def place_of(entry, azimuth, count):
    """A project's place. More than one project means a cell each, so two labs do not share a direction."""
    ident = board_id(entry)
    place = {
        "view": list(VIEW),
        "sector": [azimuth, 40],
        "memberPanel": MEMBER_PANEL,
        "units": {ident: unit(entry)},
    }
    if count > 1:
        half = round(180.0 / count, 4)
        place["cell"] = [
            [round(azimuth - half, 4), 20],
            [round(azimuth + half, 4), 20],
            [round(azimuth + half, 4), 60],
            [round(azimuth - half, 4), 60],
        ]
    return place


def document(entry, azimuth, count):
    ident = board_id(entry)
    return {
        "format": FORMAT,
        "id": ident,
        "resources": [
            {"kind": "record", "at": "scenario/{}.txt".format(ident)},
            {"kind": "status", "at": "running" if entry["record"] else "idle"},
            {"kind": "clock", "at": {"record": "the run"}},
            {"kind": "place", "at": place_of(entry, azimuth, count)},
        ],
    }


def validate(board):
    """The checks skene's bundle reader makes, so a bad board fails here first."""
    seen = set()
    for document in board.get("projects", []):
        extra = [key for key in document if key not in ("format", "id", "resources")]
        if extra:
            raise ValueError("project {}: declares {}".format(document.get("id", "?"), ", ".join(extra)))
        if document.get("format") not in (None, FORMAT):
            raise ValueError("project {}: is written in {}".format(document["id"], document["format"]))
        if document["id"] in seen:
            raise ValueError("project {}: is declared twice".format(document["id"]))
        seen.add(document["id"])
        kinds = [resource["kind"] for resource in document["resources"]]
        unknown = [kind for kind in kinds if kind not in KNOWN_RESOURCES]
        if unknown:
            raise ValueError("project {}: no reader for {}".format(document["id"], ", ".join(unknown)))
        record = [resource for resource in document["resources"] if resource["kind"] == "record"]
        if len(record) != 1 or not isinstance(record[0]["at"], str) or not record[0]["at"]:
            raise ValueError("project {}: needs exactly one record path".format(document["id"]))
    return board


def assemble(entries, source):
    count = len(entries)
    documents = [
        document(entry, round(360.0 * index / count, 1) if count else 0.0, count)
        for index, entry in enumerate(entries)
    ]
    board = {
        "note": "One project per lab topic, read from the record the topic states. Generated by board/render.py.",
        "projects": documents,
    }
    manifest = {
        "format": MANIFEST_FORMAT,
        "source": source,
        "projects": [board_id(entry) for entry in entries],
    }
    return validate(board), manifest


def write(out_dir, board, manifest, entries, root="."):
    out = Path(out_dir)
    (out / "scenario").mkdir(parents=True, exist_ok=True)
    for entry in entries:
        target = out / "scenario" / "{}.txt".format(board_id(entry))
        target.write_text(run_text(entry, root), encoding="utf-8")
    (out / "projects.json").write_text(json.dumps(board, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def render(root, out_dir, source):
    entries = project.scan(root)
    board, manifest = assemble(entries, source)
    write(out_dir, board, manifest, entries, root)
    return board, manifest


def main(argv=None):
    parser = argparse.ArgumentParser(description="Render the board from lab records.")
    parser.add_argument("--root", default=".", help="repository root holding labs/")
    parser.add_argument("--out", default="out", help="output directory")
    parser.add_argument("--source", default="", help="the commit the board was built from")
    args = parser.parse_args(argv)

    board, _ = render(args.root, args.out, args.source)
    sys.stdout.write("board: {} projects\n".format(len(board["projects"])))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Render the board index as a skene board.

The board is a set of projects over the records the labs state. A topic is a
perspective and each view it states is a place; the views of one topic share a
sector so they read as one viewpoint. The run text carries the structure; the
prose (expected and observed) is a unit's own facts, because a run's line is
tokens and a sentence is not one.
"""

import argparse
import importlib
import json
import math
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
RING = 40.0  # degrees above the horizon a place stands at
STEP = 45.0  # degrees between the views one topic states


def rad(degrees):
    """A bearing in the radians the board reads."""
    return round(math.radians(degrees), 6)


def board_id(entry):
    """The address a unit and a record's origin share: the topic, and the view when a topic has more than one."""
    base = "{}__{}".format(entry["lab"], entry["topic"])
    return base if entry["projection"] == 1 else "{}__{}".format(base, entry["projection"])


def adapter_named(name):
    """The module a record names, loaded from the adapters beside this file."""
    return importlib.import_module("adapters." + name)


def run_text(entry, root="."):
    """One view's run: the structure as tokens, the prose kept to the place."""
    ident = board_id(entry)
    lines = ["# {}".format(entry["id"]), "seed 0"]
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
    one = {"label": entry["id"], "at": {"record": list(AT)}}
    held = facts(entry)
    if held:
        one["icon"] = "reader"
        one["attributes"] = {"facts": held}
    return one


def place_of(entry, azimuth, share, position, count, total):
    """A view's place. The topic owns the sector, and each of its views takes a cell inside it."""
    ident = board_id(entry)
    place = {
        "view": list(VIEW),
        "sector": [rad(azimuth), rad(RING)],
        "memberPanel": MEMBER_PANEL,
        "units": {ident: unit(entry)},
    }
    if total > 1:
        # One view keeps its topic's whole share; several take a fixed step, so they sit together.
        half = share / 2 if count == 1 else min(STEP, share / count) / 2
        centre = azimuth if count == 1 else azimuth + (2 * position - count + 1) * half
        place["cell"] = [
            [rad(centre - half), rad(RING - 20)],
            [rad(centre + half), rad(RING - 20)],
            [rad(centre + half), rad(RING + 20)],
            [rad(centre - half), rad(RING + 20)],
        ]
    return place


def document(entry, azimuth, share, position, count, total):
    ident = board_id(entry)
    return {
        "format": FORMAT,
        "id": ident,
        "resources": [
            {"kind": "record", "at": "scenario/{}.txt".format(ident)},
            {"kind": "status", "at": "running" if entry["record"] else "idle"},
            {"kind": "clock", "at": {"record": "the run"}},
            {"kind": "place", "at": place_of(entry, azimuth, share, position, count, total)},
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


def grouped(entries):
    """The entries in topic order, each topic with the views it holds."""
    topics = []
    for entry in entries:
        if not topics or topics[-1][0] != entry["topic_id"]:
            topics.append((entry["topic_id"], []))
        topics[-1][1].append(entry)
    return topics


def assemble(entries, source):
    topics = grouped(entries)
    total = len(entries)
    documents = []
    for index, (_, views) in enumerate(topics):
        share = round(360.0 / len(topics), 4)
        azimuth = round(share * index, 4)
        for position, entry in enumerate(views):
            documents.append(document(entry, azimuth, share, position, len(views), total))
    board = {
        "note": "One project per record a topic states: a topic is a perspective, each block it states a view of it. Generated by board/render.py.",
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

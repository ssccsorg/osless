#!/usr/bin/env python3
"""Render the lab space index as a skene board.

The lab space is one project per lab topic. A topic's record blocks are the runs it holds: the first is the
project's record, and each is a campaign read over its own run. The run text carries the structure; the
prose (expected and observed) is a unit's own facts, because a run's line is tokens and a sentence is not.
"""

import argparse
import importlib
import json
import math
import re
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


def rad(degrees):
    """A bearing in the radians the board reads."""
    return round(math.radians(degrees), 6)


def unit_id(entry):
    """The address a unit and a record's origin share: the topic, and the view when a topic has more than one."""
    base = "{}__{}".format(entry["lab"], entry["topic"])
    return base if entry["projection"] == 1 else "{}__{}".format(base, entry["projection"])


def adapter_named(name):
    """The module a record names, loaded from the adapters beside this file."""
    return importlib.import_module("adapters." + name)


def verdict_of(entry):
    """The outcome a record states, or None when it states none.

    An adapter is the instrument, so its capture states the outcome and the block does not repeat it.
    """
    stated = entry.get("verdict")
    if stated is None:
        return None
    if entry.get("adapter"):
        raise ValueError("{}: the adapter states the verdict, so the record does not".format(entry["id"]))
    if stated.lower() not in ("pass", "fail"):
        raise ValueError("{}: verdict is pass or fail".format(entry["id"]))
    return stated.lower()


def check_claim(entry):
    """A claim states a question: it has no run to describe and nothing to answer."""
    for key in ("adapter", "artifact", "verdict", "answers"):
        if entry.get(key):
            raise ValueError("{}: a claim states no {}".format(entry["id"], key))


def run_text(entry, root="."):
    """One view's run: the structure as tokens, the prose kept to the place."""
    ident = unit_id(entry)
    lines = ["# {}".format(entry["id"]), "seed 0"]
    if entry.get("claim"):
        check_claim(entry)
        size = len(entry["expected"].encode("utf-8"))
        lines.append("fact expected {} {}/expected".format(size, ident))
    elif entry.get("adapter"):
        artifact = entry.get("artifact")
        if not artifact:
            raise ValueError("{}: an adapter without an artifact".format(ident))
        topic = Path(root) / "labs" / entry["lab"] / entry["topic"]
        lines.extend(adapter_named(entry["adapter"]).run_lines(entry, topic / artifact, ident))
    elif entry["record"]:
        size = len(entry["observed"].encode("utf-8"))
        lines.append("fact observed {} {}/observed".format(size, ident))
        lines.append("intent verify observed check-gate")
        verdict = verdict_of(entry)
        if verdict:
            lines.append("conclude verify {}".format(verdict))
    else:
        lines.append("hint record none")
    return "\n".join(lines) + "\n"


def facts(entry):
    if not entry["record"] and not entry.get("claim"):
        return []
    return [
        {"label": key, "value": entry[key]}
        for key in (
            "view", "target", "toolchain", "commit", "command", "expected", "observed", "verdict", "answers"
        )
        if entry.get(key)
    ]


def unit(entry, position, count, answer=None):
    one = {"label": entry["id"], "at": {"record": unit_at(position, count)}}
    held = facts(entry)
    if answer is not None:
        held = held + [{"label": "answered by", "value": answer.get("view") or answer["id"]}]
    if held:
        one["icon"] = "reader"
        one["attributes"] = {"facts": held}
    return one


def unit_at(position, count):
    """Where a view stands inside the place: the middle when it is alone, a row when it has siblings."""
    if count == 1:
        return list(AT)
    return [round(VIEW[2] * (position + 0.5) / count, 1), AT[1]]


def answers_in(views):
    """The run that answers each claim, keyed by the claim's own address.

    A run names the claim it answers by the name the claim states, a claim is named once, and
    a topic answers one question with one run.
    """
    claims = {}
    for entry in views:
        if not entry.get("claim"):
            continue
        check_claim(entry)
        name = entry.get("view")
        if not name:
            continue
        if name in claims:
            raise ValueError("{}: is named {} like {}".format(entry["id"], name, claims[name]["id"]))
        claims[name] = entry
    held = {}
    for entry in views:
        name = entry.get("answers")
        if not name:
            continue
        if name not in claims:
            raise ValueError("{}: answers {}, which is no claim in this topic".format(entry["id"], name))
        claim = claims[name]
        if claim["id"] in held:
            raise ValueError(
                "{}: answers {}, which {} already answers".format(entry["id"], name, held[claim["id"]]["id"])
            )
        held[claim["id"]] = entry
    return held


def slug(name):
    """The name the frame reads as a campaign id: lower case, single dashes, no edges."""
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")


def campaigns(views):
    """One mission per view, read over that view's run.

    A campaign is named by its view, so the address of a mission does not move when a view is added.
    """
    answered = answers_in(views)
    held = []
    used = {}
    for number, entry in enumerate(views, start=1):
        if entry.get("claim"):
            objectives = [
                {
                    "id": "answer",
                    "title": "the run answered the question",
                    "when": {"any": [{"intent": "verify"}, {"fact": "observed"}]},
                }
            ]
            answer = answered.get(entry["id"])
            run = unit_id(answer) if answer else unit_id(entry)
        elif entry["record"]:
            objectives = [
                {
                    "id": "record",
                    "title": "the run wrote its record",
                    "when": {"count": {"kind": "fact", "atLeast": 1}},
                },
                {"id": "gate", "title": "the run reached the gate", "when": {"intent": "verify"}},
            ]
            if verdict_of(entry) or entry.get("adapter"):
                objectives.append({"id": "pass", "title": "the run passed its gate", "when": {"fact": "pass"}})
            run = unit_id(entry)
        else:
            continue
        name = entry.get("view")
        ident = slug(name) if name else "view-{}".format(number)
        if not ident:
            raise ValueError("{}: names no campaign".format(entry["id"]))
        if ident in used:
            raise ValueError("{}: names the campaign {}, which {} names".format(entry["id"], ident, used[ident]))
        used[ident] = entry["id"]
        held.append({
            "id": ident,
            "title": name or entry.get("target") or "{} view {}".format(entry["id"], number),
            "record": "scenario/{}.txt".format(run),
            "start": {"time": 0},
            "end": {"intent": "verify"},
            "objectives": objectives,
        })
    return held


def place_of(azimuth, share, views, total, answered):
    """The topic's place: one ground, and a unit standing on it for each view."""
    place = {
        "view": list(VIEW),
        "sector": [rad(azimuth), rad(RING)],
        "memberPanel": MEMBER_PANEL,
        "units": {
            unit_id(entry): unit(entry, position, len(views), answered.get(entry["id"]))
            for position, entry in enumerate(views)
        },
    }
    if total > 1:
        half = share / 2
        place["cell"] = [
            [rad(azimuth - half), rad(RING - 20)],
            [rad(azimuth + half), rad(RING - 20)],
            [rad(azimuth + half), rad(RING + 20)],
            [rad(azimuth - half), rad(RING + 20)],
        ]
    return place


def opening(views):
    """The run the project opens on: its first record, or its first declaration when it has none."""
    return next((view for view in views if view["record"]), views[0])


def document(views, azimuth, share, total):
    ident = unit_id(opening(views))
    answered = answers_in(views)
    resources = [
        {"kind": "record", "at": "scenario/{}.txt".format(ident)},
        {
            "kind": "status",
            "at": "running" if any(view["record"] or view.get("claim") for view in views) else "idle",
        },
        {"kind": "clock", "at": {"record": "the run"}},
    ]
    held = campaigns(views)
    if held:
        resources.append({"kind": "campaigns", "at": held})
    resources.append({"kind": "place", "at": place_of(azimuth, share, views, total, answered)})
    return {"format": FORMAT, "id": ident, "resources": resources}


def validate(board, runs):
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
        if record[0]["at"] not in runs:
            raise ValueError("project {}: opens on {}, which the build does not write".format(document["id"], record[0]["at"]))
        for held in (resource["at"] for resource in document["resources"] if resource["kind"] == "campaigns"):
            for campaign in missions(document["id"], held):
                if campaign["record"] not in runs:
                    raise ValueError(
                        "project {}: campaign {} names {}, which the build does not write".format(
                            document["id"], campaign["id"], campaign["record"]
                        )
                    )
    return board


def missions(project, held):
    """The spine of a campaign declaration: a named mission, read over a named run."""
    if not isinstance(held, list) or not held:
        raise ValueError("project {}: campaigns is a non-empty list".format(project))
    names = set()
    for position, campaign in enumerate(held):
        where = "project {}: campaigns[{}]".format(project, position)
        name = campaign.get("id")
        if not isinstance(name, str) or not re.match(r"^[a-z0-9][a-z0-9-]*$", name):
            raise ValueError("{}: id is a lower-case name".format(where))
        if name in names:
            raise ValueError("{}: id is the name of another campaign".format(where))
        names.add(name)
        if not campaign.get("title"):
            raise ValueError("{}: title is a name".format(where))
        if not campaign.get("record"):
            raise ValueError("{}: record is the run it is read over".format(where))
        for edge in ("start", "end"):
            if not isinstance(campaign.get(edge), dict):
                raise ValueError("{}: {} is a condition".format(where, edge))
    return held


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
    total = len(topics)
    documents = []
    for index, (_, views) in enumerate(topics):
        share = round(360.0 / total, 4)
        documents.append(document(views, round(share * index, 4), share, total))
    board = {
        "note": "One project per lab topic. Its record is the first run it states, and each run is a campaign read over its own. Generated by labs-space/render.py.",
        "projects": documents,
    }
    manifest = {
        "format": MANIFEST_FORMAT,
        "source": source,
        "projects": [unit_id(opening(views)) for _, views in topics],
        "runs": [unit_id(entry) for entry in entries],
    }
    runs = {"scenario/{}.txt".format(unit_id(entry)) for entry in entries}
    return validate(board, runs), manifest


def write(out_dir, board, manifest, entries, root="."):
    out = Path(out_dir)
    (out / "scenario").mkdir(parents=True, exist_ok=True)
    for entry in entries:
        target = out / "scenario" / "{}.txt".format(unit_id(entry))
        target.write_text(run_text(entry, root), encoding="utf-8")
    (out / "projects.json").write_text(json.dumps(board, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def render(root, out_dir, source):
    entries = project.scan(root)
    board, manifest = assemble(entries, source)
    write(out_dir, board, manifest, entries, root)
    return board, manifest


def main(argv=None):
    parser = argparse.ArgumentParser(description="Render the lab space from lab records.")
    parser.add_argument("--root", default=".", help="repository root holding labs/")
    parser.add_argument("--out", default="out", help="output directory")
    parser.add_argument("--source", default="", help="the commit the projection was built from")
    args = parser.parse_args(argv)

    board, _ = render(args.root, args.out, args.source)
    sys.stdout.write("lab space: {} projects\n".format(len(board["projects"])))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

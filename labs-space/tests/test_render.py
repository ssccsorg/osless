"""Tests for the lab space renderer."""

import json
import math
import sys
import tempfile
import unittest
from pathlib import Path

BOARD = Path(__file__).resolve().parents[1]
REPO = BOARD.parent
FIXTURES = BOARD / "tests" / "fixtures"
sys.path.insert(0, str(BOARD))

import project  # noqa: E402
import render  # noqa: E402


def held(board, ident, kind):
    document = next(item for item in board["projects"] if item["id"] == ident)
    return next((item["at"] for item in document["resources"] if item["kind"] == kind), None)


class Board(unittest.TestCase):
    def setUp(self):
        self.entries = project.scan(FIXTURES)
        self.board, self.manifest = render.assemble(self.entries, "test")

    def test_every_topic_is_a_project(self):
        self.assertEqual(
            [item["id"] for item in self.board["projects"]],
            [
                "alpha__one",
                "alpha__two",
                "beta__pair",
                "delta__ask",
                "epsilon__answered",
                "gamma__open",
            ],
        )

    def test_every_project_has_a_record(self):
        for document in self.board["projects"]:
            kinds = [resource["kind"] for resource in document["resources"]]
            self.assertIn("record", kinds)

    def test_prose_is_a_unit_fact(self):
        place = held(self.board, "alpha__one", "place")
        labels = [fact["label"] for fact in place["units"]["alpha__one"]["attributes"]["facts"]]
        self.assertIn("expected", labels)
        self.assertIn("observed", labels)

    def test_no_record_topic_has_no_facts_and_no_campaign(self):
        place = held(self.board, "alpha__two", "place")
        self.assertNotIn("attributes", place["units"]["alpha__two"])
        self.assertIsNone(held(self.board, "alpha__two", "campaigns"))

    def test_each_view_stands_in_the_place(self):
        place = held(self.board, "beta__pair", "place")
        self.assertEqual(sorted(place["units"]), ["beta__pair", "beta__pair__2"])
        self.assertEqual(place["units"]["beta__pair__2"]["label"], "beta/pair#2")
        self.assertNotEqual(place["units"]["beta__pair"]["at"], place["units"]["beta__pair__2"]["at"])

    def test_each_view_is_a_campaign_read_over_its_own_run(self):
        missions = held(self.board, "beta__pair", "campaigns")
        self.assertEqual([mission["id"] for mission in missions], ["emulator", "silicon"])
        self.assertEqual(
            [mission["record"] for mission in missions],
            ["scenario/beta__pair.txt", "scenario/beta__pair__2.txt"],
        )
        self.assertEqual(
            [mission["title"] for mission in missions],
            ["emulator", "silicon"],
        )

    def test_a_campaign_is_named_by_its_view_and_falls_back_to_its_place(self):
        self.assertEqual(
            [mission["id"] for mission in held(self.board, "epsilon__answered", "campaigns")],
            ["bench", "question"],
        )
        one = next(entry for entry in self.entries if entry["id"] == "alpha/one")
        self.assertIsNone(one.get("view"))
        self.assertEqual([mission["id"] for mission in held(self.board, "alpha__one", "campaigns")], ["view-1"])

    def test_two_view_names_that_read_as_one_id_are_refused(self):
        views = [
            {
                "id": "a/b#1",
                "lab": "a",
                "topic": "b",
                "projection": 1,
                "view": "A B",
                "record": True,
                "expected": "e",
                "observed": "o",
            },
            {
                "id": "a/b#2",
                "lab": "a",
                "topic": "b",
                "projection": 2,
                "view": "a-b",
                "record": True,
                "expected": "e",
                "observed": "o",
            },
        ]
        with self.assertRaises(ValueError):
            render.campaigns(views)

    def test_a_view_name_that_reads_as_no_id_is_refused(self):
        views = [
            {
                "id": "a/b",
                "lab": "a",
                "topic": "b",
                "projection": 1,
                "view": "***",
                "record": True,
                "expected": "e",
                "observed": "o",
            }
        ]
        with self.assertRaises(ValueError):
            render.campaigns(views)

    def test_a_claim_is_an_open_campaign(self):
        missions = held(self.board, "delta__ask", "campaigns")
        self.assertEqual([mission["id"] for mission in missions], ["question"])
        self.assertEqual([objective["id"] for objective in missions[0]["objectives"]], ["answer"])
        ask = next(entry for entry in self.entries if entry["id"] == "delta/ask")
        self.assertEqual(
            render.run_text(ask),
            "# delta/ask\nseed 0\nfact expected {} delta__ask/expected\n".format(
                len(ask["expected"].encode("utf-8"))
            ),
        )

    def test_an_answered_claim_is_read_over_its_answer(self):
        missions = held(self.board, "epsilon__answered", "campaigns")
        self.assertEqual([mission["title"] for mission in missions], ["bench", "question"])
        question = missions[1]
        self.assertEqual(question["record"], "scenario/epsilon__answered.txt")
        self.assertEqual([objective["id"] for objective in question["objectives"]], ["answer"])

    def test_the_answer_is_a_fact_on_both_views(self):
        place = held(self.board, "epsilon__answered", "place")
        run = place["units"]["epsilon__answered"]["attributes"]["facts"]
        self.assertIn({"label": "answers", "value": "question"}, run)
        claim = place["units"]["epsilon__answered__2"]["attributes"]["facts"]
        self.assertIn({"label": "answered by", "value": "bench"}, claim)

    def test_a_run_that_answers_no_claim_is_refused(self):
        views = [dict(entry) for entry in self.entries if entry["topic_id"] == "epsilon/answered"]
        views[0]["answers"] = "nothing"
        with self.assertRaises(ValueError):
            render.campaigns(views)

    def test_an_answer_in_another_topic_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            for where, text in (
                ("labs/a/ask", "view:      question\nexpected:  one\n"),
                (
                    "labs/b/run",
                    "view:      bench\nexpected:  two\nobserved:  two\nanswers:   question\n",
                ),
            ):
                directory = Path(tmp) / where
                directory.mkdir(parents=True)
                (directory / "README.md").write_text(text, encoding="utf-8")
            with self.assertRaises(ValueError):
                render.assemble(project.scan(tmp), "test")

    def test_two_runs_answering_one_claim_are_refused(self):
        views = [dict(entry) for entry in self.entries if entry["topic_id"] == "epsilon/answered"]
        second = dict(views[0])
        second["id"] = "epsilon/answered#3"
        views.append(second)
        with self.assertRaises(ValueError):
            render.campaigns(views)

    def test_a_claim_that_answers_is_refused(self):
        views = [dict(entry) for entry in self.entries if entry["topic_id"] == "epsilon/answered"]
        claim = next(view for view in views if view["claim"])
        claim["answers"] = "question"
        with self.assertRaises(ValueError):
            render.campaigns(views)

    def test_two_claims_with_one_name_are_refused(self):
        views = [
            {"id": "a/b#1", "view": "question", "record": False, "claim": True, "expected": "one"},
            {"id": "a/b#2", "view": "question", "record": False, "claim": True, "expected": "two"},
        ]
        with self.assertRaises(ValueError):
            render.campaigns(views)

    def test_a_claim_with_a_run_is_refused(self):
        claim = {
            "id": "a/b",
            "lab": "a",
            "topic": "b",
            "projection": 1,
            "projections": 1,
            "record": False,
            "claim": True,
            "view": "question",
            "expected": "one",
            "adapter": "witness",
            "artifact": "record/capture.bin",
        }
        with self.assertRaises(ValueError):
            render.run_text(claim)

    def test_a_claim_with_a_verdict_is_refused(self):
        claim = {
            "id": "a/b",
            "lab": "a",
            "topic": "b",
            "projection": 1,
            "projections": 1,
            "record": False,
            "claim": True,
            "view": "question",
            "expected": "one",
            "verdict": "pass",
        }
        with self.assertRaises(ValueError):
            render.run_text(claim)

    def test_a_claim_is_not_a_run(self):
        self.assertEqual(held(self.board, "delta__ask", "record"), "scenario/delta__ask.txt")
        place = held(self.board, "delta__ask", "place")
        facts = place["units"]["delta__ask"]["attributes"]["facts"]
        self.assertIn("expected", [fact["label"] for fact in facts])
        self.assertNotIn("observed", [fact["label"] for fact in facts])

    def test_a_claim_keeps_the_project_running(self):
        self.assertEqual(held(self.board, "delta__ask", "status"), "running")
        self.assertEqual(held(self.board, "alpha__two", "status"), "idle")

    def test_a_stated_verdict_adds_the_pass_objective(self):
        missions = held(self.board, "beta__pair", "campaigns")
        self.assertEqual(
            [objective["id"] for objective in missions[0]["objectives"]],
            ["record", "gate", "pass"],
        )
        self.assertEqual(
            [objective["id"] for objective in missions[1]["objectives"]],
            ["record", "gate"],
        )

    def test_a_stated_verdict_concludes_the_run(self):
        passes = next(entry for entry in self.entries if entry["id"] == "beta/pair")
        fails = next(entry for entry in self.entries if entry["id"] == "gamma/open")
        self.assertTrue(render.run_text(passes).endswith("conclude verify pass\n"))
        self.assertTrue(render.run_text(fails).endswith("conclude verify fail\n"))

    def test_a_failed_view_keeps_its_pass_objective(self):
        missions = held(self.board, "gamma__open", "campaigns")
        self.assertEqual(
            [objective["id"] for objective in missions[0]["objectives"]],
            ["record", "gate", "pass"],
        )

    def test_an_unknown_verdict_is_refused(self):
        entry = dict(next(entry for entry in self.entries if entry["id"] == "gamma/open"))
        entry["verdict"] = "mostly"
        with self.assertRaises(ValueError):
            render.run_text(entry)

    def test_a_record_with_an_adapter_states_no_verdict(self):
        entry = next(entry for entry in project.scan(REPO) if entry["id"] == "metasmile/execution-witness")
        self.assertIsNone(render.verdict_of(dict(entry)))
        stated = dict(entry)
        stated["verdict"] = "pass"
        with self.assertRaises(ValueError):
            render.verdict_of(stated)

    def test_a_view_without_a_name_is_titled_by_its_target(self):
        missions = held(self.board, "alpha__one", "campaigns")
        self.assertEqual([mission["title"] for mission in missions], ["qemu-riscv64-virt"])

    def test_the_view_name_is_a_fact(self):
        place = held(self.board, "beta__pair", "place")
        labels = [fact["label"] for fact in place["units"]["beta__pair__2"]["attributes"]["facts"]]
        self.assertEqual(labels[0], "view")

    def test_each_topic_takes_its_share(self):
        alone = held(self.board, "alpha__one", "place")
        self.assertAlmostEqual(math.degrees(alone["cell"][1][0] - alone["cell"][0][0]), 60.0, places=3)

    def test_every_cell_holds_its_sector(self):
        for ident in (
            "alpha__one",
            "alpha__two",
            "beta__pair",
            "delta__ask",
            "epsilon__answered",
            "gamma__open",
        ):
            place = held(self.board, ident, "place")
            yaws = [corner[0] for corner in place["cell"]]
            self.assertLessEqual(min(yaws), place["sector"][0])
            self.assertGreaterEqual(max(yaws), place["sector"][0])

    def test_run_text_structure(self):
        one = next(entry for entry in self.entries if entry["id"] == "alpha/one")
        two = next(entry for entry in self.entries if entry["id"] == "alpha/two")
        size = len(one["observed"].encode("utf-8"))
        self.assertEqual(
            render.run_text(one),
            "# alpha/one\nseed 0\nfact observed {} alpha__one/observed\nintent verify observed check-gate\n".format(size),
        )
        self.assertEqual(render.run_text(two), "# alpha/two\nseed 0\nhint record none\n")

    def test_each_view_writes_its_own_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            render.write(tmp, self.board, self.manifest, self.entries, FIXTURES)
            written = sorted(path.name for path in (Path(tmp) / "scenario").glob("*.txt"))
            self.assertEqual(
                written,
                [
                    "alpha__one.txt",
                    "alpha__two.txt",
                    "beta__pair.txt",
                    "beta__pair__2.txt",
                    "delta__ask.txt",
                    "epsilon__answered.txt",
                    "epsilon__answered__2.txt",
                    "gamma__open.txt",
                ],
            )
            for mission in held(self.board, "beta__pair", "campaigns"):
                self.assertTrue((Path(tmp) / mission["record"]).is_file())
            self.assertEqual(json.loads((Path(tmp) / "projects.json").read_text(encoding="utf-8")), self.board)

    def test_a_campaign_without_a_name_is_refused(self):
        bad = {
            "projects": [
                {
                    "format": "project/1",
                    "id": "x",
                    "resources": [
                        {"kind": "record", "at": "r.txt"},
                        {"kind": "campaigns", "at": [{"id": "Not A Slug", "title": "t", "start": {"time": 0}}]},
                    ],
                }
            ]
        }
        with self.assertRaises(ValueError):
            render.validate(bad, set())

    def test_a_campaign_that_names_no_run_is_refused(self):
        bad = {
            "projects": [
                {
                    "format": "project/1",
                    "id": "x",
                    "resources": [
                        {"kind": "record", "at": "scenario/x.txt"},
                        {
                            "kind": "campaigns",
                            "at": [
                                {
                                    "id": "view-1",
                                    "title": "t",
                                    "record": "scenario/missing.txt",
                                    "start": {"time": 0},
                                    "end": {"intent": "verify"},
                                }
                            ],
                        },
                    ],
                }
            ]
        }
        with self.assertRaises(ValueError):
            render.validate(bad, {"scenario/x.txt"})

    def test_validate_refuses_an_extra_field(self):
        bad = {
            "projects": [
                {
                    "format": "project/1",
                    "id": "x",
                    "resources": [{"kind": "record", "at": "r.txt"}],
                    "note": "a project is its id and its resources",
                }
            ]
        }
        with self.assertRaises(ValueError):
            render.validate(bad, set())

    def test_every_place_declares_the_record_panel(self):
        for document in self.board["projects"]:
            place = next(item["at"] for item in document["resources"] if item["kind"] == "place")
            self.assertEqual(place["memberPanel"], "osless-record")

    def test_each_place_has_a_cell_when_more_than_one(self):
        cells = []
        for document in self.board["projects"]:
            place = next(item["at"] for item in document["resources"] if item["kind"] == "place")
            self.assertEqual(len(place["cell"]), 4)
            cells.append(tuple(map(tuple, place["cell"])))
        self.assertEqual(len(set(cells)), len(cells))

    def test_the_manifest_names_the_projects_and_their_runs(self):
        self.assertEqual(
            self.manifest["projects"],
            [
                "alpha__one",
                "alpha__two",
                "beta__pair",
                "delta__ask",
                "epsilon__answered",
                "gamma__open",
            ],
        )
        self.assertEqual(
            self.manifest["runs"],
            [
                "alpha__one",
                "alpha__two",
                "beta__pair",
                "beta__pair__2",
                "delta__ask",
                "epsilon__answered",
                "epsilon__answered__2",
                "gamma__open",
            ],
        )

    def test_real_record_validates(self):
        entries = project.scan(REPO)
        board, manifest = render.assemble(entries, "test")
        runs = {"scenario/{}.txt".format(run) for run in manifest["runs"]}
        render.validate(board, runs)
        self.assertEqual(
            manifest["projects"],
            [
                "metasmile__execution-witness",
                "metasmile__mediafact",
                "metasmile__shrincs-ecp5",
            ],
        )
        self.assertEqual(
            manifest["runs"],
            [
                "metasmile__execution-witness",
                "metasmile__execution-witness__2",
                "metasmile__mediafact",
                "metasmile__mediafact__2",
                "metasmile__shrincs-ecp5",
                "metasmile__shrincs-ecp5__2",
                "metasmile__shrincs-ecp5__3",
                "metasmile__shrincs-ecp5__4",
                "metasmile__shrincs-ecp5__5",
                "metasmile__shrincs-ecp5__6",
                "metasmile__shrincs-ecp5__7",
                "metasmile__shrincs-ecp5__8",
                "metasmile__shrincs-ecp5__9",
                "metasmile__shrincs-ecp5__10",
                "metasmile__shrincs-ecp5__11",
                "metasmile__shrincs-ecp5__12",
                "metasmile__shrincs-ecp5__13",
                "metasmile__shrincs-ecp5__14",
                "metasmile__shrincs-ecp5__15",
                "metasmile__shrincs-ecp5__16",
                "metasmile__shrincs-ecp5__17",
            ],
        )


if __name__ == "__main__":
    unittest.main()

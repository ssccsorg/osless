"""Tests for the board renderer."""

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


def place_of_board(board, ident):
    document = next(item for item in board["projects"] if item["id"] == ident)
    return next(item["at"] for item in document["resources"] if item["kind"] == "place")


class Board(unittest.TestCase):
    def setUp(self):
        self.entries = project.scan(FIXTURES)
        self.board, self.manifest = render.assemble(self.entries, "test")

    def test_every_view_is_a_project(self):
        self.assertEqual(
            [item["id"] for item in self.board["projects"]],
            ["alpha__one", "alpha__two", "beta__pair", "beta__pair__2"],
        )

    def test_every_project_has_a_record(self):
        for document in self.board["projects"]:
            kinds = [resource["kind"] for resource in document["resources"]]
            self.assertIn("record", kinds)

    def test_prose_is_a_unit_fact(self):
        place = place_of_board(self.board, "alpha__one")
        labels = [fact["label"] for fact in place["units"]["alpha__one"]["attributes"]["facts"]]
        self.assertIn("expected", labels)
        self.assertIn("observed", labels)

    def test_no_record_topic_has_no_facts(self):
        place = place_of_board(self.board, "alpha__two")
        self.assertNotIn("attributes", place["units"]["alpha__two"])

    def test_a_second_view_is_addressed_on_its_own(self):
        place = place_of_board(self.board, "beta__pair__2")
        self.assertEqual(place["units"]["beta__pair__2"]["label"], "beta/pair#2")

    def test_views_of_one_topic_share_a_sector_and_hold_their_own_cells(self):
        one = place_of_board(self.board, "beta__pair")
        two = place_of_board(self.board, "beta__pair__2")
        self.assertEqual(one["sector"], two["sector"])
        self.assertNotEqual(tuple(map(tuple, one["cell"])), tuple(map(tuple, two["cell"])))

    def test_a_lone_view_takes_its_topic_share_and_a_shared_one_a_step(self):
        alone = place_of_board(self.board, "alpha__one")
        shared = place_of_board(self.board, "beta__pair")
        self.assertAlmostEqual(math.degrees(alone["cell"][1][0] - alone["cell"][0][0]), 120.0, places=3)
        self.assertAlmostEqual(math.degrees(shared["cell"][1][0] - shared["cell"][0][0]), 45.0, places=3)

    def test_views_of_one_topic_touch_and_do_not_overlap(self):
        one = place_of_board(self.board, "beta__pair")["cell"]
        two = place_of_board(self.board, "beta__pair__2")["cell"]
        self.assertAlmostEqual(one[1][0], two[0][0])

    def test_every_cell_holds_its_sector(self):
        for ident in ("alpha__one", "beta__pair", "beta__pair__2"):
            place = place_of_board(self.board, ident)
            yaws = [corner[0] for corner in place["cell"]]
            lifts = [corner[1] for corner in place["cell"]]
            self.assertLessEqual(min(yaws), place["sector"][0])
            self.assertGreaterEqual(max(yaws), place["sector"][0])
            self.assertLessEqual(min(lifts), place["sector"][1])
            self.assertGreaterEqual(max(lifts), place["sector"][1])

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
            self.assertIn("beta__pair.txt", written)
            self.assertIn("beta__pair__2.txt", written)
            held = json.loads((Path(tmp) / "projects.json").read_text(encoding="utf-8"))
            self.assertEqual(held, self.board)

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
            render.validate(bad)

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

    def test_real_board_validates(self):
        entries = project.scan(REPO)
        board, manifest = render.assemble(entries, "test")
        render.validate(board)
        self.assertEqual(manifest["projects"], [render.board_id(entry) for entry in entries])


if __name__ == "__main__":
    unittest.main()

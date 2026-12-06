"""Tests for the board renderer."""

import sys
import unittest
from pathlib import Path

BOARD = Path(__file__).resolve().parents[1]
REPO = BOARD.parent
FIXTURES = BOARD / "tests" / "fixtures"
sys.path.insert(0, str(BOARD))

import project  # noqa: E402
import render  # noqa: E402


class Board(unittest.TestCase):
    def setUp(self):
        self.entries = project.scan(FIXTURES)
        self.board, self.manifest = render.assemble(self.entries, "test")

    def test_every_topic_is_a_project(self):
        self.assertEqual(
            [item["id"] for item in self.board["projects"]],
            ["alpha__one", "alpha__two"],
        )

    def test_every_project_has_a_record(self):
        for document in self.board["projects"]:
            kinds = [resource["kind"] for resource in document["resources"]]
            self.assertIn("record", kinds)

    def test_prose_is_a_unit_fact(self):
        one = self.board["projects"][0]
        place = next(item["at"] for item in one["resources"] if item["kind"] == "place")
        labels = [fact["label"] for fact in place["units"]["alpha__one"]["attributes"]["facts"]]
        self.assertIn("expected", labels)
        self.assertIn("observed", labels)

    def test_no_record_topic_has_no_facts(self):
        two = self.board["projects"][1]
        place = next(item["at"] for item in two["resources"] if item["kind"] == "place")
        self.assertNotIn("attributes", place["units"]["alpha__two"])

    def test_run_text_structure(self):
        one = next(entry for entry in self.entries if entry["id"] == "alpha/one")
        two = next(entry for entry in self.entries if entry["id"] == "alpha/two")
        size = len(one["observed"].encode("utf-8"))
        self.assertEqual(
            render.run_text(one),
            "# alpha/one\nseed 0\nfact observed {} alpha__one/observed\nintent verify observed check-gate\n".format(size),
        )
        self.assertEqual(render.run_text(two), "# alpha/two\nseed 0\nhint record none\n")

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
        self.assertNotEqual(cells[0], cells[1])

    def test_real_board_validates(self):
        entries = project.scan(REPO)
        board, manifest = render.assemble(entries, "test")
        render.validate(board)
        self.assertEqual(manifest["projects"], [render.board_id(entry) for entry in entries])


if __name__ == "__main__":
    unittest.main()

"""
The pictures of rtl/README.md are drawn by docs/diagrams.py: the files
in docs/img must be what it draws, and every picture the walkthrough
shows must be there. (That a picture is right is not checked here: its
boxes and routes are written in the script beside rtl/signer.v's.)
"""
import os
import re
import subprocess
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class Diagrams(unittest.TestCase):
    def test_the_pictures_are_the_script_s(self):
        done = subprocess.run([sys.executable, os.path.join(ROOT, "docs", "diagrams.py"), "--check"],
                              capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_every_picture_shown_exists(self):
        shown = set()
        for name in ("README.md", os.path.join("rtl", "README.md")):
            with open(os.path.join(ROOT, name)) as fh:
                shown |= set(re.findall(r"docs/img/([a-z-]+\.svg)", fh.read()))
        self.assertGreater(len(shown), 10)
        have = set(os.listdir(os.path.join(ROOT, "docs", "img")))
        self.assertEqual(shown - have, set())
        self.assertEqual(have - shown, set(), "a picture nothing shows")


if __name__ == "__main__":
    unittest.main()

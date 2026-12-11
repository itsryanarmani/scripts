#!/usr/bin/env python3
"""Tests for academic_collab/queue.py. Run: python3 academic_collab/queue.test.py"""

import csv
import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parent
import sys  # noqa: E402
sys.path.insert(0, str(HERE))
import queue as q  # noqa: E402

EXAMPLES = HERE / "examples"
LEADS = str(EXAMPLES / "leads.example.csv")
IDENT = str(EXAMPLES / "identity.example.json")
OBS = "One specific observation tying their work to a gap"


def run(*args):
    out, err = io.StringIO(), io.StringIO()
    with redirect_stdout(out), redirect_stderr(err):
        try:
            code = q.main(list(args))
        except SystemExit as exc:
            code = exc.code if isinstance(exc.code, int) else 1
            if not isinstance(exc.code, int):
                err.write(str(exc.code))
    return code, out.getvalue(), err.getvalue()


def pitch(tmp_or_none=None, *extra, row="2"):
    return run("pitch", "--leads", LEADS, "--identity", IDENT, "--row", row, *extra)


class QueueTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def test_validate_and_dedupe(self):
        code, out, _ = run("validate", "--leads", LEADS)
        self.assertEqual(code, 1)
        self.assertIn("duplicate of row 2 by form_url", out)
        out_path = self.tmp / "d.csv"
        code, _, err = run("dedupe", "--leads", LEADS, "--out", str(out_path))
        self.assertEqual(code, 0)
        self.assertEqual(len(q.read_csv(out_path)[1]), 4)
        self.assertEqual(run("validate", "--leads", str(out_path))[0], 0)
        rows = [{"institution": "Uni A", "lab_or_person": "Lab X", "form_url": "https://a.example/1"},
                {"institution": "uni  a", "lab_or_person": "lab x", "form_url": "https://a.example/2"}]
        self.assertEqual(q.find_duplicates(rows), [(1, 0, "institution+lab")])
        self.assertEqual(q.norm_url("HTTPS://Example.EDU/contact/"), "https://example.edu/contact")

    def test_next_rotates_regions_and_skips_logged(self):
        code, out, _ = run("next", "--leads", LEADS, "-n", "3", "--format", "json")
        self.assertEqual([r["region"] for r in json.loads(out)],
                         ["Middle East", "Africa", "Latin America"])
        log = self.tmp / "log.csv"
        run("log", "--log", str(log), "--leads", LEADS, "--row", "2", "--status", "submitted")
        _, out, _ = run("next", "--leads", LEADS, "--log", str(log), "-n", "10", "--format", "json")
        labs = [r["lab_or_person"] for r in json.loads(out)]
        self.assertNotIn("Example Multimodal Lab", labs)
        self.assertEqual(len(labs), 3)
        self.assertEqual(q.canon_region("MENA"), "Middle East")
        self.assertEqual(q.canon_region("Europe"), "rest of Europe")
        self.assertEqual(q.canon_region("Oceania"), "Australia")

    def test_pitch_from_row_and_json_identity(self):
        code, out, err = pitch()
        self.assertEqual(code, 0, err)
        self.assertIn("Hi Professor Khan,", out)
        self.assertIn("wrong. I'd like to test", out)
        self.assertNotIn("..", out)
        self.assertNotIn("{", out)

    def test_pitch_yaml_identity_and_set(self):
        ident = self.tmp / "id.yaml"
        data = json.loads(Path(IDENT).read_text())
        ident.write_text(chr(10).join(["# comment"] + [f'{k}: "{v}"' for k, v in data.items()]))
        code, out, err = run("pitch", "--leads", LEADS, "--identity", str(ident), "--row", "6",
                             "--set", "Last name=Lee", "--set", "Venue Year=CVPR 2025",
                             "--set", OBS + "=The paper skips batch-size effects.",
                             "--set", "concrete joint experiment=measure batch-size effects on device")
        self.assertEqual(code, 0, err)
        self.assertIn("Hi Professor Lee,", out)
        self.assertIn("CVPR 2025", out)

    def test_pitch_failures(self):
        code, _, err = pitch(row="6")
        self.assertEqual(code, 1)
        self.assertIn("{Last name}", err)
        tpl = self.tmp / "t.md"
        tpl.write_text("word " * 151, encoding="utf-8")
        code, _, err = pitch(None, "--template", str(tpl))
        self.assertEqual(code, 1)
        self.assertIn("over the word limit", err)
        fake = self.tmp / "slop.py"
        fake.write_text(chr(10).join(["import sys", "sys.stdin.read()", "print('FAIL')", "sys.exit(1)"]))
        code, _, err = pitch(None, "--slop-check", str(fake))
        self.assertEqual(code, 1)
        self.assertIn("slop_check: FAIL", err)

    def test_log_appends_and_blocks_repeat(self):
        log = self.tmp / "log.csv"
        msg = self.tmp / "m.txt"
        msg.write_text("Hi Professor Khan,", encoding="utf-8")
        base = ["log", "--log", str(log), "--leads", LEADS]
        self.assertEqual(run(*base, "--row", "2", "--status", "submitted",
                             "--message-file", str(msg))[0], 0)
        code, _, err = run(*base, "--row", "2", "--status", "submitted")
        self.assertEqual(code, 1)
        self.assertIn("already logged", err)
        self.assertEqual(run(*base, "--row", "3", "--status", "not sent (captcha)")[0], 0)
        with open(log, newline="", encoding="utf-8") as fh:
            rows = list(csv.DictReader(fh))
        self.assertEqual(list(rows[0].keys()), q.LOG_COLUMNS)
        self.assertEqual([r["status"] for r in rows], ["submitted", "not sent (captcha)"])
        self.assertEqual(rows[0]["message_text"], "Hi Professor Khan,")


if __name__ == "__main__":
    unittest.main()

"""Exercise the same mapping checks CI uses, without needing Xcode or a real checkout."""
import contextlib
import importlib
import io
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

coverage = importlib.import_module("check-coverage")


class CoverageTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        root = Path(workspace.name).resolve()
        sources = root / "Sources"
        sources.mkdir()
        (sources / "main.swift").write_text("// Extension entry point\n")
        self.source = sources / "Reader.swift"
        self.source.write_text("func read() {}\nfunc save() {}\n")
        self.summary = root / "summary"
        for mock in (patch.multiple(coverage, ROOT=root, SOURCES=sources),
                     patch.dict(os.environ, GITHUB_STEP_SUMMARY=str(self.summary))):
            mock.start()
            self.addCleanup(mock.stop)

    def check(self, *rows):
        files = [{"filename": str(self.source), "summary": {"lines": {"covered": n, "count": total}}}
                 for n, total in rows]
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return coverage.check_report({"data": [{"files": files}]})

    def test_partial_coverage_is_reported_once(self):
        self.assertEqual(self.check((1, 2), (1, 2)), 0)
        self.assertIn("1/2 = 50.00% (1 uncovered)", self.summary.read_text())

    def test_missing_empty_invalid_and_conflicting_mappings_fail(self):
        for rows in [(), ((0, 0),), ((0, 2),), ((-1, 2),), ((3, 2),), ((1, 2), (2, 2))]:
            with self.subTest(rows=rows):
                self.assertNotEqual(self.check(*rows), 0)
                self.assertFalse(self.summary.exists())


if __name__ == "__main__":
    unittest.main()

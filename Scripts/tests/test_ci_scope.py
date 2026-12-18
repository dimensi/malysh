"""Fast CI path classification: documentation-only PRs skip expensive checks."""

import importlib.util
import io
from pathlib import Path
import unittest
from contextlib import redirect_stdout

SPEC = importlib.util.spec_from_file_location("ci_scope", Path(__file__).resolve().parents[1] / "ci_scope.py")
ci_scope = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ci_scope)


class DocsOnlyTests(unittest.TestCase):
    def test_documentation_only_paths_skip_expensive_ci(self):
        for paths in (
            ["AGENTS.md"],
            ["README.md", "DESIGN.md"],
            ["Documentation/TestMatrix.md"],
            ["Documentation/Assets/example.png"],
            [".github/PULL_REQUEST_TEMPLATE.md"],
            ["Documentation/TestFlight.md", "Documentation/Validation.md"],
        ):
            with self.subTest(paths=paths):
                self.assertTrue(ci_scope.is_docs_only(paths))

    def test_any_code_or_workflow_path_runs_checks(self):
        for paths in (
            ["Sources/App.swift"],
            ["Tests/DomainTests.swift"],
            ["Scripts/check.sh"],
            ["Scripts/tests/test_release.py"],
            [".github/workflows/fast-ci.yml"],
            ["Documentation/TestMatrix.md", "Sources/App.swift"],
            ["Project.swift"],
            [],
        ):
            with self.subTest(paths=paths):
                self.assertFalse(ci_scope.is_docs_only(paths))

    def test_cli_reads_changed_files_from_stdin(self):
        import sys
        from unittest.mock import patch

        for stdin, expected in (("Documentation/TestMatrix.md\n", "true\n"), ("Sources/App.swift\n", "false\n")):
            output = io.StringIO()
            with (
                patch.object(sys, "stdin", io.StringIO(stdin)),
                redirect_stdout(output),
            ):
                self.assertEqual(ci_scope.main(["docs-only"]), 0)
            self.assertEqual(output.getvalue(), expected)


if __name__ == "__main__":
    unittest.main()

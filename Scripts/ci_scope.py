#!/usr/bin/env python3
"""Classify a pull request's changed paths for Fast CI."""

from __future__ import annotations

import argparse
from pathlib import Path
import sys

DOCUMENTATION_PREFIXES = ("Documentation/",)


def is_docs_only(paths: list[str]) -> bool:
    """A PR is documentation-only when every changed path is documentation.

    Documentation means Markdown files anywhere in the repository and any
    tracked asset under Documentation/. Everything else runs the normal Fast
    CI checks; an unknown path is never silently treated as documentation.
    """
    if not paths:
        return False
    for raw in paths:
        path = raw.strip().replace("\\", "/")
        if not path:
            continue
        if path.startswith(DOCUMENTATION_PREFIXES) or path.lower().endswith(".md"):
            continue
        return False
    return True


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["docs-only"])
    parser.add_argument("--changed-file", action="append", default=[], help="changed path (repeatable)")
    args = parser.parse_args(argv)
    paths = list(args.changed_file) or [line for line in sys.stdin.read().splitlines() if line.strip()]
    if args.command == "docs-only":
        print("true" if is_docs_only(paths) else "false")
    return 0


if __name__ == "__main__":
    sys.exit(main())

"""Pyright's errors in backend/, held by a baseline.

  uv run --project backend python tools/pyright_baseline.py [PATH ...]
  uv run --project backend python tools/pyright_baseline.py --write

Runs pyright with the settings in backend/pyproject.toml, on the given files or on
everything, and counts its errors per file and rule. It fails on a rule in a file
that tools/pyright_baseline.json does not list, and on a count above the baseline.
A count below it passes and asks for a refresh. --write records the counts of a
whole run. Exits 0 clean, 2 something to fix or pyright failed.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from collections.abc import Sequence
from pathlib import Path
from typing import Any

OK = 0
PROBLEMS = 2

BASELINE = "tools/pyright_baseline.json"
NO_RULE = "(no rule)"
MAX_SHOWN = 20
Counts = dict[str, dict[str, int]]


def relative(root: Path, file: str) -> str:
    try:
        return Path(file).resolve().relative_to(root).as_posix()
    except ValueError:
        return file


def count_errors(report: dict[str, Any], root: Path) -> Counts:
    """The errors of a `pyright --outputjson` report, per file and rule."""
    found: Counts = {}
    for item in report.get("generalDiagnostics", []):
        if item.get("severity") != "error":
            continue
        rules = found.setdefault(relative(root, item["file"]), {})
        rule = item.get("rule", NO_RULE)
        rules[rule] = rules.get(rule, 0) + 1
    return found


def read_baseline(root: Path) -> Counts:
    path = root / BASELINE
    if not path.is_file():
        return {}
    return json.loads(path.read_text(encoding="utf-8"))


def in_scope(file: str, scopes: Sequence[str]) -> bool:
    return not scopes or any(file == s or file.startswith(s.rstrip("/") + "/") for s in scopes)


def compare(found: Counts, baseline: Counts, scopes: Sequence[str]) -> tuple[list[str], int]:
    """The errors the baseline does not allow, and how many baseline counts, within
    the scope of the run, are now higher than the errors found."""
    problems: list[str] = []
    lowered = 0
    for file in sorted(set(found) | set(baseline)):
        if not in_scope(file, scopes):
            continue
        for rule in sorted(set(found.get(file, {})) | set(baseline.get(file, {}))):
            now = found.get(file, {}).get(rule, 0)
            allowed = baseline.get(file, {}).get(rule)
            if allowed is None:
                problems.append(f"{file}: {rule} x{now}, not in the baseline")
            elif now > allowed:
                problems.append(f"{file}: {rule} x{now}, the baseline allows {allowed}")
            elif now < allowed:
                lowered += 1
    return problems, lowered


def run_pyright(root: Path, paths: Sequence[str]) -> dict[str, Any] | None:
    """The report of pyright run in backend/, or None, with the reason shown."""
    argv = [sys.executable, "-m", "pyright", "--outputjson", "-p", "pyproject.toml"]
    argv += [str(Path(p).resolve()) for p in paths]
    done = subprocess.run(
        argv,
        cwd=root / "backend",
        capture_output=True,
        text=True,
        stdin=subprocess.DEVNULL,
        check=False,
    )
    try:
        report = json.loads(done.stdout)
    except ValueError:
        report = None
    if not isinstance(report, dict) or "generalDiagnostics" not in report:
        shown = (done.stdout + done.stderr).strip().splitlines()[:MAX_SHOWN]
        sys.stdout.write("\n".join(["pyright gave no report:", *shown]) + "\n")
        return None
    return report


def write_baseline(root: Path, found: Counts) -> None:
    text = json.dumps(found, indent=1, sort_keys=True) + "\n"
    (root / BASELINE).write_text(text, encoding="utf-8")
    sys.stdout.write(f"{sum(len(rules) for rules in found.values())} entries written\n")


def report_against(found: Counts, baseline: Counts, scopes: Sequence[str]) -> int:
    problems, lowered = compare(found, baseline, scopes)
    if problems:
        shown = problems[:MAX_SHOWN]
        if len(problems) > MAX_SHOWN:
            shown.append(f"... {len(problems) - MAX_SHOWN} more")
        sys.stdout.write("\n".join(["pyright errors beyond the baseline:", *shown]) + "\n")
        return PROBLEMS
    if lowered:
        sys.stdout.write(
            f"{lowered} counts are below the baseline; refresh {BASELINE} with "
            "`uv run --project backend python tools/pyright_baseline.py --write`\n"
        )
    return OK


def main(argv: Sequence[str], root: Path | None = None) -> int:
    parser = argparse.ArgumentParser(prog="pyright_baseline.py")
    parser.add_argument("--write", action="store_true")
    parser.add_argument("paths", nargs="*")
    args = parser.parse_args(argv)
    if args.write and args.paths:
        parser.error("--write measures everything; give no paths")
    root = root or Path(__file__).resolve().parent.parent
    report = run_pyright(root, args.paths)
    if report is None:
        return PROBLEMS
    found = count_errors(report, root)
    if args.write:
        write_baseline(root, found)
        return OK
    scopes = [relative(root, p) for p in args.paths]
    return report_against(found, read_baseline(root), scopes)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

"""Code-shape limits, held by a baseline.

  uv run --project backend python tools/shape_check.py [--base B] [PATH ...]
  uv run --project backend python tools/shape_check.py --write-baseline

Measures the Python in backend/, tools/ and frontend/test/fixtures/, the app's Dart, and the
length of SQL files: the given files, named from the repository root, or all of them.
A function or file over a limit fails unless tools/shape_baseline.json records it at
that size or larger. With --base, a file in tools/ over the file limit also fails,
recorded or not, when it has more lines of code (not blank, not only a comment) than
at the merge base with B. --write-baseline records everything that is over a limit now.

Run it with the server's Python: an older one cannot parse all of backend/. Exits 0
clean, 2 something to fix or the measuring failed, 69 a tool is missing.
"""

from __future__ import annotations

import argparse
import ast
import json
import re
import subprocess
import sys
import tempfile
from collections import Counter
from collections.abc import Iterable, Sequence
from pathlib import Path
from typing import NamedTuple

OK = 0
PROBLEMS = 2
MISSING = 69

BASELINE = "tools/shape_baseline.json"
RUFF_CONFIG = "tools/ruff_shape.toml"
PYTHON = ("backend/", "tools/", "frontend/test/fixtures/")
TESTS = ("backend/tests/", "frontend/test/", "tools/tests/")

# (limit, limit in tests); None: not checked there
FUNCTION_LINES = (80, 120)
FILE_LINES = (800, 1500)
DART_METRICS = {
    "cyclomatic-complexity": (15, 15),
    "number-of-parameters": (7, None),
    "maximum-nesting-level": (5, 5),
    "source-lines-of-code": (80, 120),
}
# where the app's new interface is written, and how long a function may be there
NEW_INTERFACE = ("frontend/lib/features/", "frontend/lib/ui/design/", "frontend/lib/ui/common/")
NEW_INTERFACE_FUNCTION_LINES = 60
# ruff_shape.toml holds the other Python limits; these differ in tests
RUFF_IN_TESTS = {"PLR0915": 100, "PLR0913": None}
# A Dart test file's main() holds all its tests, so these grow with every new one.
SUMMED_OVER_TESTS = ("cyclomatic-complexity", "source-lines-of-code")

RUFF_VALUE = re.compile(r"\((\d+) > (\d+)\)")
Baseline = dict[str, dict[str, dict[str, int]]]


class Finding(NamedTuple):
    path: str
    name: str
    rule: str
    value: int
    limit: int
    line: int


class Function(NamedTuple):
    name: str
    start: int
    end: int


class Failed(Exception):
    def __init__(self, message: str, code: int = PROBLEMS) -> None:
        super().__init__(message)
        self.code = code


def limit_for(path: str, limits: tuple[int, int | None]) -> int | None:
    return limits[1] if path.startswith(TESTS) else limits[0]


def dart_limit_for(path: str, rule: str) -> int | None:
    if rule == "source-lines-of-code" and path.startswith(NEW_INTERFACE):
        return NEW_INTERFACE_FUNCTION_LINES
    return limit_for(path, DART_METRICS[rule])


def run(argv: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(argv, cwd=cwd, capture_output=True, text=True, check=False)
    except FileNotFoundError:
        raise Failed(f"missing tool: {argv[0]}", MISSING) from None


def measured_without_dart(path: str) -> bool:
    return path.endswith(".sql") or (path.endswith(".py") and path.startswith(PYTHON))


def source_files(root: Path, paths: Sequence[str]) -> tuple[list[str], list[str], list[str]]:
    """The Python, the Dart and the SQL files to measure, from the root."""
    if not paths:
        listed = run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], root)
        if listed.returncode != 0:
            raise Failed(f"git ls-files failed: {listed.stderr.strip()}")
        paths = listed.stdout.split("\0")
    found = sorted({p for p in paths if p and (root / p).is_file()})
    plain = [p for p in found if measured_without_dart(p)]
    python = [p for p in plain if p.endswith(".py")]
    sql = [p for p in plain if p.endswith(".sql")]
    dart = [
        p
        for p in found
        if p.startswith("frontend/") and p.endswith(".dart") and not p.endswith(".g.dart")
    ]
    return python, dart, sql


def file_length(path: str, text: str) -> list[Finding]:
    lines = len(text.splitlines())
    limit = limit_for(path, FILE_LINES)
    if limit is None or lines <= limit:
        return []
    return [Finding(path, "<file>", "file-lines", lines, limit, 1)]


# --- Python -------------------------------------------------------------------------


def functions(node: ast.AST, prefix: str = "") -> Iterable[Function]:
    """Every function under node, named with the classes and functions around it."""
    for child in ast.iter_child_nodes(node):
        if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            name = prefix + child.name
            if not isinstance(child, ast.ClassDef):
                yield Function(name, child.lineno, child.end_lineno or child.lineno)
            yield from functions(child, name + ".")
        else:
            yield from functions(child, prefix)


def enclosing(found: Sequence[Function], line: int) -> str:
    around = [f for f in found if f.start <= line <= f.end]
    return max(around, key=lambda f: f.start).name if around else "<module>"


def measure_python(root: Path, paths: Sequence[str]) -> list[Finding]:
    out: list[Finding] = []
    defined: dict[str, list[Function]] = {}
    for path in paths:
        text = (root / path).read_text(encoding="utf-8")
        try:
            tree = ast.parse(text)
        except SyntaxError as error:
            raise Failed(f"{path}:{error.lineno}: does not parse") from None
        defined[path] = list(functions(tree))
        out += file_length(path, text)
        limit = limit_for(path, FUNCTION_LINES)
        for function in defined[path]:
            lines = function.end - function.start + 1
            if limit is not None and lines > limit:
                out.append(
                    Finding(path, function.name, "function-lines", lines, limit, function.start)
                )
    return out + ruff_findings(root, paths, defined)


def ruff_findings(
    root: Path, paths: Sequence[str], defined: dict[str, list[Function]]
) -> list[Finding]:
    if not paths:
        return []
    argv = [sys.executable, "-m", "ruff", "check", "--config", RUFF_CONFIG, "--no-cache"]
    # the baseline is the only exemption
    argv += ["--ignore-noqa", "--output-format", "json", "--", *paths]
    done = run(argv, root)
    if done.returncode not in (0, 1) or not done.stdout.startswith("["):
        raise Failed(f"ruff failed: {(done.stderr or done.stdout).strip()}")
    real_root = root.resolve()
    out: list[Finding] = []
    for item in json.loads(done.stdout):
        path = Path(item["filename"]).resolve().relative_to(real_root).as_posix()
        rule, line = item["code"], item["location"]["row"]
        measured = RUFF_VALUE.search(item["message"])
        if measured is None:
            raise Failed(f"ruff: {path}:{line}: {rule} {item['message']}")
        value, limit = int(measured.group(1)), int(measured.group(2))
        if path.startswith(TESTS) and rule in RUFF_IN_TESTS:
            looser = RUFF_IN_TESTS[rule]
            if looser is None or value <= looser:
                continue
            limit = looser
        out.append(Finding(path, enclosing(defined[path], line), rule, value, limit, line))
    return out


# --- Dart ---------------------------------------------------------------------------


def dart_report(root: Path, targets: Sequence[str]) -> list[dict]:
    """dart_code_linter's records for these paths, named from frontend/."""
    with tempfile.TemporaryDirectory() as tmp:
        report = Path(tmp) / "metrics.json"
        argv = ["dart", "run", "dart_code_linter:metrics", "analyze", "--reporter=json"]
        done = run([*argv, f"--json-path={report}", *targets], root / "frontend")
        # its stdout is a progress spinner; with nothing to report it writes no file
        if done.returncode != 0 or not report.is_file():
            tail = (done.stderr or done.stdout).strip().splitlines()[-10:]
            raise Failed("\n".join(["dart_code_linter failed:", *tail]))
        return json.loads(report.read_text(encoding="utf-8"))["records"]


def measure_dart(root: Path, paths: Sequence[str], everything: bool) -> list[Finding]:
    if not paths:
        return []
    out: list[Finding] = []
    for path in paths:
        out += file_length(path, (root / path).read_text(encoding="utf-8"))
    wanted = {p[len("frontend/") :] for p in paths}
    # whole folders are much quicker than one argument for every file
    targets = sorted({p.split("/")[0] for p in wanted} if everything else wanted)
    records = {r["path"]: r for r in dart_report(root, targets)}
    unread = sorted(wanted - set(records))
    if unread:
        raise Failed(f"dart_code_linter did not report frontend/{unread[0]}")
    for name in sorted(wanted):
        path = f"frontend/{name}"
        for function, report in records[name]["functions"].items():
            line = report["codeSpan"]["start"]["line"]
            for metric in report["metrics"]:
                rule, value = metric["metricsId"], metric["value"]
                if rule not in DART_METRICS:
                    continue
                if function == "main" and path.startswith(TESTS) and rule in SUMMED_OVER_TESTS:
                    continue
                limit = dart_limit_for(path, rule)
                if limit is not None and value > limit:
                    out.append(Finding(path, function, rule, value, limit, line))
    return out


# --- baseline -----------------------------------------------------------------------


def as_baseline(found: Iterable[Finding]) -> Baseline:
    """Same-named functions of a file share an entry, holding the largest value."""
    out: Baseline = {}
    for item in sorted(found):
        rules = out.setdefault(item.path, {}).setdefault(item.name, {})
        rules[item.rule] = max(item.value, rules.get(item.rule, 0))
    return out


def read_baseline(root: Path) -> Baseline:
    path = root / BASELINE
    if not path.is_file():
        return {}
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except ValueError as error:
        raise Failed(f"{BASELINE} is not valid JSON: {error}") from None


def code_lines(path: str, text: str) -> int:
    """The lines that are neither blank nor only a comment."""
    comment = "--" if path.endswith(".sql") else "#"
    stripped = (line.strip() for line in text.splitlines())
    return sum(1 for line in stripped if line and not line.startswith(comment))


def gained_code(root: Path, base: str, paths: Iterable[str]) -> set[str]:
    """The paths with more lines of code than at the merge base with base."""
    fork = run(["git", "merge-base", base, "HEAD"], root)
    if fork.returncode != 0:
        raise Failed(f"git merge-base {base} failed: {fork.stderr.strip()}")
    out: set[str] = set()
    for path in paths:
        old = run(["git", "show", f"{fork.stdout.strip()}:{path}"], root)
        # a failure means the file is not at the base: all of its code is new
        was = code_lines(path, old.stdout) if old.returncode == 0 else 0
        if code_lines(path, (root / path).read_text(encoding="utf-8")) > was:
            out.add(path)
    return out


def report_over(found: Sequence[Finding], baseline: Baseline, gained: set[str]) -> int:
    code = OK
    for item in sorted(found, key=lambda f: (f.path, f.line, f.rule)):
        was = baseline.get(item.path, {}).get(item.name, {}).get(item.rule, 0)
        split = item.rule == "file-lines" and item.path in gained
        if item.value <= was and not split:
            continue
        code = PROBLEMS
        recorded = f", baseline {was}" if was else ""
        advice = "; this change adds code to it, so split it" if split else ""
        sys.stdout.write(
            f"{item.path}:{item.line}: {item.name}: {item.rule} is {item.value}, "
            f"limit {item.limit}{recorded}{advice}\n"
        )
    return code


def write_baseline(root: Path, found: Sequence[Finding]) -> None:
    baseline = as_baseline(found)
    (root / BASELINE).write_text(
        json.dumps(baseline, indent=1, sort_keys=True) + "\n", encoding="utf-8"
    )
    counts: Counter[tuple[str, str]] = Counter(
        (path.split("/")[0] + (" tests" if path.startswith(TESTS) else ""), rule)
        for path, names in baseline.items()
        for rules in names.values()
        for rule in rules
    )
    for (side, rule), count in sorted(counts.items()):
        sys.stdout.write(f"{side}: {rule}: {count}\n")
    sys.stdout.write(f"{sum(counts.values())} entries written to {BASELINE}\n")


def main(argv: Sequence[str], root: Path | None = None) -> int:
    parser = argparse.ArgumentParser(prog="shape_check.py")
    parser.add_argument("--write-baseline", action="store_true")
    parser.add_argument("--base")
    parser.add_argument("paths", nargs="*")
    args = parser.parse_args(argv)
    if args.write_baseline and args.paths:
        parser.error("--write-baseline measures everything; give no paths")
    root = root or Path(__file__).resolve().parent.parent
    try:
        python, dart, sql = source_files(root, args.paths)
        found = measure_python(root, python)
        found += measure_dart(root, dart, everything=not args.paths)
        for path in sql:
            found += file_length(path, (root / path).read_text(encoding="utf-8"))
        if args.write_baseline:
            write_baseline(root, found)
            return OK
        long = [f.path for f in found if f.rule == "file-lines" and f.path.startswith("tools/")]
        gained = gained_code(root, args.base, long) if args.base else set()
        return report_over(found, read_baseline(root), gained)
    except Failed as failure:
        sys.stdout.write(f"{failure}\n")
        return failure.code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

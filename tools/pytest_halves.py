"""Two halves of the server's test files, for two CI jobs, and the check that they
add up to the whole suite.

  OSML_TEST_HALF=0|1 OSML_TEST_HALF_REPORT=FILE pytest -p tools.pytest_halves ...
  python3 tools/pytest_halves.py check REPORT REPORT

A test file belongs to half sha256(its path from the rootdir) % 2, so every test
file is in exactly one half, whatever is added. Each run writes to its report the
test files it kept, the ones it left to the other half, and the IDs of the tests it
collected. `check` exits 0 only when each half kept exactly what the other left and
no test ID is in both.
"""

from __future__ import annotations

import fnmatch
import hashlib
import json
import os
import sys
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:  # the check runs without pytest installed
    import pytest

HALVES = 2
HALF = "OSML_TEST_HALF"
REPORT = "OSML_TEST_HALF_REPORT"


def half_of(name: str) -> int:
    return int(hashlib.sha256(name.encode()).hexdigest(), 16) % HALVES


class Halves:
    def __init__(self, half: int, root: Path, patterns: Sequence[str]) -> None:
        self.half = half
        self.root = root
        self.patterns = tuple(patterns)
        self.kept: set[str] = set()
        self.left: set[str] = set()

    def ignore(self, path: Path) -> bool | None:
        """True for a test file of the other half; None leaves the choice to pytest."""
        if not any(fnmatch.fnmatch(path.name, p) for p in self.patterns) or not path.is_file():
            return None
        name = Path(os.path.relpath(path, self.root)).as_posix()
        if half_of(name) == self.half:
            self.kept.add(name)
            return None
        self.left.add(name)
        return True

    def report(self, tests: Sequence[str]) -> dict[str, object]:
        return {
            "half": self.half,
            "kept": sorted(self.kept),
            "left": sorted(self.left),
            "tests": sorted(tests),
        }


ATTRIBUTE = "osml_halves"


def _halves(config: pytest.Config) -> Halves | None:
    return getattr(config, ATTRIBUTE, None)


def pytest_configure(config: pytest.Config) -> None:
    import pytest

    value = os.environ.get(HALF)
    if value is None:
        return
    if value not in {str(n) for n in range(HALVES)}:
        raise pytest.UsageError(f"{HALF} must be 0 or 1, not {value!r}")
    patterns = config.getini("python_files")
    setattr(config, ATTRIBUTE, Halves(int(value), config.rootpath, patterns))


def pytest_ignore_collect(collection_path: Path, config: pytest.Config) -> bool | None:
    halves = _halves(config)
    return halves.ignore(collection_path) if halves else None


def pytest_collection_finish(session: pytest.Session) -> None:
    halves = _halves(session.config)
    out = os.environ.get(REPORT)
    # under xdist every worker collects the same tests; the first one writes them
    worker = getattr(session.config, "workerinput", {}).get("workerid", "gw0")
    if halves and out and worker == "gw0":
        report = halves.report([item.nodeid for item in session.items])
        Path(out).write_text(json.dumps(report, indent=1) + "\n", encoding="utf-8")


def check(reports: Sequence[Mapping[str, Any]]) -> list[str]:
    """What is wrong with two halves' reports; empty when they add up."""
    one, two = reports
    if {one["half"], two["half"]} != set(range(HALVES)):
        return [f"the reports are of halves {one['half']} and {two['half']}, not 0 and 1"]
    problems: list[str] = []
    for this, other in ((one, two), (two, one)):
        kept, given = set(this["kept"]), set(other["left"])
        problems.extend(
            f"{name}: kept by half {this['half']}, not left to it by half {other['half']}"
            for name in sorted(kept - given)
        )
        problems.extend(
            f"{name}: left to half {this['half']} by half {other['half']}, not kept by it"
            for name in sorted(given - kept)
        )
        if not this["tests"]:
            problems.append(f"half {this['half']} collected no tests")
    both = set(one["tests"]) & set(two["tests"])
    problems.extend(f"{test}: in both halves" for test in sorted(both))
    return problems


def main(argv: Sequence[str]) -> int:
    if len(argv) != 3 or argv[0] != "check":
        sys.stderr.write("usage: pytest_halves.py check REPORT REPORT\n")
        return 64
    try:
        reports = [json.loads(Path(name).read_text(encoding="utf-8")) for name in argv[1:]]
    except (OSError, ValueError) as error:
        sys.stdout.write(f"a report could not be read: {error}\n")
        return 1
    problems = check(reports)
    for line in problems:
        sys.stdout.write(f"{line}\n")
    if problems:
        return 1
    for report in reports:
        sys.stdout.write(
            f"half {report['half']}: {len(report['kept'])} test files,"
            f" {len(report['tests'])} tests\n"
        )
    files = sum(len(r["kept"]) for r in reports)
    tests = sum(len(r["tests"]) for r in reports)
    sys.stdout.write(f"together: {files} test files, {tests} tests, none in both halves\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

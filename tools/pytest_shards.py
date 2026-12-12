"""The server's test files split into shards, one CI job each, and the check that
the shards add up to the whole suite.

  OSML_TEST_SHARD=N OSML_TEST_SHARD_REPORT=FILE pytest -p tools.pytest_shards ...
  python3 tools/pytest_shards.py check REPORT...

Every shard collects the whole suite, sorts the test files by path and keeps every
SHARDS-th one, so the shards' file counts differ by at most one. Their test counts
and times still differ, as files differ in size. Each run writes to its report the
test files it kept, the ones it left to the others, and the IDs of the tests it
runs. `check` exits 0 only when every test file was kept by exactly one shard, no
test ID is in two, and the file counts are even.
"""

from __future__ import annotations

import json
import os
import sys
from collections import Counter
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:  # the check runs without pytest installed
    import pytest

SHARDS = 2
SHARD = "OSML_TEST_SHARD"
REPORT = "OSML_TEST_SHARD_REPORT"


def shard_files(files: Sequence[str], shard: int) -> set[str]:
    """The files `shard` runs: every SHARDS-th one of them in path order."""
    return set(sorted(set(files))[shard::SHARDS])


def file_of(nodeid: str) -> str:
    return nodeid.split("::", 1)[0]


ATTRIBUTE = "osml_shard"


def _shard(config: pytest.Config) -> int | None:
    value = os.environ.get(SHARD)
    if value is None:
        return None
    if value not in {str(n) for n in range(SHARDS)}:
        import pytest

        raise pytest.UsageError(f"{SHARD} must be from 0 to {SHARDS - 1}, not {value!r}")
    return int(value)


def pytest_configure(config: pytest.Config) -> None:
    _shard(config)  # a bad value stops the run before it collects anything


def pytest_collection_modifyitems(config: pytest.Config, items: list[pytest.Item]) -> None:
    shard = _shard(config)
    if shard is None:
        return
    files = {file_of(item.nodeid) for item in items}
    kept = shard_files(list(files), shard)
    others = [item for item in items if file_of(item.nodeid) not in kept]
    items[:] = [item for item in items if file_of(item.nodeid) in kept]
    config.hook.pytest_deselected(items=others)
    report = {"shard": shard, "kept": sorted(kept), "left": sorted(files - kept)}
    setattr(config, ATTRIBUTE, report)


def pytest_collection_finish(session: pytest.Session) -> None:
    report = getattr(session.config, ATTRIBUTE, None)
    out = os.environ.get(REPORT)
    # under xdist every worker collects the same tests; the first one writes them
    worker = getattr(session.config, "workerinput", {}).get("workerid", "gw0")
    if report and out and worker == "gw0":
        report = {**report, "tests": sorted(item.nodeid for item in session.items)}
        Path(out).write_text(json.dumps(report, indent=1) + "\n", encoding="utf-8")


def check(reports: Sequence[Mapping[str, Any]]) -> list[str]:
    """What is wrong with the shards' reports; empty when they add up."""
    found = sorted(report["shard"] for report in reports)
    if found != list(range(SHARDS)):
        return [f"the reports are of shards {found}, not {list(range(SHARDS))}"]
    problems = [f"shard {r['shard']} collected no tests" for r in reports if not r["tests"]]
    for name in sorted({name for r in reports for name in (*r["kept"], *r["left"])}):
        keepers = sum(name in r["kept"] for r in reports)
        if keepers != 1:
            problems.append(f"{name}: kept by {keepers} shards, not 1")
    tests = Counter(test for r in reports for test in r["tests"])
    problems.extend(f"{test}: in {n} shards" for test, n in sorted(tests.items()) if n > 1)
    counts = [len(r["kept"]) for r in reports]
    if max(counts) - min(counts) > 1:
        problems.append(f"uneven shards: {counts} test files")
    return problems


def main(argv: Sequence[str]) -> int:
    if len(argv) < 2 or argv[0] != "check":
        sys.stderr.write("usage: pytest_shards.py check REPORT...\n")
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
            f"shard {report['shard']}: {len(report['kept'])} test files,"
            f" {len(report['tests'])} tests\n"
        )
    files = sum(len(r["kept"]) for r in reports)
    tests = sum(len(r["tests"]) for r in reports)
    sys.stdout.write(f"together: {files} test files, {tests} tests, none in two shards\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

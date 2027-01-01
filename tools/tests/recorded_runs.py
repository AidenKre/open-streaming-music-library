"""Stands in for the two test runners: it reads the test files that are on disk when
it is called and writes a report for them in the form of pytest's or `flutter test`'s."""

from __future__ import annotations

import json
import re
from collections.abc import Iterable, Iterator, Sequence
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, NamedTuple
from xml.sax.saxutils import quoteattr

from tools.red_green import Machine

FINE = "fine"
SKIP = "skip"
# Any other outcome is the first line of the failure.
FAIL = "assert 1 == 2"

PY_TEST = re.compile(r"^def (test_\w+)", re.MULTILINE)
DART_TEST = re.compile(r"^ *(test|testWidgets)\('([^']+)'", re.MULTILINE)
COMPILER_GONE = "Error: The Dart compiler exited unexpectedly."


class Call(NamedTuple):
    side: str  # old or new
    argv: list[str]
    folder: str


class RecordedRuns:
    def __init__(self, work: Path) -> None:
        self.work = work
        self.calls: list[Call] = []
        self.seconds = 0
        # how long each command takes
        self.takes = 7
        # (side, test name) -> outcome; a test not named here passes
        self.outcomes: dict[tuple[str, str], str] = {}
        # (side, test name, text) -> outcome, while the test's file holds the text
        self.outcomes_with_text: dict[tuple[str, str, str], str] = {}
        # (side, file name) that cannot be loaded
        self.broken: set[tuple[str, str]] = set()
        # files that lose their results when another one next to them does not compile
        self.swept_along: set[str] = set()
        # (side, file name) that skips itself as a whole
        self.skipped_files: set[tuple[str, str]] = set()
        # sides whose test run died before its end
        self.cut_short: set[str] = set()
        # (side, word of a command) -> exit code without a report; None: ran too long
        self.stops: dict[tuple[str, str], int | None] = {}

    def machine(self) -> Machine:
        return Machine(self.run, self.now)

    def now(self) -> datetime:
        return datetime(2026, 1, 2, 3, 4, tzinfo=timezone.utc) + timedelta(seconds=self.seconds)

    def run(self, argv: Sequence[str], folder: Path) -> int | None:
        side = "old" if self.work in folder.parents else "new"
        self.calls.append(Call(side, list(argv), folder.name))
        self.seconds += self.takes
        for (where, word), code in self.stops.items():
            if where == side and word in argv:
                return code
        report = next((a.split("=", 1)[1] for a in argv if a.startswith("--junitxml=")), None)
        if report:
            files = [a for a in argv if a.endswith(".py")]
            cases = [c for f in files for c in self._cases(side, folder, f)]
            died = side in self.cut_short
            text = "".join(cases[:-1] if died else cases)
            Path(report).write_text(f"<testsuites><testsuite>{text}</testsuite></testsuites>")
            return 2 if died else 1
        report = next(
            (a.split(":", 1)[1] for a in argv if a.startswith("--file-reporter=json:")), None
        )
        if report:
            files = [a for a in argv if a.endswith("_test.dart")]
            events = [*self._events(side, folder, files)]
            if side not in self.cut_short:
                events.append({"success": False, "type": "done"})
            Path(report).write_text(
                "".join(json.dumps(e, ensure_ascii=False) + "\n" for e in events)
            )
            return 1
        return 0

    def test_runs(self, side: str) -> list[Call]:
        reported = ("--junitxml=", "--file-reporter=json:")
        return [
            c for c in self.calls if c.side == side and any(a.startswith(reported) for a in c.argv)
        ]

    def _outcome(self, side: str, test: str, source: str) -> str:
        for (where, name, text), how in self.outcomes_with_text.items():
            if (where, name) == (side, test) and text in source:
                return how
        return self.outcomes.get((side, test), FINE)

    def _cases(self, side: str, folder: Path, name: str) -> Iterable[str]:
        module = name[: -len(".py")].replace("/", ".")
        if (side, Path(name).name) in self.broken:
            yield (
                f'<testcase classname="" name="{module}">'
                '<error message="collection failure">ImportError</error></testcase>'
            )
            return
        if (side, Path(name).name) in self.skipped_files:
            yield (
                f'<testcase classname="" name="{module}">'
                '<skipped message="collection skipped">needs a Mac</skipped></testcase>'
            )
            return
        source = (folder / name).read_text()
        for test in PY_TEST.findall(source):
            how = self._outcome(side, test, source)
            inner = ""
            if how == SKIP:
                inner = '<skipped type="pytest.skip" message="needs a Mac"/>'
            elif how.startswith("failed on "):
                inner = f"<error message={quoteattr(how)}/>"
            elif how != FINE:
                inner = f"<failure message={quoteattr(how)}>trace</failure>"
            yield f'<testcase classname="{module}" name="{test}">{inner}</testcase>'

    def _events(self, side: str, folder: Path, files: Sequence[str]) -> Iterator[dict[str, Any]]:
        broken = [f for f in files if (side, Path(f).name) in self.broken]
        number = 0
        for name in files:
            number += 10
            path = str(folder / name)
            url = f"file://{path}"
            swept = bool(broken) and Path(name).name in self.swept_along
            yield {"suite": {"id": number, "platform": "vm", "path": path}, "type": "suite"}
            yield _start(number, number + 1, f"loading {path}", [], None, None)
            if name in broken or swept:
                error = COMPILER_GONE if swept else f'Failed to load "{path}":\nCompilation failed'
                yield {"testID": number + 1, "error": error, "isFailure": False, "type": "error"}
                yield _done(number + 1, "error")
                continue
            yield _done(number + 1, "success", hidden=True)
            text = (folder / name).read_text()
            for at, found in enumerate(DART_TEST.finditer(text)):
                call, title = found.groups()
                test, line = number + 3 + at, text.count("\n", 0, found.start(2)) + 1
                how = self._outcome(side, title, text)
                started = _start(number, test, f"rows {title}", [number + 2], line, url)
                if call == "testWidgets":
                    started["test"].update(
                        line=174,
                        column=5,
                        url="package:flutter_test/src/widget_tester.dart",
                        root_line=line,
                        root_column=3,
                        root_url=url,
                    )
                yield started
                yield _done(
                    test, "success" if how in (FINE, SKIP) else "failure", skipped=how == SKIP
                )


def _start(
    suite: int, test: int, name: str, groups: list[int], line: int | None, url: str | None
) -> dict[str, Any]:
    return {
        "test": {
            "id": test,
            "name": name,
            "suiteID": suite,
            "groupIDs": groups,
            "line": line,
            "column": line and 3,
            "url": url,
        },
        "type": "testStart",
    }


def _done(
    test: int, result: str, *, skipped: bool = False, hidden: bool = False
) -> dict[str, object]:
    return {
        "testID": test,
        "result": result,
        "skipped": skipped,
        "hidden": hidden,
        "type": "testDone",
    }

"""The suites of red_green.py, and what their two test runners report."""

from __future__ import annotations

import json
import re
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import NamedTuple

from tools.os_compare import ERROR, FAILED, PASSED, SEVERITY, SKIPPED, Outcome, ReportError
from tools.os_compare import parse as parse_junit

COULD_NOT_RUN = "could not run"

# How pytest starts the message of a failure that means a name, module or parameter
# is not there. None having no attribute is a wrong value, not missing code.
MISSING_CODE = re.compile(
    r"(?:ModuleNotFoundError|ImportError|NameError): "
    r"|AttributeError: (?!'NoneType' object )"
    r"|TypeError: .*(?:got an unexpected keyword argument"
    r"|takes (?:from \d+ to )?\d+ positional arguments? but"
    r"|missing \d+ required (?:positional|keyword-only) arguments?:) "
)
PYTEST_FINISHED = (0, 1)  # all passed, some failed
PYTEST_USAGE_ERROR = 4  # also a conftest.py that cannot be imported
PYTEST_NO_TESTS = 5


class Test(NamedTuple):
    file: str  # from the repository root
    name: str  # empty for a file that is skipped as a whole


class Report(NamedTuple):
    tests: Mapping[Test, str] = {}
    places: Mapping[Test, tuple[int, int]] = {}  # line and column, where the runner says
    unloaded: frozenset[str] = frozenset()
    problem: str = ""  # why there is no result


class Suite(NamedTuple):
    key: str
    title: str
    folder: str  # where its commands run
    tests: str  # its test folder, from the root
    lang: str
    prepare: tuple[tuple[str, ...], ...]
    command: tuple[str, ...]
    report_option: str
    read: Callable[[Suite, Path, int, Sequence[str]], Report]
    # One compiler serves all files, so a file that does not compile can take the
    # results of another one with it.
    rerun_alone: bool = False

    def inside(self, file: str) -> str:
        """A path from the root, as seen from the suite's folder."""
        return file if self.folder == "." else file[len(self.folder) + 1 :]


# --- what the test runners report ----------------------------------------------------


def pytest_kind(outcome: Outcome) -> str:
    if outcome.kind == ERROR:
        after = outcome.detail.startswith("failed on teardown")
        return FAILED if after else COULD_NOT_RUN
    if outcome.kind == FAILED and MISSING_CODE.match(outcome.detail):
        return COULD_NOT_RUN
    return outcome.kind


def read_pytest(suite: Suite, path: Path, code: int, files: Sequence[str]) -> Report:
    if code == PYTEST_USAGE_ERROR:
        return Report(unloaded=frozenset(files))
    # a run that was interrupted leaves a report of the tests that had finished
    if code not in (*PYTEST_FINISHED, PYTEST_NO_TESTS):
        return no_result(code)
    try:
        found = parse_junit(str(path))
    except ReportError:
        return Report() if code == PYTEST_NO_TESTS else no_result(code)
    modules = {suite.inside(f)[: -len(".py")].replace("/", "."): f for f in files}
    tests: dict[Test, str] = {}
    unloaded = set()
    for name, outcome in found.items():
        classname, _, test = name.partition("::")
        if not classname:  # a file that failed or was skipped while it was collected
            if test in modules and outcome.kind == SKIPPED:
                tests[Test(modules[test], "")] = SKIPPED
            elif test in modules:
                unloaded.add(modules[test])
            continue
        module = next((m for m in modules if f"{classname}.".startswith(f"{m}.")), None)
        if module is not None:
            classes = classname[len(module) + 1 :].split(".")
            full = "::".join([*filter(None, classes), test])
            tests[Test(modules[module], full)] = pytest_kind(outcome)
    return Report(tests, unloaded=frozenset(unloaded))


def read_flutter(_suite: Suite, path: Path, code: int, files: Sequence[str]) -> Report:
    """Reads the JSON events of `flutter test`, one a line; the last one is `done`."""
    suites: dict[int, str] = {}
    started: dict[int, dict] = {}
    tests: dict[Test, str] = {}
    places: dict[Test, tuple[int, int]] = {}
    unloaded = set()
    try:
        # not splitlines(): a printed message may hold a line separator of Unicode's
        lines = path.read_text(encoding="utf-8").split("\n")
        events = [json.loads(line) for line in lines if line]
    except (OSError, ValueError):
        events = []
    if not events or events[-1].get("type") != "done":
        return no_result(code)
    for event in events:
        if event["type"] == "suite":
            absolute = event["suite"]["path"]
            suites[event["suite"]["id"]] = next(f for f in files if absolute.endswith(f"/{f}"))
        elif event["type"] == "testStart":
            started[event["test"]["id"]] = event["test"]
        elif event["type"] == "testDone" and not event["hidden"]:
            test = started[event["testID"]]
            file = suites[test["suiteID"]]
            passed = event["result"] == "success"
            if not test["groupIDs"]:  # the loading of the file itself
                unloaded.update([] if passed else [file])
                continue
            key = Test(file, test["name"])
            kind = SKIPPED if event["skipped"] else PASSED if passed else FAILED
            tests[key] = min(kind, tests.get(key, kind), key=SEVERITY.index)
            # testWidgets is a library function: its call in the test file is the root
            line, column = (test.get(f"root_{at}") or test.get(at) for at in ("line", "column"))
            if line and column:
                places[key] = (line, column)
    return Report(tests, places, frozenset(unloaded - {t.file for t in tests}))


def no_result(code: int) -> Report:
    return Report(problem=f"the test run ended with exit code {code} and no complete result")


PYTEST = ("-p", "no:cacheprovider", "--continue-on-collection-errors")
SUITES = (
    Suite(
        key="server",
        title="Server",
        folder="backend",
        tests="backend/tests",
        lang="py",
        prepare=(("uv", "sync", "--locked"),),
        command=("uv", "run", "--locked", "pytest", "-n", "4", *PYTEST),
        report_option="--junitxml=",
        read=read_pytest,
    ),
    Suite(
        key="app",
        title="App",
        folder="frontend",
        tests="frontend/test",
        lang="dart",
        prepare=(
            ("flutter", "pub", "get", "--enforce-lockfile"),
            ("make", "-C", "..", "codegen"),
        ),
        command=("flutter", "test", "--concurrency=4", "--timeout", "15s"),
        report_option="--file-reporter=json:",
        read=read_flutter,
        rerun_alone=True,
    ),
    Suite(
        key="tools",
        title="Tools",
        folder=".",
        tests="tools/tests",
        lang="py",
        prepare=(),
        # as `make full-tools` runs them
        command=(
            *("uv", "run", "--no-project", "--python", "3.9", "--with", "pytest<9"),
            *("python", "-m", "pytest", "--rootdir=.", *PYTEST),
        ),
        report_option="--junitxml=",
        read=read_pytest,
    ),
)

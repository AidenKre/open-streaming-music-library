"""Runs the new and changed tests of a pull request on the code before it and on the
code with it, and writes both answers on one page.

  red_green.py plan --base REF --head SHA --number N --pulls FILE --output FILE --page FILE
  red_green.py run  --base REF --head SHA --start JSON --work DIR --page FILE

plan finds the code before the change. FILE of --pulls holds a line `NUMBER SHA` for
each open pull request with the same base branch. --output gets the GitHub outputs
run=true|false, one true|false for each suite, and start=JSON for the run command.
run works in the checkout of --head, puts the old code in DIR, and exits 1 when a new
or changed test does not pass on the new code. --page is appended to, in Markdown.

Each suite runs up to three times: the edited test files as they were on the old code,
to know which tests are new or changed; all changed test files on the old code, with
the pull request's test folders laid over it; and the same files on the new code. A
test counts as changed when its own code differs, not when only a helper or, in Python,
a decorator does. Test and file names are the pull request's own text: they never pass
through a shell.
"""

from __future__ import annotations

import argparse
import ast
import json
import re
import shlex
import subprocess
import sys
from collections.abc import Callable, Iterable, Mapping, Sequence
from datetime import datetime, timezone
from pathlib import Path
from typing import NamedTuple

if not __package__:  # run as a script: `tools` is imported from the folder above
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from tools.check_git import _names, git
from tools.check_session import Stop, _stop, child_env
from tools.floor_guard import closing, is_test, lang_of, scan
from tools.os_compare import ERROR, FAILED, PASSED, SEVERITY, SKIPPED, Outcome, ReportError
from tools.os_compare import parse as parse_junit

COULD_NOT_RUN = "could not run"

NEW = "new"
CHANGED = "changed"
UNCHANGED = "unchanged"
UNTOLD = "untold"  # in an edited file, and whether it changed is not known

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

MINUTES = 10  # for one command
TOO_LONG = f"ran longer than {MINUTES} minutes and was stopped"
TITLE = "## The new tests without and with the change"
MAX_LISTED = 200
# A test of a script that writes to these must not reach the real ones.
STEP_FILES = frozenset(
    {"GITHUB_ENV", "GITHUB_OUTPUT", "GITHUB_PATH", "GITHUB_STATE", "GITHUB_STEP_SUMMARY"}
)
MERGE_AUTHOR = {
    f"GIT_{who}_{what}": value
    for who in ("AUTHOR", "COMMITTER")
    for what, value in (
        ("NAME", "red_green"),
        ("EMAIL", "red_green@localhost"),
        ("DATE", "2000-01-01T00:00:00Z"),
    )
}


class Pull(NamedTuple):
    number: int
    sha: str


class Start(NamedTuple):
    """Where the pull request's own change begins: at the newest commits of the pull
    requests directly below, or at the merge base when there are none."""

    below: tuple[Pull, ...]
    merge_base: str
    newer: tuple[int, ...]  # below too, but with a commit this branch does not have


class Machine(NamedTuple):
    """What a run needs from the computer. run gives the exit code of a command in a
    folder, or None when it had to be stopped at the time limit."""

    run: Callable[[Sequence[str], Path], int | None]
    now: Callable[[], datetime]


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


class Row(NamedTuple):
    test: Test
    change: str
    old: str
    new: str

    def fails(self) -> bool:
        return self.new not in (PASSED, SKIPPED)


class Result(NamedTuple):
    """One suite's answer."""

    suite: Suite
    files: int
    rows: list[Row]
    old: Report
    new: Report
    seconds: tuple[float, float]

    def not_passing(self) -> list[str]:
        """What is not shown to pass on the new code, by name."""
        failed = [shown(r.test) for r in self.rows if r.fails()]
        return [*sorted(self.new.unloaded), *failed]

    def red(self) -> bool:
        return bool(self.new.problem or self.not_passing())


# --- the code before the change ------------------------------------------------------


def within(root: Path, commit: str, others: Sequence[str]) -> bool:
    """Whether one of the others is this commit or contains it."""
    return not git(root, "rev-list", "-n1", commit, "--not", *others).strip()


def is_here(root: Path, commit: str) -> bool:
    try:
        git(root, "cat-file", "-e", f"{commit}^{{commit}}")
    except Stop:
        return False
    return True


def shared(root: Path, one: str, other: str) -> list[str]:
    """The newest commits both contain."""
    try:
        return git(root, "merge-base", "--all", one, other).split()
    except Stop:  # no common history
        return []


def find_start(root: Path, base: str, head: str, number: int, pulls: Sequence[Pull]) -> Start:
    merge_base = git(root, "merge-base", base, head).strip()
    others = [p for p in pulls if p.number != number and p.sha != head and is_here(root, p.sha)]
    contained = {
        p.sha: p
        for p in others
        if within(root, p.sha, [head]) and not within(root, p.sha, [merge_base])
    }
    below = tuple(
        p
        for sha, p in contained.items()
        if not any(within(root, sha, [other]) for other in contained if other != sha)
    )
    starts = [merge_base, *(p.sha for p in below)]
    newer = []
    for pull in others:
        # Two branches that parted look the same from both sides. Stacks are opened
        # from the bottom, so the lower number is taken for the one below.
        if pull.number > number or within(root, pull.sha, [head]):
            continue
        common = shared(root, head, pull.sha)
        if head not in common and any(not within(root, c, starts) for c in common):
            newer.append(pull.number)
    return Start(below, merge_base, tuple(sorted(newer)))


def commit_before(root: Path, start: Start) -> str:
    """The commit to run as the old code; Stop when several do not merge."""
    if not start.below:
        return start.merge_base
    commit = start.below[0].sha
    # a fixed author and date, so that the same start always gives the same commit
    env = {**child_env(), **MERGE_AUTHOR}
    for pull in start.below[1:]:
        tree = git(root, "merge-tree", "--write-tree", commit, pull.sha).strip()
        parents = ("-p", commit, "-p", pull.sha)
        commit = git(root, "commit-tree", tree, *parents, "-m", "merge", env=env).strip()
    return commit


def changed_files(root: Path, before: str, head: str, kinds: str) -> list[str]:
    options = ("-z", "--name-only", "--no-renames", f"--diff-filter={kinds}")
    return _names(git(root, "diff", *options, before, head))


def tests_of(suite: Suite, files: Iterable[str]) -> list[str]:
    return [
        f
        for f in files
        if f.startswith(f"{suite.tests}/") and is_test(f) and lang_of(f) == suite.lang
    ]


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


# --- running -------------------------------------------------------------------------


def run_command(argv: Sequence[str], folder: Path) -> int | None:
    sys.stdout.write(f"{plain(shlex.join(argv))}\n")
    sys.stdout.flush()
    env = {k: v for k, v in child_env().items() if k not in STEP_FILES}
    proc = subprocess.Popen(
        argv, cwd=folder, env=env, stdin=subprocess.DEVNULL, start_new_session=True
    )
    try:
        return proc.wait(MINUTES * 60)
    except subprocess.TimeoutExpired:
        _stop(proc)
        return None


THIS_MACHINE = Machine(run_command, lambda: datetime.now(timezone.utc))


class Side:
    """One checkout, the old or the new code, and the time its tests took."""

    def __init__(self, root: Path, work: Path, machine: Machine) -> None:
        self.root, self.work, self.machine = root, work, machine
        self.unprepared: dict[str, str] = {}
        self.seconds: dict[str, float] = {}

    def prepare(self, suite: Suite) -> None:
        for argv in suite.prepare:
            code = self.machine.run(argv, self.root / suite.folder)
            if code != 0:
                why = TOO_LONG if code is None else f"ended with exit code {code}"
                self.unprepared[suite.key] = f"`{shlex.join(argv)}` {why}"
                return

    def test(self, suite: Suite, files: Sequence[str]) -> Report:
        if suite.key in self.unprepared:
            return Report(problem=self.unprepared[suite.key])
        if not files:
            return Report()
        began = self.machine.now()
        found = self._run(suite, files)
        if suite.rerun_alone and len(files) > 1:
            for file in sorted(found.unloaded):
                alone = self._run(suite, [file])
                if alone.problem:
                    found = alone
                    break
                found = Report(
                    {**found.tests, **alone.tests},
                    {**found.places, **alone.places},
                    found.unloaded - {file} | alone.unloaded,
                )
        spent = (self.machine.now() - began).total_seconds()
        self.seconds[suite.key] = self.seconds.get(suite.key, 0) + spent
        return found

    def _run(self, suite: Suite, files: Sequence[str]) -> Report:
        report = self.work / "report"
        if report.exists():
            report.unlink()
        option = f"{suite.report_option}{report}"
        argv = [*suite.command, option, *map(suite.inside, files)]
        code = self.machine.run(argv, self.root / suite.folder)
        if code is None:
            return Report(problem=f"the test run {TOO_LONG}")
        return suite.read(suite, report, code, files)


# --- which tests are new or changed --------------------------------------------------


def python_code(text: str) -> dict[str, str]:
    """Each function's parameters and body by its name with its classes, without
    layout, comments and decorators."""
    found: dict[str, str] = {}

    def visit(body: Iterable[ast.AST], prefix: str) -> None:
        for node in body:
            if isinstance(node, ast.ClassDef):
                visit(node.body, f"{prefix}{node.name}::")
            elif isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                parts = [ast.dump(part) for part in (node.args, *node.body)]
                found[f"{prefix}{node.name}"] = "\n".join(parts)

    try:
        visit(ast.parse(text).body, "")
    except (SyntaxError, ValueError):
        return {}
    return found


def dart_code(text: str, place: tuple[int, int]) -> str | None:
    """The arguments of the call at this line and column, without layout and comments."""
    source = scan(text, "dart")
    line, column = place
    if line > len(source.bare):
        return None
    code, bare = "\n".join(source.code), "\n".join(source.bare)
    at = sum(len(row) + 1 for row in source.bare[: line - 1]) + column - 1
    start = bare.find("(", at)
    return " ".join(code[start : closing(bare, start) + 1].split()) if start >= 0 else None


def own_code(
    root: Path, commit: str, suite: Suite, files: Sequence[str], report: Report
) -> dict[Test, str]:
    """The source of each reported test in these files, where it can be found."""
    found: dict[Test, str] = {}
    for file in files:
        text = git(root, "show", f"{commit}:{file}")
        functions = python_code(text) if suite.lang == "py" else {}
        for test in (t for t in report.tests if t.file == file):
            if suite.lang == "py":
                code = functions.get(test.name.partition("[")[0])
            else:
                place = report.places.get(test)
                code = dart_code(text, place) if place else None
            if code is not None:
                found[test] = code
    return found


class Edited(NamedTuple):
    """The test files that were there before: their run on the untouched old code, and
    the source of their tests on both sides."""

    files: Sequence[str]
    run: Report
    before: Mapping[Test, str]
    now: Mapping[Test, str]

    def change(self, test: Test) -> str:
        if test.file not in self.files:
            return NEW
        if self.run.problem:
            return UNTOLD
        if test not in self.run.tests:
            return NEW
        before, now = self.before.get(test), self.now.get(test)
        if before is None or now is None:
            return UNTOLD
        return UNCHANGED if before == now else CHANGED


def compare(edited: Edited, old: Report, new: Report) -> list[Row]:
    """A row for each test on the new code, but the unchanged ones."""
    # a file that was skipped as a whole has one result, without a test's name
    whole = {test.file: kind for test, kind in old.tests.items() if not test.name}
    rows = [
        Row(
            test,
            edited.change(test),
            old.tests.get(test, whole.get(test.file, COULD_NOT_RUN)),
            kind,
        )
        for test, kind in sorted(new.tests.items())
    ]
    return [row for row in rows if row.change != UNCHANGED]


def lay_over(root: Path, head: str, files: Sequence[str]) -> int:
    """Makes the test folders this change touches as they are in head, and returns how
    many of the added or edited files are helpers."""
    touched = [(s, [f for f in files if f.startswith(f"{s.tests}/")]) for s in SUITES]
    helpers = 0
    for suite, ours in touched:
        if ours:
            git(root, "restore", f"--source={head}", "--staged", "--worktree", "--", suite.tests)
            helpers += len(ours) - len(tests_of(suite, ours))
    return helpers


def measure(
    root: Path, work: Path, before: str, head: str, machine: Machine
) -> tuple[list[Result], int]:
    """Runs every suite with changed test files on both sides; also the number of
    helper files laid over the old code."""
    files = changed_files(root, before, head, "AM")
    existing = changed_files(root, before, head, "M")
    suites = [s for s in SUITES if tests_of(s, files)]
    work.mkdir(parents=True, exist_ok=True)
    git(root, "worktree", "add", "--detach", str(work / "before"), before)
    old, new = Side(work / "before", work, machine), Side(root, work, machine)
    untouched: dict[str, Report] = {}
    for suite in suites:
        old.prepare(suite)
        untouched[suite.key] = old.test(suite, tests_of(suite, existing))
    helpers = lay_over(old.root, head, files)
    results = []
    for suite in suites:
        ours, edited = tests_of(suite, files), tests_of(suite, existing)
        on_old = old.test(suite, ours)
        new.prepare(suite)
        on_new = new.test(suite, ours)
        was = untouched[suite.key]
        told = Edited(
            edited,
            was,
            own_code(root, before, suite, edited, was),
            own_code(root, head, suite, edited, on_new),
        )
        seconds = (old.seconds.get(suite.key, 0), new.seconds.get(suite.key, 0))
        rows = compare(told, on_old, on_new)
        results.append(Result(suite, len(ours), rows, on_old, on_new, seconds))
    return results, helpers


# --- the page ------------------------------------------------------------------------


def plain(text: str) -> str:
    """The text on one line, without characters that do not print."""
    return "".join(c if c.isprintable() else " " for c in text)


def quoted(text: str) -> str:
    """The text as a Markdown code span, in which nothing is markup."""
    return f"`{plain(text).replace('`', chr(39))}`"


def shown(test: Test) -> str:
    return f"{test.file}::{test.name}" if test.name else test.file


def listed(title: str, names: Sequence[str]) -> list[str]:
    if not names:
        return []
    more = len(names) - MAX_LISTED
    lines = [f"**{title}** ({len(names)})", "", *(f"- {quoted(n)}" for n in names[:MAX_LISTED])]
    return [*lines, *([f"- and {more} more"] if more > 0 else []), ""]


def counts(result: Result) -> list[str]:
    old: list[tuple[str, Callable[[Row], bool]]] = [
        ("Old code: ran and failed", lambda r: r.old == FAILED),
        ("Old code: could not run", lambda r: r.old == COULD_NOT_RUN),
        ("Old code: passed", lambda r: r.old == PASSED),
    ]
    new: list[tuple[str, Callable[[Row], bool]]] = [
        ("New code: passed", lambda r: r.new == PASSED),
        ("New code: did not pass", Row.fails),
    ]
    if any(r.old == SKIPPED for r in result.rows):
        old.append(("Old code: skipped", lambda r: r.old == SKIPPED))
    if any(r.new == SKIPPED for r in result.rows):
        new.append(("New code: skipped", lambda r: r.new == SKIPPED))
    lines = ["| | New tests | Changed tests |", "| --- | --- | --- |"]
    for label, holds in [*([] if result.old.problem else old), *new]:
        cells = (sum(r.change == c and holds(r) for r in result.rows) for c in (NEW, CHANGED))
        lines.append(f"| {label} | {' | '.join(map(str, cells))} |")
    return [*lines, ""]


def suite_lines(result: Result) -> list[str]:
    suite, rows = result.suite, result.rows
    folder = "the root of the repository" if suite.folder == "." else quoted(suite.folder)
    command = " ".join([*suite.command, f"{suite.report_option}FILE"])
    old, new = (f"{round(s)} s" for s in result.seconds)
    lines = [
        f"### {suite.title}",
        "",
        f"- Command: {quoted(command)} and the {result.files} changed test files",
        f"- Folder: {folder}",
        f"- Time: {old} on the old code, {new} on the new code",
        "",
    ]
    for side, report in (("Old", result.old), ("New", result.new)):
        if report.problem:
            lines += [f"**{side} code: not run**: {plain(report.problem)}.", ""]
    if result.new.problem:
        return lines
    lines += counts(result)
    untold = sum(r.change == UNTOLD for r in rows)
    if untold:
        lines += [f"Not counted, for it is not known whether they changed: {untold} tests.", ""]
    both = [r for r in rows if r.change != UNTOLD and r.new == PASSED and r.old == PASSED]
    passed_on_both = [] if result.old.problem else [shown(r.test) for r in both]
    skipped = [shown(r.test) for r in rows if r.change != UNTOLD and r.new == SKIPPED]
    lines += listed("Did not pass on the new code", result.not_passing())
    lines += listed("Passed on both, so they show nothing about the change", passed_on_both)
    lines += listed("Skipped on the new code, so they show nothing here", skipped)
    return lines


def described(start: Start, base: str) -> str:
    numbers = " and ".join(f"#{p.number}" for p in start.below)
    if not start.below:
        return f"the merge base with {quoted(base)}"
    if len(start.below) == 1:
        return f"the newest commit of {numbers}, the pull request directly below"
    return f"the newest commits of {numbers}, the pull requests directly below, merged"


def page(head_lines: Sequence[str], results: Sequence[Result], helpers: int, start: Start) -> str:
    verdict = "Every new and changed test that ran passes on the new code."
    if any(r.red() for r in results):
        verdict = "Red: not every new or changed test is shown to pass on the new code."
    lines = [TITLE, "", verdict, "", *head_lines]
    lines.append(
        f"- The pull request's test files and {helpers} helper files were laid over the old code"
    )
    lines += [
        f"- #{n} has a newer commit that this branch does not have, so its tests are"
        " counted here too."
        for n in start.newer
    ]
    lines.append("")
    for result in results:
        lines += suite_lines(result)
    lines += [
        "The script comes from the base branch. The workflow file that calls it is the"
        " pull request's own.",
        "",
    ]
    return "\n".join(lines)


# --- the commands --------------------------------------------------------------------


def append(path: str, text: str) -> None:
    with open(path, "a", encoding="utf-8") as out:
        out.write(text)


def plan(args: argparse.Namespace, root: Path) -> int:
    pulls = []
    for line in Path(args.pulls).read_text(encoding="utf-8").splitlines():
        number, sha = line.split()
        pulls.append(Pull(int(number), sha))
    start = find_start(root, args.base, args.head, args.number, pulls)
    changed: dict[str, bool] = {s.key: False for s in SUITES}
    why = ""
    try:
        before = commit_before(root, start)
    except Stop:
        numbers = " and ".join(f"#{p.number}" for p in start.below)
        why = f"Not run: {numbers} are both directly below, and their commits do not merge."
    else:
        files = changed_files(root, before, args.head, "AM")
        changed = {s.key: bool(tests_of(s, files)) for s in SUITES}
        if not any(changed.values()):
            why = "No test file changed, so there is nothing to run."
    if why:
        append(args.page, f"{TITLE}\n\n{why}\n")
    flags = {"run": not why, **changed}
    outputs = [f"{key}={str(value).lower()}\n" for key, value in flags.items()]
    append(args.output, "".join([*outputs, f"start={json.dumps(start._asdict())}\n"]))
    return 0


def run(args: argparse.Namespace, root: Path, machine: Machine) -> int:
    given = json.loads(args.start)
    below = tuple(Pull(number, sha) for number, sha in given["below"])
    start = Start(below, given["merge_base"], tuple(given["newer"]))
    before = commit_before(root, start)
    began = machine.now()
    results, helpers = measure(root, Path(args.work), before, args.head, machine)
    head_lines = [
        f"- Old code: `{before}`, {described(start, args.base)}",
        f"- New code: `{args.head}`",
        f"- Run on {began:%Y-%m-%d %H:%M} UTC",
    ]
    text = page(head_lines, results, helpers, start)
    append(args.page, text)
    return 1 if any(r.red() for r in results) else 0


def main(argv: Sequence[str], machine: Machine | None = None) -> int:
    parser = argparse.ArgumentParser(prog="red_green.py")
    commands = parser.add_subparsers(dest="command", required=True)
    planning, running = commands.add_parser("plan"), commands.add_parser("run")
    for each in (planning, running):
        for name in ("--base", "--head", "--page"):
            each.add_argument(name, required=True)
    planning.add_argument("--number", type=int, required=True)
    planning.add_argument("--pulls", required=True)
    planning.add_argument("--output", required=True)
    running.add_argument("--start", required=True)
    running.add_argument("--work", required=True)
    args = parser.parse_args(argv)
    try:
        if args.command == "plan":
            return plan(args, Path.cwd())
        return run(args, Path.cwd(), machine or THIS_MACHINE)
    except Stop as stop:
        sys.stderr.write(f"{stop.line}\n")
        return stop.code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

"""tools/red_green.py: the runs on the old and the new code and the page about them,
with recorded output of the two test runners."""

from __future__ import annotations

import json
from collections.abc import Callable, Sequence
from pathlib import Path

import pytest

from tools.red_green import main
from tools.tests.recorded_runs import FAIL, SKIP, RecordedRuns
from tools.tests.small_repository import SmallRepository

SERVER_TESTS = "backend/tests/test_rows.py"
APP_TESTS = "frontend/test/rows_test.dart"


def py(**tests: str) -> str:
    return "".join(f"def test_{name}():\n    assert {body}\n\n" for name, body in tests.items())


def dart(**tests: str) -> str:
    """The unchanged test is a widget test, whose own line the runner reports apart."""
    rows = "".join(
        f"  {'testWidgets' if name == 'kept' else 'test'}('{name}', () => expect({body}, 1));\n"
        for name, body in tests.items()
    )
    return f"void main() {{\n{rows}}}\n"


class Change:
    """A pull request 7 on main, and its run."""

    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.repo = SmallRepository(tmp_path / "osml", monkeypatch)
        self.work = tmp_path / "work"
        self.page = tmp_path / "page"
        self.runs = RecordedRuns(self.work)
        self.before = self.repo.commit(
            {
                SERVER_TESTS: py(kept="1", reworded="2"),
                APP_TESTS: dart(kept="1", reworded="2"),
                "backend/tests/rows.py": "old = 1\n",
                "backend/tests/gone.py": "x = 1\n",
                "backend/app/rows.py": "old = 1\n",
            }
        )
        self.head = ""

    def commit(self, files: dict[str, str | None]) -> None:
        self.head = self.repo.commit(files)

    def run(self, below: Sequence[int] = (), newer: Sequence[int] = ()) -> tuple[int, str]:
        """The exit code and the page, with pull requests of these numbers below."""
        pulls = [[number, self.before] for number in below]
        start = {"below": pulls, "merge_base": self.before, "newer": newer}
        argv = ["run", "--base", "origin/main", "--head", self.head, "--start", json.dumps(start)]
        argv += ["--work", str(self.work), "--page", str(self.page)]
        code = main(argv, self.runs.machine())
        return code, self.page.read_text()


@pytest.fixture
def change(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Change:
    return Change(tmp_path, monkeypatch)


def rows(page: str) -> dict[str, list[int]]:
    """The page's table: each label with its count of new and of changed tests."""
    found = {}
    for line in page.splitlines():
        cells = [c.strip() for c in line.strip("|").split("|")]
        if line.startswith("|") and cells[-1].isdigit():
            found[cells[0]] = [int(c) for c in cells[1:]]
    return found


FAILED = "Old code: ran and failed"
COULD_NOT = "Old code: could not run, the code they use did not exist"
PASSED = "Old code: passed"
NEW_PASSED = "New code: passed"
NEW_NOT = "New code: did not pass"


@pytest.mark.parametrize("side", ["server", "app"])
def test_failed_unloadable_and_passed_on_the_old_code_are_three_counts(
    change: Change, side: str
) -> None:
    if side == "server":
        names = ["backend/tests/test_new.py", "backend/tests/test_unloadable.py"]
        change.commit({names[0]: py(a="1", b="2", c="3"), names[1]: py(d="4", e="5")})
        change.runs.outcomes = {("old", "test_a"): FAIL, ("old", "test_b"): FAIL}
    else:
        names = ["frontend/test/new_test.dart", "frontend/test/unloadable_test.dart"]
        change.commit({names[0]: dart(a="1", b="2", c="3"), names[1]: dart(d="4", e="5")})
        change.runs.outcomes = {("old", "a"): FAIL, ("old", "b"): FAIL}
    change.runs.broken = {("old", Path(names[1]).name)}
    code, page = change.run()
    assert code == 0
    found = rows(page)
    assert (found[FAILED], found[COULD_NOT], found[PASSED]) == ([2, 0], [2, 0], [1, 0])
    assert (found[NEW_PASSED], found[NEW_NOT]) == ([5, 0], [0, 0])
    # the one that passed on both is named, the others are not
    test = "test_c" if side == "server" else "rows c"
    assert [line for line in page.splitlines() if line.startswith("- `") and "::" in line] == [
        f"- `{names[0]}::{test}`"
    ]


@pytest.mark.parametrize(
    ("message", "label"),
    [
        ("ModuleNotFoundError: No module named 'app.new'", COULD_NOT),
        ("ImportError: cannot import name 'new' from 'app.rows'", COULD_NOT),
        ("AttributeError: module 'app.rows' has no attribute 'new'", COULD_NOT),
        ("AttributeError: 'Rows' object has no attribute 'new'", COULD_NOT),
        ("TypeError: read() got an unexpected keyword argument 'new'", COULD_NOT),
        ('failed on setup with "ValueError: x"', COULD_NOT),
        ("AttributeError: 'NoneType' object has no attribute 'id'", FAILED),
        ("TypeError: unsupported operand type(s) for +: 'int' and 'str'", FAILED),
        ('failed on teardown with "ValueError: x"', FAILED),
    ],
)
def test_code_missing_only_at_run_time_is_told_from_a_failure(
    change: Change, message: str, label: str
) -> None:
    change.commit({"backend/tests/test_new.py": py(a="1")})
    change.runs.outcomes = {("old", "test_a"): message}
    found = rows(change.run()[1])
    assert found[label] == [1, 0]
    assert found[FAILED][0] + found[COULD_NOT][0] + found[PASSED][0] == 1


@pytest.mark.parametrize(("path", "make"), [(SERVER_TESTS, py), (APP_TESTS, dart)])
def test_an_edited_file_counts_new_and_changed_tests_and_not_the_others(
    change: Change, path: str, make: Callable[..., str]
) -> None:
    # the new test comes first, so that the unchanged one stands on another line
    change.commit({path: make(added="3", kept="1", reworded="1")})
    prefix = "test_" if path == SERVER_TESTS else ""
    change.runs.outcomes = {("old", f"{prefix}added"): FAIL, ("old", f"{prefix}reworded"): FAIL}
    code, page = change.run()
    assert code == 0
    assert (rows(page)[FAILED], rows(page)[PASSED]) == ([1, 1], [0, 0])
    assert "kept" not in page
    assert "not known" not in page


@pytest.mark.parametrize("name", ["test_added", "test_reworded"])
def test_a_new_or_changed_test_that_fails_on_the_new_code_is_red_and_named(
    change: Change, name: str
) -> None:
    change.commit({SERVER_TESTS: py(kept="1", reworded="1", added="3")})
    change.runs.outcomes = {("old", name): FAIL, ("new", name): FAIL}
    code, page = change.run()
    assert code == 1
    assert sum(rows(page)[NEW_NOT]) == 1
    assert f"`{SERVER_TESTS}::{name}`" in page


@pytest.mark.parametrize("path", ["backend/tests/test_new.py", "frontend/test/new_test.dart"])
def test_a_file_that_cannot_be_loaded_is_red_on_the_new_code_only(
    change: Change, path: str
) -> None:
    change.commit({path: py(a="1") if path.endswith(".py") else dart(a="1")})
    change.runs.broken = {("old", Path(path).name)}
    assert change.run()[0] == 0
    change.runs.broken = {("new", Path(path).name)}
    change.repo.git("worktree", "remove", "--force", str(change.work / "before"))
    change.page.write_text("")
    code, page = change.run()
    assert code == 1
    assert f"`{path}`" in page


def test_a_test_skipped_on_the_new_code_is_named_and_not_red(change: Change) -> None:
    change.commit({"backend/tests/test_new.py": py(a="1")})
    change.runs.outcomes = {("old", "test_a"): SKIP, ("new", "test_a"): SKIP}
    code, page = change.run()
    assert code == 0
    found = rows(page)
    assert (found[PASSED], found[NEW_PASSED], found[NEW_NOT]) == ([0, 0], [0, 0], [0, 0])
    assert "`backend/tests/test_new.py::test_a`" in page


def test_a_file_that_lost_its_results_to_another_ones_compile_error_runs_alone(
    change: Change,
) -> None:
    change.commit(
        {"frontend/test/a_test.dart": dart(a="1"), "frontend/test/b_test.dart": dart(b="1")}
    )
    change.runs.broken = {("old", "b_test.dart")}
    change.runs.swept_along = {"a_test.dart"}
    change.runs.outcomes = {("old", "a"): FAIL}
    found = rows(change.run()[1])
    assert (found[FAILED], found[COULD_NOT]) == ([1, 0], [1, 0])


def test_the_old_code_gets_the_pull_requests_test_folders_and_nothing_else(
    change: Change,
) -> None:
    change.commit(
        {
            "backend/tests/test_new.py": py(a="1"),
            "backend/tests/rows.py": "new = 1\n",
            "backend/tests/gone.py": None,
            "backend/tests/contracts/keys.json": "{}\n",
            "backend/app/rows.py": "new = 1\n",
        }
    )
    page = change.run()[1]
    old = change.work / "before" / "backend"
    assert (old / "tests/rows.py").read_text() == "new = 1\n"
    assert not (old / "tests/gone.py").exists()
    assert (old / "app/rows.py").read_text() == "old = 1\n"
    assert "2 helper files" in page


def test_the_page_has_the_command_the_folder_both_commits_and_the_time(change: Change) -> None:
    change.commit({SERVER_TESTS: py(kept="1", reworded="1")})
    change.runs.outcomes = {("old", "test_reworded"): FAIL}
    page = change.run()[1]
    for text in (change.before, change.head, "uv run --locked pytest", "`backend`"):
        assert text in page
    assert "merge base with `origin/main`" in page
    assert "2026-01-02 03:04 UTC" in page
    # two runs on the old code, one of them before the pull request's files are there
    assert "14 s" in page
    assert "7 s" in page
    for name in ("test_rows", "test_reworded", "test_kept", str(change.work)):
        assert name not in page


def test_the_page_names_the_pull_request_below_and_one_with_a_newer_commit(
    change: Change,
) -> None:
    change.commit({"backend/tests/test_new.py": py(a="1")})
    page = change.run(below=[3], newer=[5])[1]
    assert f"`{change.before}`, the newest commit of #3, the pull request directly below" in page
    assert (
        "#5 has a newer commit that this branch does not have, so its tests are counted here too."
    ) in page


@pytest.mark.parametrize(
    ("side", "word", "answer", "code"),
    [
        ("old", "sync", 1, 0),
        ("old", "pytest", None, 0),
        ("old", "pytest", 3, 0),
        ("new", "sync", 1, 1),
        ("new", "pytest", None, 1),
    ],
)
def test_a_side_without_a_result_is_not_run_and_only_the_new_one_is_red(
    change: Change, side: str, word: str, answer: int | None, code: int
) -> None:
    change.commit({"backend/tests/test_new.py": py(a="1")})
    change.runs.stops = {(side, word): answer}
    found, page = change.run()
    assert found == code
    name = "Old" if side == "old" else "New"
    assert f"{name} code: not run" in page
    assert ("ran longer than" in page) is (answer is None)
    assert FAILED not in rows(page) or side == "new"


@pytest.mark.parametrize(("side", "code"), [("old", 0), ("new", 1)])
def test_an_app_run_that_died_half_way_is_not_counted(change: Change, side: str, code: int) -> None:
    change.commit({"frontend/test/new_test.dart": dart(a="1")})
    change.runs.cut_short = {side}
    found, page = change.run()
    assert found == code
    assert f"{side.title()} code: not run" in page


def test_tests_of_an_edited_file_are_not_counted_when_the_untouched_run_gives_nothing(
    change: Change,
) -> None:
    change.commit(
        {APP_TESTS: dart(kept="1", reworded="1"), "frontend/test/new_test.dart": dart(a="1")}
    )
    change.runs.cut_short = {"old"}
    page = change.run()[1]
    assert "not known whether they changed: 2 tests" in page
    assert rows(page)[NEW_PASSED] == [1, 0]


def test_helpers_the_old_code_cannot_load_leave_its_tests_unable_to_run(change: Change) -> None:
    change.commit({"backend/tests/test_new.py": py(a="1", b="2")})
    # pytest's exit code for a conftest.py that cannot be imported
    change.runs.stops = {("old", "pytest"): 4}
    code, page = change.run()
    assert code == 0
    assert rows(page)[COULD_NOT] == [2, 0]


def test_a_file_name_cannot_write_markup_on_the_page(change: Change) -> None:
    path = "frontend/test/a`<b>\n# x_test.dart"
    # U+2028 ends a line for some readers, and the runner writes it as it is
    change.commit({path: dart(**{"a\u2028": "1"})})
    code, page = change.run()
    assert code == 0
    assert "- `frontend/test/a'<b> # x_test.dart::rows a `" in page
    assert "\n# x" not in page


def test_a_run_of_every_suite_has_its_own_counts(change: Change) -> None:
    change.commit(
        {
            "backend/tests/test_new.py": py(a="1"),
            "frontend/test/new_test.dart": dart(b="1"),
            "tools/tests/test_new.py": py(c="1"),
        }
    )
    change.runs.outcomes = {("old", "test_a"): FAIL, ("old", "b"): FAIL, ("old", "test_c"): FAIL}
    code, page = change.run()
    assert code == 0
    assert [t for t in page.splitlines() if t.startswith(f"| {FAILED}")] == [
        f"| {FAILED} | 1 | 0 |"
    ] * 3
    assert [c.folder for c in change.runs.test_runs("new")] == ["backend", "frontend", "osml"]

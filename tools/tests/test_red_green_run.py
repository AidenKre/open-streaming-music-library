"""tools/red_green.py: the runs on the old and the new code and the page about them,
with recorded output of the two test runners."""

from __future__ import annotations

import json
import subprocess
from collections.abc import Callable, Sequence
from pathlib import Path
from types import SimpleNamespace

import pytest

from tools import red_green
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
COULD_NOT = "Old code: could not run"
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
        ("TypeError: read() takes 1 positional argument but 2 were given", COULD_NOT),
        ("TypeError: read() takes from 1 to 2 positional arguments but 3 were given", COULD_NOT),
        ("TypeError: read() missing 1 required positional argument: 'old'", COULD_NOT),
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
    change.runs.outcomes = {("old", "test_a"): message, ("new", "test_a"): message}
    code, page = change.run()
    found = rows(page)
    assert found[label] == [1, 0]
    # on the new code neither is a pass
    assert (code, found[NEW_NOT]) == (1, [1, 0])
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


def test_a_file_skipped_as_a_whole_is_named_and_not_red(change: Change) -> None:
    names = ["backend/tests/test_mac.py", "backend/tests/test_new.py"]
    change.commit({names[0]: py(a="1"), names[1]: py(b="1")})
    change.runs.skipped_files = {("old", "test_mac.py"), ("new", "test_mac.py")}
    change.runs.outcomes = {("old", "test_b"): FAIL}
    code, page = change.run()
    assert code == 0
    assert (rows(page)["New code: skipped"], rows(page)[NEW_PASSED]) == ([1, 0], [1, 0])
    assert f"- `{names[0]}`" in page.splitlines()


def test_the_tests_of_a_file_skipped_on_the_old_code_only_count_as_skipped_there(
    change: Change,
) -> None:
    change.commit({"backend/tests/test_new.py": py(a="1", b="1")})
    change.runs.skipped_files = {("old", "test_new.py")}
    code, page = change.run()
    assert code == 0
    found = rows(page)
    assert (found["Old code: skipped"], found[COULD_NOT]) == ([2, 0], [0, 0])
    assert found[NEW_PASSED] == [2, 0]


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


@pytest.mark.parametrize("path", ["backend/tests/test_new.py", "frontend/test/new_test.dart"])
@pytest.mark.parametrize(("side", "code"), [("old", 0), ("new", 1)])
def test_a_run_that_died_half_way_is_not_counted(
    change: Change, side: str, code: int, path: str
) -> None:
    change.commit({path: (py if path.endswith(".py") else dart)(a="1", b="1")})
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
    assert [c.side for c in change.runs.calls if "codegen" in c.argv] == ["old", "new"]
    assert [c.folder for c in change.runs.test_runs("new")] == ["backend", "frontend", "osml"]


def moved(page: str) -> list[str]:
    """The names the page lists as moved."""
    _, found, rest = page.partition("**Moved from another file without a change**")
    block = rest.split("\n\n")[1] if found else ""
    return [line[3:-1] for line in block.splitlines()]


@pytest.mark.parametrize(("path", "make"), [(SERVER_TESTS, py), (APP_TESTS, dart)])
def test_a_moved_file_lists_its_tests_as_moved_and_counts_only_the_others(
    change: Change, path: str, make: Callable[..., str]
) -> None:
    there = path.replace("rows", "moved/rows" if make is dart else "test_moved")
    # "other" has the code of the old "reworded", which has another code now
    change.commit({path: None, there: make(other="2", kept="1", reworded="5")})
    prefix = "test_" if make is py else ""
    change.runs.outcomes = {("new", f"{prefix}kept"): FAIL}
    code, page = change.run()
    name = f"{there}::{'test_' if make is py else 'rows '}kept"
    assert moved(page) == [name]
    assert rows(page)[PASSED] == [2, 0]
    # a moved test that does not pass is still red
    assert code == 1
    assert f"**Did not pass on the new code** (1)\n\n- `{name}`" in page
    assert page.count(name) == 2


def test_a_test_is_moved_only_from_a_place_that_no_longer_has_it_and_only_once(
    change: Change,
) -> None:
    other = "backend/tests/test_other.py"
    change.before = change.repo.commit({other: py(x="7")})
    change.commit(
        {
            SERVER_TESTS: py(),
            # an edited file takes one, a new file copies it a second time
            other: py(x="7", kept="1"),
            "backend/tests/test_split.py": py(reworded="2", x="7"),
            "backend/tests/test_twice.py": py(reworded="2"),
        }
    )
    page = change.run()[1]
    names = [f"{other}::test_kept", "backend/tests/test_split.py::test_reworded"]
    assert moved(page) == names
    # they pass on both sides, and are listed nowhere else
    assert [page.count(name) for name in names] == [1, 1]
    # x is still where it was, and one of the two new "reworded" is a copy
    assert rows(page)[NEW_PASSED] == [2, 0]


def test_reruns_of_one_side_stop_at_their_limit_and_the_page_says_how_many_are_left(
    change: Change,
) -> None:
    files = {f"frontend/test/{n}_test.dart": dart(**{n: "1"}) for n in "abcd"}
    names = list(files)
    change.commit(dict(files))
    change.runs.broken = {(side, Path(name).name) for side in ("old", "new") for name in names}
    change.runs.takes = 5 * 60
    code, page = change.run()
    assert code == 1
    for side in ("old", "new"):
        alone = [c.argv[-1] for c in change.runs.test_runs(side)][1:]
        assert alone == ["test/a_test.dart", "test/b_test.dart"]
        assert f"**{side.title()} code: not run alone**: 2 of the files that did not load" in page
    assert all(f"- `{name}`" in page for name in names)


def test_the_untouched_run_and_the_next_one_share_the_time_for_reruns(change: Change) -> None:
    names = [f"frontend/test/{n}_test.dart" for n in "abc"]
    change.before = change.repo.commit({name: dart(one="1") for name in names})
    change.commit({name: dart(one="2") for name in names})
    change.runs.broken = {("old", Path(name).name) for name in names}
    change.runs.takes = 5 * 60
    page = change.run()[1]
    # both runs of all three, and two alone
    assert len(change.runs.test_runs("old")) == 4
    assert "**Old code: not run alone**: 3 of the files that did not load" in page
    assert "New code: not run alone" not in page
    # a file that gave the untouched run nothing says nothing about what changed
    assert "not known whether they changed: 3 tests" in page
    assert rows(page)[NEW_PASSED] == [0, 0]


def table(path: str, row: int, **tests: str) -> str:
    """A test file with a table of cases beside its tests, none of which names the row."""
    if path.endswith(".py"):
        return f"ROWS = [{row}]\n\n\n{py(table='ROWS', **tests)}"
    return f"const ROWS = [{row}];\n{dart(table='ROWS', **tests)}"


@pytest.mark.parametrize("path", [SERVER_TESTS, APP_TESTS])
def test_a_test_with_the_same_text_is_changed_when_only_the_new_files_make_it_fail(
    change: Change, path: str
) -> None:
    prefix = "test_" if path == SERVER_TESTS else ""
    change.before = change.repo.commit({path: table(path, 1, kept="1", broken="2")})
    change.commit({path: table(path, 3, kept="1", broken="2")})
    change.runs.outcomes_with_text = {("old", f"{prefix}table", "ROWS = [3]"): FAIL}
    # it failed before the pull request too, so the new files did not change it
    change.runs.outcomes = {("old", f"{prefix}broken"): FAIL}
    code, page = change.run()
    assert code == 0
    found = rows(page)
    assert (found[FAILED], found[COULD_NOT], found[PASSED]) == ([0, 1], [0, 0], [0, 0])
    assert found[NEW_PASSED] == [0, 1]
    assert "kept" not in page


def test_a_changed_case_that_fails_on_the_new_code_is_red_and_one_that_cannot_run_is_not_changed(
    change: Change,
) -> None:
    change.before = change.repo.commit({SERVER_TESTS: table(SERVER_TESTS, 1, unbuilt="1")})
    change.commit({SERVER_TESTS: table(SERVER_TESTS, 3, unbuilt="1")})
    change.runs.outcomes_with_text = {
        ("old", "test_table", "ROWS = [3]"): FAIL,
        ("new", "test_table", "ROWS = [3]"): FAIL,
        # as every test of a file whose new helper needs the new code
        ("old", "test_unbuilt", "ROWS = [3]"): "NameError: name 'built' is not defined",
    }
    code, page = change.run()
    assert code == 1
    found = rows(page)
    assert (found[FAILED], found[COULD_NOT], found[NEW_NOT]) == ([0, 1], [0, 0], [0, 1])
    assert f"**Did not pass on the new code** (1)\n\n- `{SERVER_TESTS}::test_table`" in page


@pytest.mark.parametrize("path", [SERVER_TESTS, APP_TESTS])
def test_a_moved_test_whose_case_was_changed_is_changed_and_not_listed_as_moved(
    change: Change, path: str
) -> None:
    server = path == SERVER_TESTS
    there = path.replace("rows", "test_moved" if server else "moved/rows")
    change.before = change.repo.commit({path: table(path, 1, kept="1")})
    change.commit({path: None, there: table(path, 3, kept="1")})
    change.runs.outcomes_with_text = {
        ("old", "test_table" if server else "table", "ROWS = [3]"): FAIL
    }
    code, page = change.run()
    assert code == 0
    assert moved(page) == [f"{there}::{'test_' if server else 'rows '}kept"]
    assert (rows(page)[FAILED], rows(page)[NEW_PASSED]) == ([0, 1], [0, 1])


class Process:
    """Stands in for a started command, which runs until it is stopped when code is None."""

    pid = 4321

    def __init__(self, code: int | None) -> None:
        self.code = code

    def wait(self, timeout: float) -> int:
        if self.code is None:
            raise subprocess.TimeoutExpired("tool", timeout)
        return self.code

    def communicate(self, timeout: float) -> tuple[None, None]:
        return None, None


@pytest.mark.parametrize(("code", "stopped"), [(3, []), (None, [Process.pid])])
def test_a_command_is_kept_from_the_steps_files_and_stopped_at_the_time_limit(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, code: int | None, stopped: list[int]
) -> None:
    seen: dict[str, str] = {}
    signalled: list[int] = []

    def start(_argv: Sequence[str], *, env: dict[str, str], **_: object) -> Process:
        seen.update(env)
        return Process(code)

    fake = SimpleNamespace(
        Popen=start, DEVNULL=subprocess.DEVNULL, TimeoutExpired=subprocess.TimeoutExpired
    )
    monkeypatch.setattr(red_green, "subprocess", fake)
    monkeypatch.setattr("tools.check_session.os.killpg", lambda pid, _signum: signalled.append(pid))
    monkeypatch.setenv("GITHUB_STEP_SUMMARY", "page")
    monkeypatch.setenv("GITHUB_OUTPUT", "outputs")
    monkeypatch.setenv("KEPT", "1")
    assert red_green.run_command(["tool"], tmp_path) == code
    assert signalled == stopped
    assert seen["KEPT"] == "1"
    assert not {"GITHUB_STEP_SUMMARY", "GITHUB_OUTPUT"} & set(seen)

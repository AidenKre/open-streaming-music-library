"""tools/red_green.py: which commit is the code before a pull request, in small
repositories made here."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from tools.red_green import Pull, Start, find_start, main
from tools.tests.recorded_runs import RecordedRuns
from tools.tests.small_repository import SmallRepository


class Stack:
    """Three branches, each on the one before: the pull requests 11, 12 and 13."""

    def __init__(self, repo: SmallRepository) -> None:
        self.repo = repo
        self.bottom = repo.commit({"README": "scratch\n"})
        self.heads: dict[int, str] = {}
        for number, start in ((11, "main"), (12, "b11"), (13, "b12")):
            repo.branch(f"b{number}", start)
            repo.commit({f"early{number}": "x\n"})
            self.heads[number] = repo.commit({f"late{number}": "x\n"})

    def pull(self, number: int) -> Pull:
        return Pull(number, self.heads[number])

    def start(self, number: int, *numbers: int) -> Start:
        """Where pull request `number` starts while `numbers` are open."""
        pulls = [self.pull(n) for n in numbers]
        return find_start(self.repo.root, "main", self.heads[number], number, pulls)


@pytest.fixture
def stack(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Stack:
    return Stack(SmallRepository(tmp_path / "osml", monkeypatch))


@pytest.mark.parametrize("order", [(11, 12, 13), (13, 12, 11)])
def test_each_branch_of_a_stack_starts_at_the_one_directly_below(
    stack: Stack, order: tuple[int, ...]
) -> None:
    assert stack.start(11, *order) == Start((), stack.bottom, ())
    assert stack.start(12, *order) == Start((stack.pull(11),), stack.bottom, ())
    assert stack.start(13, *order) == Start((stack.pull(12),), stack.bottom, ())


@pytest.mark.parametrize("still_listed", [(), (11,)])
def test_a_merged_lowest_branch_leaves_the_next_one_at_the_merge_base(
    stack: Stack, still_listed: tuple[int, ...]
) -> None:
    stack.repo.switch("main")
    stack.repo.merge("b11")
    merged = stack.heads[11]
    assert stack.start(12, *still_listed, 12, 13) == Start((), merged, ())
    assert stack.start(13, *still_listed, 12, 13) == Start((stack.pull(12),), merged, ())


def test_a_newer_commit_below_moves_the_start_down_and_is_reported(stack: Stack) -> None:
    stack.repo.switch("b12")
    stack.heads[12] = stack.repo.commit({"newer": "x\n"})
    assert stack.start(13, 11, 12, 13) == Start((stack.pull(11),), stack.bottom, (12,))
    # the one above has commits that 12 does not have either, but it is not below
    assert stack.start(12, 11, 12, 13) == Start((stack.pull(11),), stack.bottom, ())


def test_a_branch_beside_that_shares_only_the_base_is_not_reported(stack: Stack) -> None:
    stack.repo.switch("main")
    main_now = stack.repo.commit({"later": "x\n"})
    stack.repo.branch("b10", "main")
    stack.heads[10] = stack.repo.commit({"beside": "x\n"})
    stack.repo.switch("b12")
    stack.heads[12] = stack.repo.merge("main")
    assert stack.start(12, 10, 11, 12) == Start((stack.pull(11),), main_now, ())


def test_two_pull_requests_at_the_same_commit_below_count_as_one(stack: Stack) -> None:
    stack.heads[9] = stack.heads[11]
    found = stack.start(12, 9, 11, 12)
    assert [p.sha for p in found.below] == [stack.heads[11]]


def test_an_open_pull_request_whose_commit_is_not_here_is_left_out(stack: Stack) -> None:
    stack.heads[5] = "5" * 40
    assert stack.start(12, 5, 11, 12) == Start((stack.pull(11),), stack.bottom, ())


def plan(stack: Stack, number: int, tmp_path: Path) -> tuple[dict[str, str], str]:
    """The outputs and the page of the plan command for one pull request."""
    pulls, output, page = tmp_path / "pulls", tmp_path / "output", tmp_path / "page"
    pulls.write_text("".join(f"{n} {sha}\n" for n, sha in stack.heads.items()))
    page.write_text("")
    argv = ["plan", "--base", "main", "--head", stack.heads[number], "--number", str(number)]
    argv += ["--pulls", str(pulls), "--output", str(output), "--page", str(page)]
    assert main(argv) == 0
    outputs = dict(line.split("=", 1) for line in output.read_text().splitlines())
    return outputs, page.read_text()


def test_the_plan_names_the_suites_whose_test_files_changed(stack: Stack, tmp_path: Path) -> None:
    stack.repo.switch("b12")
    stack.repo.commit({"backend/tests/test_below.py": "x\n"})
    stack.heads[12] = stack.repo.git("rev-parse", "HEAD")
    stack.repo.branch("b14", "b12")
    stack.heads[14] = stack.repo.commit(
        {"frontend/test/a_test.dart": "x\n", "backend/tests/rows.py": "x\n"}
    )
    outputs, page = plan(stack, 14, tmp_path)
    found = json.loads(outputs.pop("start"))
    assert outputs == {"run": "true", "server": "false", "app": "true", "tools": "false"}
    assert found["below"] == [[12, stack.heads[12]]]
    assert page == ""


def test_a_change_without_test_files_has_nothing_to_run(stack: Stack, tmp_path: Path) -> None:
    outputs, page = plan(stack, 12, tmp_path)
    assert outputs["run"] == "false"
    assert "No test file changed" in page


def two_below(stack: Stack, one: str, other: str) -> None:
    """Pull request 23 stands on both 21 and 22, which write `one` and `other`."""
    for number, text in ((21, one), (22, other)):
        stack.repo.branch(f"b{number}", "main")
        stack.heads[number] = stack.repo.commit({"shared": text, f"own{number}": "x\n"})
    stack.repo.branch("b23", "b21")
    stack.repo.git("merge", "-q", "--no-edit", "-X", "ours", "b22")
    stack.heads[23] = stack.repo.commit({"backend/tests/test_new.py": "x\n"})


def test_two_pull_requests_below_are_both_the_start(stack: Stack, tmp_path: Path) -> None:
    two_below(stack, "same\n", "same\n")
    assert set(stack.start(23, 11, 21, 22, 23).below) == {stack.pull(21), stack.pull(22)}
    assert plan(stack, 23, tmp_path)[0]["run"] == "true"


def test_two_below_that_do_not_merge_are_not_run_and_the_page_says_why(
    stack: Stack, tmp_path: Path
) -> None:
    two_below(stack, "one\n", "other\n")
    outputs, page = plan(stack, 23, tmp_path)
    assert outputs["run"] == "false"
    assert "Not run" in page
    assert "#21" in page
    assert "#22" in page


def newer_base(stack: Stack, main_files: dict[str, str]) -> None:
    """main gets these files, which pull request 12 merges and 11 does not."""
    stack.repo.switch("main")
    stack.repo.commit(main_files)
    stack.repo.switch("b12")
    stack.repo.git("merge", "-q", "--no-edit", "-X", "ours", "main")


def test_the_tests_of_a_newer_base_are_not_the_pull_requests_own(
    stack: Stack, tmp_path: Path
) -> None:
    newer_base(stack, {"frontend/test/main_test.dart": "x\n"})
    stack.heads[12] = stack.repo.commit({"backend/tests/test_own.py": "def test_a():\n    pass\n"})
    outputs, _ = plan(stack, 12, tmp_path)
    assert (outputs["server"], outputs["app"]) == ("true", "false")
    work, page = tmp_path / "work", tmp_path / "page"
    argv = ["run", "--base", "main", "--head", stack.heads[12], "--start", outputs["start"]]
    argv += ["--work", str(work), "--page", str(page)]
    assert main(argv, RecordedRuns(work).machine()) == 0
    assert (
        "the newest commit of #11, the pull request directly below, with the newer commits"
        " of `main` merged in"
    ) in page.read_text()
    assert (work / "before" / "frontend/test/main_test.dart").is_file()
    assert (work / "before" / "late11").is_file()


def test_a_newer_base_that_does_not_merge_with_the_one_below_is_not_run(
    stack: Stack, tmp_path: Path
) -> None:
    newer_base(stack, {"late11": "other\n"})
    stack.heads[12] = stack.repo.commit({"backend/tests/test_own.py": "x\n"})
    outputs, page = plan(stack, 12, tmp_path)
    assert outputs["run"] == "false"
    assert "Not run: #11, directly below, and the newer commits of `main` do not merge." in page

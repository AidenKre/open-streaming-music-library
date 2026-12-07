"""tools/check.py: `fast` and the record of the trees that passed."""

from __future__ import annotations

import pytest

from tools import check
from tools.tests.conftest import Checkout
from tools.tests.test_check_core import run

GUARD = "tools/floor_guard.py"
RUFF_CHECK = ["ruff", "check", "--output-format", "concise"]
DART_FORMAT = ["dart", "format", "--output=none", "--set-exit-if-changed"]
ANALYZE = ["dart", "analyze", "--fatal-infos"]


def commands(checkout: Checkout) -> list[list[str]]:
    """Each tool run, without the `uv run` and interpreter in front of it."""
    argvs = [c.argv for c in checkout.calls]
    return [argv[argv.index("--frozen") + 1 :] if argv[0] == "uv" else argv for argv in argvs]


def add_guard(checkout: Checkout) -> None:
    # not through write(): git does not report it, so it is not linted itself
    (checkout.repo / GUARD).write_text("")


def guard_runs(checkout: Checkout) -> list[list[str]]:
    return [c.argv[2:] for c in checkout.calls if c.argv[1:2] == [GUARD]]


def listing(checkout: Checkout, *lines: str) -> str:
    path = checkout.base / "list"
    path.write_text("".join(f"{line}\n" for line in lines))
    return str(path)


def test_nothing_is_enabled_so_fast_runs_nothing(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    add_guard(checkout)
    checkout.write("backend/app/models.py")
    checkout.write("frontend/lib/util.dart")
    assert run("fast", "--base", "HEAD") == check.OK
    assert (checkout.calls, capsys.readouterr().out) == ([], "")


def test_fast_runs_each_enabled_check_in_order(checkout: Checkout) -> None:
    checkout.enable("format", "lint", "types", "annotations")
    checkout.generated()
    checkout.write("backend/app/models.py")
    checkout.write("frontend/lib/util.dart")
    assert run("fast", "--base", "HEAD") == check.OK
    assert commands(checkout) == [
        ["ruff", "format", "--check", "app/models.py"],
        [*RUFF_CHECK, "app/models.py"],
        ["pyright", "app/models.py"],
        [*DART_FORMAT, "lib/util.dart"],
        [*ANALYZE, "lib/util.dart"],
    ]
    folders = [c.cwd.relative_to(checkout.repo).as_posix() for c in checkout.calls]
    assert folders == ["backend"] * 3 + ["frontend"] * 2


def test_tools_files_are_checked_in_full_whatever_is_enabled(checkout: Checkout) -> None:
    checkout.write("tools/helper.py")
    assert run("fast", "--base", "HEAD") == check.OK
    assert commands(checkout) == [
        ["ruff", "format", "--check", "tools/helper.py"],
        [*RUFF_CHECK, "tools/helper.py"],
        ["pyright", "-p", "tools/pyrightconfig.json", "tools/helper.py"],
    ]


@pytest.mark.parametrize(
    ("enabled", "expected"),
    [
        ("format", [["ruff", "format", "--check", "app/models.py"], [*DART_FORMAT, "lib/a.dart"]]),
        (
            "lint",
            [[*RUFF_CHECK, "--extend-ignore", "ANN", "app/models.py"], [*ANALYZE, "lib/a.dart"]],
        ),
        ("types", [["pyright", "app/models.py"]]),
    ],
)
def test_each_name_switches_on_its_own_tools(
    checkout: Checkout, enabled: str, expected: list[list[str]]
) -> None:
    checkout.enable(enabled)
    checkout.generated()
    checkout.write("backend/app/models.py")
    checkout.write("frontend/lib/a.dart")
    run("fast", "--base", "HEAD")
    assert commands(checkout) == expected


def test_every_failing_check_is_reported(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    checkout.enable("format", "types")
    checkout.write("backend/app/models.py")
    checkout.rules(
        {"when": "ruff format", "exit": 1, "say": "Would reformat\n"},
        {"when": "pyright", "exit": 1, "say": "1 error\n"},
    )
    assert run("fast", "--base", "HEAD") == check.PROBLEMS
    assert capsys.readouterr().out == (
        "check: ruff format --check failed:\nWould reformat\ncheck: pyright failed:\n1 error\n"
    )


def test_fast_staged_takes_the_staged_files(checkout: Checkout) -> None:
    checkout.enable("format")
    checkout.stage("backend/app/models.py")
    checkout.write("backend/app/other.py")
    assert run("fast", "--staged") == check.OK
    assert commands(checkout) == [["ruff", "format", "--check", "app/models.py"]]


def test_files_from_is_one_path_a_line_without_vanished_or_outside_ones(
    checkout: Checkout,
) -> None:
    checkout.enable("format")
    spaced = checkout.write("backend/app/with space.py")
    outside = checkout.base / "elsewhere.py"
    outside.write_text("x = 1\n")
    lines = [str(spaced), "backend/app/gone.py", "", str(outside), str(spaced)]
    assert run("fast", "--files-from", listing(checkout, *lines, "backend/app/models.py")) == 0
    assert commands(checkout) == [
        ["ruff", "format", "--check", "app/with space.py", "app/models.py"]
    ]


def test_a_list_that_cannot_be_read_is_a_usage_error(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    assert run("fast", "--files-from", str(checkout.base / "no-list")) == check.USAGE
    assert capsys.readouterr().out.startswith("check: cannot read ")


# --- floor guard --------------------------------------------------------------------


@pytest.mark.parametrize(("enabled", "there"), [((), True), (("floor-guard",), False)])
def test_the_floor_guard_needs_to_be_enabled_and_to_exist(
    checkout: Checkout, enabled: tuple[str, ...], there: bool
) -> None:
    checkout.enable(*enabled)
    if there:
        add_guard(checkout)
    assert run("fast", "--base", "HEAD") == check.OK
    assert checkout.calls == []


def test_the_floor_guard_reads_the_whole_diff_from_the_base(
    checkout: Checkout, monkeypatch: pytest.MonkeyPatch
) -> None:
    checkout.enable("floor-guard")
    add_guard(checkout)
    # it keeps git's hook variables, to read the same index as the commit
    monkeypatch.setenv("GIT_INDEX_FILE", str(checkout.repo / ".git" / "index"))
    assert run("fast", "--base", "main") == check.OK
    assert guard_runs(checkout) == [["--base", "main"]]
    assert checkout.calls[0].git == ["GIT_INDEX_FILE"]


def test_the_floor_guard_is_given_a_subset_and_the_merge_base(checkout: Checkout) -> None:
    checkout.enable("floor-guard")
    add_guard(checkout)
    checkout.stage("backend/app/models.py")
    run("fast", "--staged")
    run("fast", "--files-from", listing(checkout, "backend/app/other.py"))
    assert [argv[:3] for argv in guard_runs(checkout)] == [
        ["--base", "HEAD-and-main", "--files-from"]
    ] * 2
    assert checkout.listings == ["backend/app/models.py\n", "backend/app/other.py\n"]


def test_a_merge_being_committed_is_measured_from_the_merged_branch(checkout: Checkout) -> None:
    checkout.enable("floor-guard")
    add_guard(checkout)
    (checkout.repo / ".git" / "MERGE_HEAD").write_text("abc\n")
    run("fast", "--staged")
    assert guard_runs(checkout)[0][:2] == ["--base", "MERGE_HEAD-and-main"]


def test_what_the_floor_guard_says_is_shown_pass_or_fail(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    checkout.enable("floor-guard")
    add_guard(checkout)
    checkout.rules({"when": GUARD, "say": "note: a bar file changed\n"})
    assert run("fast", "--base", "HEAD") == check.OK
    assert capsys.readouterr().out == "note: a bar file changed\n"
    checkout.write("README.md")
    checkout.rules({"when": GUARD, "exit": 2, "say": "noqa without a reason\n"})
    assert run("fast", "--base", "HEAD") == check.PROBLEMS
    assert capsys.readouterr().out == "check: floor guard failed:\nnoqa without a reason\n"


# --- passed trees -------------------------------------------------------------------


def runs(checkout: Checkout, *args: str) -> int:
    """How many tools a run of check.py started."""
    before = len(checkout.calls)
    run(*args)
    return len(checkout.calls) - before


def test_a_tree_that_passed_is_not_checked_again(checkout: Checkout) -> None:
    checkout.enable("format")
    checkout.write("backend/app/models.py")
    one = ("fast", "--files-from", listing(checkout, "backend/app/models.py"))
    assert runs(checkout, *one) == 1
    assert runs(checkout, *one) == 0
    listing(checkout, "backend/app/other.py")
    assert runs(checkout, *one) == 1
    listing(checkout, "backend/app/models.py", "backend/app/other.py")
    assert runs(checkout, *one) == 0
    checkout.write("backend/app/models.py", "changed again\n")
    assert runs(checkout, *one) == 1


def test_a_change_with_no_file_left_to_check_still_runs(checkout: Checkout) -> None:
    checkout.enable("floor-guard")
    add_guard(checkout)
    assert runs(checkout, "fast", "--base", "HEAD") == 1
    assert runs(checkout, "fast", "--base", "HEAD") == 0
    (checkout.repo / "backend/app/other.py").unlink()
    assert runs(checkout, "fast", "--base", "HEAD") == 1


@pytest.mark.parametrize("fault", ["fails", "missing tool", "out of time"])
def test_only_a_clean_run_is_recorded(
    checkout: Checkout, monkeypatch: pytest.MonkeyPatch, fault: str
) -> None:
    checkout.enable("format")
    checkout.write("backend/app/models.py")
    if fault == "fails":
        checkout.rules({"when": "ruff", "exit": 1})
    elif fault == "missing tool":
        checkout.absent.add("uv")
    else:
        checkout.rules({"when": "ruff", "hang": True})
        monkeypatch.setenv("OSML_RUN_DEADLINE", str(checkout.now + 60))
    assert run("fast", "--base", "HEAD") != check.OK
    assert not (checkout.repo / ".git/osml-fast-passed").exists()


def test_the_tree_is_hashed_on_a_copy_of_the_index(checkout: Checkout) -> None:
    run("fast", "--base", "HEAD")
    ((copy, held),) = checkout.hashed_with
    assert held == "index\n"
    assert copy.parent != checkout.repo / ".git"
    assert not copy.exists()

"""tools/check.py: the command line, `enabled`, `file`, `fix` and how a run ends."""

from __future__ import annotations

import signal

import pytest

from tools import check
from tools.tests.conftest import Checkout

FIX = ["ruff", "check", "--fix", "--unfixable", "F401"]
CONCISE = ["ruff", "check", "--output-format", "concise", "--ignore", "F401,RUF100"]
NO_ANN = ["--extend-ignore", "ANN"]


def run(*args: str) -> int:
    try:
        return check.main(list(args))
    except SystemExit as stopped:
        return int(str(stopped.code))


# --- command line and ENABLED -------------------------------------------------------


def test_nothing_is_enabled_so_nothing_runs(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    checkout.write("backend/app/models.py")
    checkout.write("frontend/lib/util.dart")
    assert run("file", "backend/app/models.py") == check.OK
    assert run("file", "frontend/lib/util.dart") == check.OK
    assert run("fix", "--base", "HEAD") == check.OK
    assert (checkout.calls, capsys.readouterr().out) == ([], "")


def test_enabled_answers_with_its_exit_status(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    assert run("enabled", "lint") == 1
    assert capsys.readouterr().out == "check: lint is not enforced yet, skipped\n"
    checkout.enable("lint")
    assert run("enabled", "lint") == check.OK
    assert capsys.readouterr().out == ""


@pytest.mark.parametrize(
    "args", [(), ("lint",), ("fix",), ("fix", "--staged", "--base", "x"), ("enabled", "nonsense")]
)
def test_a_bad_command_line_exits_64(checkout: Checkout, args: tuple[str, ...]) -> None:
    assert run(*args) == check.USAGE


def test_an_unknown_name_in_enabled_is_refused(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    checkout.enable("lints")
    assert run("fix", "--staged") == check.USAGE
    assert "lints" in capsys.readouterr().err


# --- file ---------------------------------------------------------------------------


def test_file_formats_the_one_file_from_backend(checkout: Checkout) -> None:
    checkout.enable("format")
    assert run("file", str(checkout.repo / "backend/app/models.py")) == check.OK
    (call,) = checkout.calls
    assert call.argv == ["uv", "run", "--frozen", "ruff", "format", "app/models.py"]
    assert call.cwd == checkout.repo / "backend"


def test_file_leaves_unused_imports_alone(checkout: Checkout) -> None:
    checkout.enable("format", "lint")
    assert run("file", "backend/app/models.py") == check.OK
    assert checkout.argvs("ruff") == [
        ["ruff", "format", "app/models.py"],
        [*FIX, *NO_ANN, "app/models.py"],
        [*CONCISE, *NO_ANN, "app/models.py"],
    ]


@pytest.mark.parametrize(
    ("enabled", "rules"),
    [(("lint", "annotations"), []), (("annotations",), ["--select", "ANN"])],
)
def test_annotations_decide_whether_ruff_checks_ann(
    checkout: Checkout, enabled: tuple[str, ...], rules: list[str]
) -> None:
    checkout.enable(*enabled)
    run("file", "backend/app/models.py")
    assert checkout.argvs("ruff")[-1] == [*CONCISE, *rules, "app/models.py"]


def test_problems_are_cut_at_30_lines_and_exit_2(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    checkout.enable("lint")
    found = [f"app/models.py:{i}:1: E1 problem" for i in range(50)]
    checkout.rules(
        {"when": "--fix", "exit": 1, "say": "left for the check\n"},
        {"when": "concise", "exit": 1, "say": "\n".join(found)},
    )
    assert run("file", "backend/app/models.py") == check.PROBLEMS
    assert capsys.readouterr().out.splitlines() == [
        "check: ruff check failed:",
        *found[:30],
        "... 20 more lines",
    ]


def test_file_formats_dart_with_format_on(checkout: Checkout) -> None:
    checkout.enable("format", "lint")
    assert run("file", "frontend/lib/util.dart") == check.OK
    (call,) = checkout.calls
    assert call.argv == ["dart", "format", "lib/util.dart"]
    assert call.cwd == checkout.repo / "frontend"


def test_file_skips_generated_missing_and_outside_files(checkout: Checkout) -> None:
    checkout.enable("format", "lint")
    checkout.write("frontend/lib/database.g.dart")
    outside = checkout.base / "elsewhere.py"
    outside.write_text("x = 1\n")
    for path in ("frontend/lib/database.g.dart", "backend/app/gone.py", str(outside)):
        assert run("file", path) == check.OK
    assert checkout.calls == []


def test_tools_files_are_checked_from_the_root_whatever_is_enabled(checkout: Checkout) -> None:
    assert run("file", "tools/helper.py") == check.OK
    assert checkout.argvs("ruff") == [
        ["ruff", "format", "tools/helper.py"],
        [*FIX, "tools/helper.py"],
        [*CONCISE, "tools/helper.py"],
    ]
    first = checkout.calls[0]
    assert first.argv[:5] == ["uv", "run", "--project", "backend", "--frozen"]
    assert first.cwd == checkout.repo


# --- fix ----------------------------------------------------------------------------


def test_fix_takes_changed_and_untracked_files_that_still_exist(checkout: Checkout) -> None:
    checkout.enable("format", "lint")
    checkout.generated()
    checkout.write("backend/app/models.py")
    checkout.write("frontend/lib/util.dart")
    checkout.diff.append("backend/app/gone.py")
    checkout.write("backend/app/new file.py")
    checkout.untracked = ["backend/app/new file.py", "backend/app/models.py"]
    assert run("fix", "--base", "main") == check.OK
    paths = ["app/models.py", "app/new file.py"]
    assert checkout.argvs("ruff") == [["ruff", "format", *paths], [*FIX, *NO_ANN, *paths]]
    assert checkout.argvs("dart") == [
        ["dart", "fix", "--apply", "lib/util.dart"],
        ["dart", "format", "lib/util.dart"],
    ]


def test_format_only_runs_just_the_formatters_even_before_they_are_on(
    checkout: Checkout,
) -> None:
    for name in ("backend/app/models.py", "frontend/lib/util.dart", "tools/helper.py"):
        checkout.write(name)
    for enabled in ((), ("format", "lint")):
        checkout.calls.clear()
        checkout.enable(*enabled)
        assert run("fix", "--base", "HEAD", "--format-only") == check.OK
        assert checkout.argvs("ruff") == [
            ["ruff", "format", "app/models.py"],
            ["ruff", "format", "tools/helper.py"],
        ]
        assert checkout.argvs("dart") == [["dart", "format", "lib/util.dart"]]


def test_fix_never_lets_ruff_remove_an_unused_import(checkout: Checkout) -> None:
    checkout.write("tools/helper.py")
    run("fix", "--base", "HEAD")
    assert checkout.argvs("ruff")[-1] == [*FIX, "tools/helper.py"]


def test_fix_staged_stages_what_it_rewrote(checkout: Checkout) -> None:
    checkout.enable("format")
    checkout.stage("backend/app/models.py")
    checkout.rules({"when": "ruff format", "rewrite": "# formatted\n"})
    assert run("fix", "--staged") == check.OK
    assert checkout.index["backend/app/models.py"] == "x=1\n# formatted\n"


def test_fix_staged_refuses_a_partly_staged_file(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    checkout.enable("format")
    checkout.stage("backend/app/models.py")
    checkout.write("backend/app/models.py", "x=1\ny=2\n")
    checkout.unstaged = ["backend/app/models.py"]
    assert run("fix", "--staged") == check.PROBLEMS
    assert "backend/app/models.py is only partly staged" in capsys.readouterr().out
    assert checkout.calls == []
    assert checkout.index["backend/app/models.py"] == "x=1\n"


def test_a_partly_staged_file_fix_would_not_rewrite_is_no_problem(checkout: Checkout) -> None:
    for name in ("backend/app/models.py", "README.md"):
        checkout.stage(name, "one\n")
        checkout.write(name, "one\ntwo\n")
        checkout.unstaged.append(name)
    assert run("fix", "--staged") == check.OK


@pytest.mark.parametrize(
    ("index", "kept"), [("index", True), ("index.lock", True), ("next-index-1.lock", False)]
)
def test_fix_staged_never_stages_into_a_temporary_index(
    checkout: Checkout,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
    index: str,
    kept: bool,
) -> None:
    checkout.enable("format")
    checkout.stage("backend/app/models.py")
    checkout.rules({"when": "ruff format", "rewrite": "# formatted\n"})
    monkeypatch.setenv("GIT_INDEX_FILE", str(checkout.repo / ".git" / index))
    assert run("fix", "--staged") == (check.OK if kept else check.PROBLEMS)
    staged = checkout.index["backend/app/models.py"]
    assert staged == ("x=1\n# formatted\n" if kept else "x=1\n")
    assert ("without file names" in capsys.readouterr().out) is not kept


def test_an_unknown_base_is_reported(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    assert run("fix", "--base", "nowhere") == check.PROBLEMS
    assert capsys.readouterr().out.startswith("check: git diff")


# --- how a run ends -----------------------------------------------------------------


def test_tools_get_their_own_process_group_and_no_git_hook_variables(
    checkout: Checkout, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("GIT_DIR", str(checkout.repo / ".git"))
    monkeypatch.setenv("GIT_WORK_TREE", str(checkout.repo))
    monkeypatch.setenv("GIT_INDEX_FILE", str(checkout.repo / ".git" / "index"))
    assert run("file", "tools/helper.py") == check.OK
    assert [(c.git, c.own_group) for c in checkout.calls] == [([], True)] * 3


@pytest.mark.parametrize(
    ("tool", "name"), [("uv", "backend/app/models.py"), ("dart", "frontend/lib/util.dart")]
)
def test_a_missing_tool_exits_69(
    checkout: Checkout, capsys: pytest.CaptureFixture[str], tool: str, name: str
) -> None:
    checkout.enable("format")
    checkout.absent.add(tool)
    assert run("file", name) == check.MISSING
    assert capsys.readouterr().out == f"check: missing tool: {tool}\n"


def test_a_tool_uv_cannot_start_is_a_missing_tool(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    said = "error: Failed to spawn: `ruff`\n  Caused by: No such file or directory\n"
    checkout.rules({"when": "ruff", "exit": 2, "say": said})
    assert run("file", "tools/helper.py") == check.MISSING
    assert capsys.readouterr().out == "check: missing tool: ruff\n"


def test_a_missing_tool_does_not_hide_real_problems(
    checkout: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    checkout.absent.add("dart")
    checkout.write("tools/helper.py")
    checkout.write("frontend/lib/util.dart")
    checkout.rules({"when": "ruff format", "exit": 2, "say": "invalid syntax\n"})
    assert run("fix", "--base", "HEAD", "--format-only") == check.PROBLEMS
    out = capsys.readouterr().out
    assert "check: ruff format failed:\ninvalid syntax\n" in out
    assert "check: dart is not installed" in out


def test_a_deadline_already_past_runs_nothing(
    checkout: Checkout, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("OSML_RUN_DEADLINE", str(checkout.now - 1))
    assert run("file", "tools/helper.py") == check.OUT_OF_TIME
    assert capsys.readouterr().out == "check: out of time\n"
    assert checkout.calls == []


def test_a_deadline_that_is_not_a_number_is_a_usage_error(
    checkout: Checkout, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("OSML_RUN_DEADLINE", "soon")
    assert run("file", "tools/helper.py") == check.USAGE


def test_the_deadline_stops_the_tool_and_keeps_what_was_rewritten(
    checkout: Checkout, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    checkout.stage("tools/helper.py")
    checkout.rules(
        {"when": "ruff format", "rewrite": "# formatted\n"},
        {"when": "--fix", "hang": True},
    )
    monkeypatch.setenv("OSML_RUN_DEADLINE", str(checkout.now + 60))
    assert run("fix", "--staged") == check.OUT_OF_TIME
    assert capsys.readouterr().out == "check: out of time\n"
    stopped = checkout.tools[-1]
    assert checkout.kills == [(stopped.pid, signal.SIGTERM)]
    assert stopped.waits == [60, 2.0]
    assert checkout.index["tools/helper.py"] == "x=1\n# formatted\n"


def test_a_deadline_after_a_problem_still_sends_the_problem_back(
    checkout: Checkout, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    checkout.rules(
        {"when": "ruff format", "exit": 2, "say": "invalid syntax\n"},
        {"when": "--fix", "hang": True},
    )
    monkeypatch.setenv("OSML_RUN_DEADLINE", str(checkout.now + 60))
    assert run("file", "tools/helper.py") == check.PROBLEMS
    out = capsys.readouterr().out
    assert "invalid syntax" in out
    assert out.endswith("check: the remaining checks did not run (out of time)\n")


def test_a_tool_that_ignores_sigterm_is_killed(
    checkout: Checkout, monkeypatch: pytest.MonkeyPatch
) -> None:
    checkout.rules({"when": "ruff format", "hang": True, "ignore_term": True})
    monkeypatch.setenv("OSML_RUN_DEADLINE", str(checkout.now + 60))
    assert run("file", "tools/helper.py") == check.OUT_OF_TIME
    pid = checkout.tools[0].pid
    assert checkout.kills == [(pid, signal.SIGTERM), (pid, signal.SIGKILL)]


def test_stopping_check_py_stops_the_tool_it_runs(checkout: Checkout) -> None:
    checkout.rules({"when": "ruff format", "signalled": signal.SIGTERM})
    assert run("file", "tools/helper.py") == 128 + signal.SIGTERM
    assert checkout.kills[0] == (checkout.tools[0].pid, signal.SIGTERM)
    assert (len(checkout.calls), check._children) == (1, [])

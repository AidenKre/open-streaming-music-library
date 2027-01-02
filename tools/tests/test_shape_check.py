"""tools/shape_check.py with ruff, git and dart_code_linter faked, and how
tools/check.py calls it."""

from __future__ import annotations

import json
import subprocess
from collections.abc import Sequence
from pathlib import Path
from types import SimpleNamespace

import pytest

from tools import check, shape_check
from tools.tests.conftest import Checkout
from tools.tests.test_check_core import run


class Tree:
    """A scratch repository; ruff and dart_code_linter say what the test gives them."""

    def __init__(self, root: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.root = root.resolve()
        self.ruff: list[dict] = []
        self.dart: dict[str, dict] = {}
        self.dart_exit = 0
        # the files as they were at the merge base, and what `git merge-base` answers
        self.at_base: dict[str, str] = {}
        self.base_exit = 0
        self.calls: list[list[str]] = []
        (self.root / "tools").mkdir()
        monkeypatch.setattr(
            shape_check,
            "subprocess",
            SimpleNamespace(run=self._run, CompletedProcess=subprocess.CompletedProcess),
        )

    def write(self, path: str, text: str = "") -> str:
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)
        return path

    def dart_file(
        self, path: str, text: str = "", functions: dict[str, dict[str, int]] | None = None
    ) -> str:
        """A Dart file and the metrics reported for each of its functions."""
        name = path[len("frontend/") :]
        self.dart[name] = {
            "path": name,
            "functions": {
                function: {
                    "codeSpan": {"start": {"line": 3}},
                    "metrics": [{"metricsId": k, "value": v} for k, v in metrics.items()],
                }
                for function, metrics in (functions or {}).items()
            },
        }
        return self.write(path, text)

    def finding(self, path: str, row: int, code: str, value: int, limit: int) -> None:
        self.ruff.append(
            {
                "filename": str(self.root / path),
                "code": code,
                "location": {"row": row},
                "message": f"Too much ({value} > {limit})",
            }
        )

    def baseline(self, entries: shape_check.Baseline) -> None:
        self.write(shape_check.BASELINE, json.dumps(entries))

    def check(self, *args: str) -> int:
        return shape_check.main(list(args), self.root)

    def _run(self, argv: list[str], cwd: Path, **_: object) -> SimpleNamespace:
        self.calls.append(argv)
        code, out = 0, ""
        if argv[:2] == ["git", "merge-base"]:
            code, out = self.base_exit, "fork\n"
        elif argv[:2] == ["git", "show"]:
            fork, path = argv[2].split(":", 1)
            assert fork == "fork"
            code, out = (0, self.at_base[path]) if path in self.at_base else (128, "")
        elif argv[0] == "git":
            names = (p.relative_to(self.root).as_posix() for p in self.root.rglob("*"))
            out = "".join(f"{name}\0" for name in names)
        elif argv[0] == "dart":
            assert cwd == self.root / "frontend"
            code = self.dart_exit
            targets = argv[6:]
            found = [
                record
                for name, record in self.dart.items()
                if any(name == t or name.startswith(f"{t}/") for t in targets)
            ]
            option = next(a for a in argv if a.startswith("--json-path="))
            if found and not code:
                Path(option.split("=", 1)[1]).write_text(json.dumps({"records": found}))
        else:
            given = argv[argv.index("--") + 1 :]
            items = [
                item
                for item in self.ruff
                if Path(item["filename"]).relative_to(self.root).as_posix() in given
            ]
            code, out = int(bool(items)), json.dumps(items)
        return SimpleNamespace(returncode=code, stdout=out, stderr="")


@pytest.fixture
def tree(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Tree:
    return Tree(tmp_path, monkeypatch)


def long_function(name: str, lines: int, indent: str = "") -> str:
    return f"{indent}def {name}():\n" + f"{indent}    pass\n" * (lines - 1)


def written(tree: Tree) -> shape_check.Baseline:
    assert tree.check("--write-baseline") == shape_check.OK
    return json.loads((tree.root / shape_check.BASELINE).read_text())


# --- Python -------------------------------------------------------------------------


def test_function_and_file_lengths_have_looser_limits_in_tests(tree: Tree) -> None:
    tree.write("backend/app/a.py", long_function("fits", 80) + long_function("long", 81))
    tree.write("backend/tests/test_a.py", long_function("fits", 120) + long_function("long", 121))
    tree.write("backend/app/big.py", "x = 1\n" * 801)
    tree.write("backend/tests/test_big.py", "x = 1\n" * 1500)
    assert written(tree) == {
        "backend/app/a.py": {"long": {"function-lines": 81}},
        "backend/app/big.py": {"<file>": {"file-lines": 801}},
        "backend/tests/test_a.py": {"long": {"function-lines": 121}},
    }


def test_a_function_is_named_with_what_encloses_it(tree: Tree) -> None:
    source = "class A:\n    async def b(self):\n        def c():\n            pass\n"
    tree.write("backend/app/a.py", source + "if 1:\n    x = 1\n")
    tree.finding("backend/app/a.py", 2, "C901", 16, 15)
    tree.finding("backend/app/a.py", 4, "PLR1702", 6, 5)
    tree.finding("backend/app/a.py", 6, "PLR1702", 7, 5)
    assert written(tree)["backend/app/a.py"] == {
        "A.b": {"C901": 16},
        "A.b.c": {"PLR1702": 6},
        "<module>": {"PLR1702": 7},
    }


def test_same_named_functions_share_the_largest_value(tree: Tree) -> None:
    tree.write("backend/app/a.py", long_function("f", 90) + long_function("f", 85))
    assert written(tree) == {"backend/app/a.py": {"f": {"function-lines": 90}}}


@pytest.mark.parametrize(
    ("code", "value", "in_app", "in_tests"),
    [
        ("PLR0915", 100, True, False),
        ("PLR0915", 101, True, True),
        ("PLR0913", 20, True, False),
        ("C901", 16, True, True),
    ],
)
def test_ruff_findings_in_tests(
    tree: Tree, code: str, value: int, in_app: bool, in_tests: bool
) -> None:
    for path in ("backend/app/a.py", "backend/tests/test_a.py"):
        tree.write(path, "def f():\n    pass\n")
        tree.finding(path, 1, code, value, 7)
    found = written(tree)
    assert ("backend/app/a.py" in found) == in_app
    assert ("backend/tests/test_a.py" in found) == in_tests


def test_ruff_gets_the_shape_settings_and_no_noqa(tree: Tree) -> None:
    path = tree.write("backend/app/a.py")
    tree.write("frontend/b.py", "x = 1\n" * 900)
    assert tree.check(path, "frontend/b.py", "backend/app/gone.py") == shape_check.OK
    (argv,) = tree.calls
    assert argv[1:5] == ["-m", "ruff", "check", "--config"]
    assert argv[5] == shape_check.RUFF_CONFIG
    assert "--ignore-noqa" in argv
    assert argv[argv.index("--") + 1 :] == [path]


def test_paths_outside_the_server_and_the_app_run_nothing(tree: Tree) -> None:
    assert tree.check(tree.write("README.md")) == shape_check.OK
    assert tree.calls == []


def test_a_file_that_does_not_parse_fails(tree: Tree, capsys: pytest.CaptureFixture[str]) -> None:
    tree.write("backend/app/a.py", "def (:\n")
    assert tree.check() == shape_check.PROBLEMS
    assert capsys.readouterr().out == "backend/app/a.py:1: does not parse\n"


# --- tools/, the fixture scripts and SQL --------------------------------------------


def test_tools_and_fixture_scripts_are_measured(tree: Tree) -> None:
    script = "frontend/test/fixtures/make.py"
    tree.write("tools/a.py", long_function("fits", 80) + long_function("long", 81))
    tree.write("tools/tests/test_a.py", long_function("fits", 120) + long_function("long", 121))
    tree.write(script, long_function("fits", 120) + long_function("long", 121))
    tree.finding("tools/a.py", 1, "C901", 16, 15)
    assert written(tree) == {
        script: {"long": {"function-lines": 121}},
        "tools/a.py": {"fits": {"C901": 16}, "long": {"function-lines": 81}},
        "tools/tests/test_a.py": {"long": {"function-lines": 121}},
    }


def test_sql_files_are_held_for_their_length_only(tree: Tree) -> None:
    tree.write("backend/app/init.sql", "x\n" * 801)
    tree.write("backend/tests/fixtures/old.sql", "x\n" * 1500)
    tree.write("new/def.sql", "def (:\n")
    assert written(tree) == {"backend/app/init.sql": {"<file>": {"file-lines": 801}}}
    assert [argv[0] for argv in tree.calls] == ["git"]


# --- the split rule -----------------------------------------------------------------


def source(code: int, comments: int = 0, value: int = 1) -> str:
    return f"x = {value}\n" * code + "# note\n" * comments


@pytest.mark.parametrize(
    ("path", "before", "after", "code"),
    [
        pytest.param("tools/a.py", source(900), source(900, value=2), 0, id="changed lines only"),
        pytest.param("tools/a.py", source(900), source(899), 0, id="code removed"),
        pytest.param("tools/a.py", source(900), source(900, 40) + "\n" * 9, 0, id="comments added"),
        pytest.param("tools/a.py", source(899, 1), source(900), 2, id="a comment traded for code"),
        pytest.param("tools/a.py", source(900), source(901), 2, id="code added"),
        pytest.param("tools/a.py", None, source(900), 2, id="not at the base"),
        pytest.param("tools/a.py", source(700, 200), source(800), 0, id="ends under the limit"),
        pytest.param("tools/tests/test_a.py", source(1500, 1), source(1501), 2, id="tools test"),
        pytest.param("tools/tests/test_a.py", source(1400), source(1500), 0, id="under test limit"),
        pytest.param("backend/app/a.py", source(899), source(900), 0, id="outside tools"),
    ],
)
def test_an_over_limit_tools_file_must_be_split_to_be_added_to(
    tree: Tree, path: str, before: str | None, after: str, code: int
) -> None:
    tree.write(path, after)
    tree.baseline({path: {"<file>": {"file-lines": len(after.splitlines())}}})
    if before is not None:
        tree.at_base[path] = before
    assert tree.check("--base", "main", path) == code
    (asked,) = [argv for argv in tree.calls if argv[:2] == ["git", "merge-base"]]
    assert asked[2:] == ["main", "HEAD"]


def test_the_split_rule_says_what_to_do_and_needs_a_base(
    tree: Tree, capsys: pytest.CaptureFixture[str]
) -> None:
    path = tree.write("tools/a.py", source(900))
    tree.baseline({path: {"<file>": {"file-lines": 950}}})
    tree.at_base[path] = source(897, 3)
    assert tree.check(path) == shape_check.OK
    assert tree.check("--base", "main", path) == shape_check.PROBLEMS
    assert capsys.readouterr().out == (
        "tools/a.py:1: <file>: file-lines is 900, limit 800, baseline 950; "
        "this change adds code to it, so split it\n"
    )


def test_a_base_git_cannot_diff_fails(tree: Tree) -> None:
    path = tree.write("tools/a.py")
    tree.base_exit = 128
    assert tree.check("--base", "nowhere", path) == shape_check.PROBLEMS


# --- Dart ---------------------------------------------------------------------------


def test_dart_limits_in_the_app_and_in_tests(tree: Tree) -> None:
    over = {
        "cyclomatic-complexity": 16,
        "number-of-parameters": 8,
        "maximum-nesting-level": 6,
        "source-lines-of-code": 81,
        "halstead-volume": 9000,
    }
    at = {
        "cyclomatic-complexity": 15,
        "number-of-parameters": 7,
        "maximum-nesting-level": 5,
        "source-lines-of-code": 80,
    }
    tree.dart_file("frontend/lib/a.dart", functions={"A.over": over, "A.at": at})
    tree.dart_file("frontend/test/a_test.dart", functions={"helper": over})
    tree.dart_file("frontend/lib/long.dart", "x\n" * 801)
    del over["halstead-volume"]
    assert written(tree) == {
        "frontend/lib/a.dart": {"A.over": over},
        "frontend/lib/long.dart": {"<file>": {"file-lines": 801}},
        "frontend/test/a_test.dart": {
            "helper": {"cyclomatic-complexity": 16, "maximum-nesting-level": 6}
        },
    }


def test_functions_of_screen_code_have_60_lines(tree: Tree) -> None:
    at = {"cyclomatic-complexity": 15, "number-of-parameters": 7, "source-lines-of-code": 60}
    over = {**at, "source-lines-of-code": 61}
    screen_code = [
        "frontend/lib/features/album/view/page.dart",
        "frontend/lib/ui/design/box.dart",
        "frontend/lib/ui/common/row.dart",
    ]
    others = [
        "frontend/lib/features.dart",
        "frontend/lib/services/features/a.dart",
        "frontend/lib/ui/design_page.dart",
        "frontend/lib/ui/shell/app.dart",
        "frontend/test/features/album/page_test.dart",
    ]
    for path in screen_code + others:
        tree.dart_file(path, functions={"at": at, "over": over})
    assert written(tree) == {path: {"over": {"source-lines-of-code": 61}} for path in screen_code}


def test_a_test_files_main_is_held_for_nesting_only(tree: Tree) -> None:
    over = {
        "cyclomatic-complexity": 40,
        "maximum-nesting-level": 6,
        "source-lines-of-code": 900,
    }
    tree.dart_file("frontend/test/a_test.dart", functions={"main": over})
    tree.dart_file("frontend/lib/main.dart", functions={"main": over})
    found = written(tree)
    assert found["frontend/test/a_test.dart"] == {"main": {"maximum-nesting-level": 6}}
    assert found["frontend/lib/main.dart"] == {"main": over}


def test_changed_files_are_named_and_a_full_run_names_folders(tree: Tree) -> None:
    tree.dart_file("frontend/lib/a.dart")
    path = tree.dart_file("frontend/lib/b.dart")
    tree.write("frontend/lib/b.g.dart")
    assert tree.check(path) == shape_check.OK
    assert tree.calls[-1][6:] == ["lib/b.dart"]
    assert tree.check() == shape_check.OK
    assert tree.calls[-1][6:] == ["lib"]


@pytest.mark.parametrize("exit_code", [0, 64])
def test_no_report_from_dart_is_a_failure(tree: Tree, exit_code: int) -> None:
    tree.write("frontend/lib/a.dart")
    tree.dart_exit = exit_code
    assert tree.check("frontend/lib/a.dart") == shape_check.PROBLEMS


def test_a_file_the_report_leaves_out_is_a_failure(
    tree: Tree, capsys: pytest.CaptureFixture[str]
) -> None:
    given = tree.dart_file("frontend/lib/a.dart")
    left_out = tree.write("frontend/lib/b.dart")
    assert tree.check(given, left_out) == shape_check.PROBLEMS
    assert capsys.readouterr().out == "dart_code_linter did not report frontend/lib/b.dart\n"


# --- baseline -----------------------------------------------------------------------


@pytest.mark.parametrize(
    ("recorded", "code", "ending"),
    [(None, 2, "limit 80\n"), (89, 2, "limit 80, baseline 89\n"), (90, 0, ""), (95, 0, "")],
)
def test_only_new_or_worse_functions_fail(
    tree: Tree,
    capsys: pytest.CaptureFixture[str],
    recorded: int | None,
    code: int,
    ending: str,
) -> None:
    path = tree.write("backend/app/a.py", long_function("f", 90))
    if recorded:
        tree.baseline({path: {"f": {"function-lines": recorded}}})
    assert tree.check(path) == code
    line = f"{path}:1: f: function-lines is 90, {ending}" if ending else ""
    assert capsys.readouterr().out == line


def test_a_baselined_function_may_move_within_its_file(tree: Tree) -> None:
    path = tree.write("backend/app/a.py", "\n\n\n" + long_function("f", 90))
    tree.baseline({path: {"f": {"function-lines": 90}}})
    assert tree.check(path) == shape_check.OK


def test_a_broken_baseline_fails(tree: Tree) -> None:
    path = tree.write("backend/app/a.py")
    tree.write(shape_check.BASELINE, "{")
    assert tree.check(path) == shape_check.PROBLEMS


def test_writing_the_baseline_takes_no_paths(tree: Tree) -> None:
    with pytest.raises(SystemExit):
        tree.check("--write-baseline", "backend/app/a.py")


def test_a_missing_tool_is_told_apart(tree: Tree, monkeypatch: pytest.MonkeyPatch) -> None:
    def absent(argv: Sequence[str], **_: object) -> None:
        raise FileNotFoundError(argv[0])

    monkeypatch.setattr(shape_check.subprocess, "run", absent)
    assert tree.check("--write-baseline") == shape_check.MISSING
    assert not (tree.root / shape_check.BASELINE).exists()


# --- check.py -----------------------------------------------------------------------

SCRIPT = ["uv", "run", "--project", "backend", "--frozen", "python", "tools/shape_check.py"]
SHAPE = [*SCRIPT, "--base", "HEAD", "--"]


def test_check_gives_the_changed_files_to_the_shape_script(checkout: Checkout) -> None:
    checkout.enable("shape")
    checkout.generated()
    checkout.write("backend/app/models.py")
    checkout.write("frontend/lib/util.dart")
    checkout.write("README.md")
    assert run("fast", "--base", "HEAD") == check.OK
    assert [c.argv for c in checkout.calls] == [
        [*SHAPE, "backend/app/models.py", "frontend/lib/util.dart"]
    ]
    assert checkout.calls[0].cwd == checkout.repo


def test_check_fetches_the_packages_dart_code_linter_needs(checkout: Checkout) -> None:
    checkout.enable("shape")
    checkout.write("frontend/lib/util.dart")
    assert run("fast", "--base", "HEAD") == check.OK
    assert [c.argv[:3] for c in checkout.calls] == [["flutter", "pub", "get"], SHAPE[:3]]


def test_without_dart_the_python_files_are_still_measured(checkout: Checkout) -> None:
    checkout.enable("shape")
    checkout.absent.add("dart")
    checkout.write("backend/app/models.py")
    checkout.write("frontend/lib/util.dart")
    assert run("fast", "--base", "HEAD") == check.MISSING
    assert [c.argv for c in checkout.calls] == [[*SHAPE, "backend/app/models.py"]]


def test_check_gives_tools_fixture_scripts_and_sql_to_the_shape_script(
    checkout: Checkout,
) -> None:
    checkout.enable("shape")
    names = ["backend/app/init.sql", "frontend/test/fixtures/make.py", "tools/helper.py"]
    for name in names:
        checkout.write(name)
    run("fast", "--base", "HEAD")
    assert [c.argv for c in checkout.calls if "tools/shape_check.py" in c.argv] == [
        [*SHAPE, *names]
    ]


def test_a_commit_is_measured_from_where_the_branch_left_main(checkout: Checkout) -> None:
    checkout.enable("shape")
    checkout.stage("backend/app/models.py")
    assert run("fast", "--staged") == check.OK
    assert [c.argv for c in checkout.calls] == [
        [*SCRIPT, "--base", "HEAD-and-main", "--", "backend/app/models.py"]
    ]


def test_the_baseline_names_only_files_that_exist() -> None:
    root = Path(__file__).resolve().parents[2]
    assert (root / shape_check.BASELINE).is_file()
    recorded = shape_check.read_baseline(root)
    assert [path for path in recorded if not (root / path).is_file()] == []

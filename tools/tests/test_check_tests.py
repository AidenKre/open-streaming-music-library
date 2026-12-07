"""tools/check.py: which tests belong to a change, and `tests` running them."""

from __future__ import annotations

import pytest

from tools import check
from tools.tests.conftest import Checkout
from tools.tests.test_check_core import run

SUITE = (
    "backend/tests/conftest.py",
    "backend/tests/test_models.py",
    "backend/tests/test_models_api.py",
    "backend/tests/deep/test_models.py",
    "backend/tests/test_modelsx.py",
    "backend/tests/test_other.py",
    "frontend/test/util_test.dart",
    "frontend/test/ui/util_test.dart",
    "frontend/test/utility_test.dart",
    "frontend/test/architecture/layers_test.dart",
    "frontend/test/database/schema_test.dart",
    "frontend/test/helpers/fake.dart",
)
ARCHITECTURE = "test/architecture/layers_test.dart"
SCHEMA = "test/database/schema_test.dart"


@pytest.fixture
def suite(checkout: Checkout) -> Checkout:
    for name in SUITE:
        path = checkout.repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("")
    checkout.enable("tests")
    checkout.generated()
    return checkout


# --- selection ----------------------------------------------------------------------


def test_server_tests_are_the_changed_ones_and_those_named_after_a_file(
    suite: Checkout,
) -> None:
    files = ["backend/app/models.py", "backend/tests/test_other.py"]
    assert check.python_selection(suite.repo, files) == (
        [
            "tests/deep/test_models.py",
            "tests/test_models.py",
            "tests/test_models_api.py",
            "tests/test_other.py",
        ],
        False,
        [],
    )


def test_app_tests_are_the_changed_ones_and_those_named_after_a_file(suite: Checkout) -> None:
    files = ["frontend/lib/util.dart", "frontend/test/utility_test.dart"]
    assert check.dart_selection(suite.repo, files) == (
        [ARCHITECTURE, "test/ui/util_test.dart", "test/util_test.dart", "test/utility_test.dart"],
        False,
        [],
    )


def test_a_database_change_adds_the_database_tests(suite: Checkout) -> None:
    files = ["frontend/lib/database/tables.dart"]
    assert check.dart_selection(suite.repo, files) == ([ARCHITECTURE, SCHEMA], False, [])


def test_a_changed_file_no_test_is_named_after_is_listed(suite: Checkout) -> None:
    server = ["app/lonely.py", "tests/fake.py", "scripts/tune.py", "app/__init__.py", "README.md"]
    assert check.python_selection(suite.repo, [f"backend/{f}" for f in server]) == (
        [],
        False,
        ["backend/app/lonely.py", "backend/tests/fake.py", "backend/scripts/tune.py"],
    )
    app = ["lib/alone.dart", "test/helpers/fake.dart", "lib/database/database.g.dart"]
    assert check.dart_selection(suite.repo, [f"frontend/{f}" for f in app]) == (
        [ARCHITECTURE, SCHEMA],
        False,
        ["frontend/lib/alone.dart", "frontend/test/helpers/fake.dart"],
    )


@pytest.mark.parametrize(
    "name", ["pyproject.toml", "uv.lock", "tests/conftest.py", "tests/fixtures/schema.sql"]
)
def test_shared_server_setup_needs_the_whole_suite(suite: Checkout, name: str) -> None:
    files = [f"backend/{name}", "backend/app/models.py"]
    assert check.python_selection(suite.repo, files) == ([], True, [])


@pytest.mark.parametrize(
    "name",
    [
        "pubspec.yaml",
        "pubspec.lock",
        "build.yaml",
        "test/flutter_test_config.dart",
        "test/fixtures/recap.json",
    ],
)
def test_shared_app_setup_needs_the_whole_suite(suite: Checkout, name: str) -> None:
    files = [f"frontend/{name}", "frontend/lib/util.dart"]
    assert check.dart_selection(suite.repo, files) == ([], True, [])


# --- the run ------------------------------------------------------------------------


def test_tests_does_nothing_until_it_is_enabled(
    suite: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    suite.enable()
    suite.write("backend/app/models.py")
    assert run("tests", "--base", "HEAD") == check.OK
    assert (suite.calls, capsys.readouterr().out) == ([], "")


def test_the_selection_runs_once_per_tree(suite: Checkout) -> None:
    suite.write("backend/tests/test_other.py")
    suite.write("frontend/test/utility_test.dart")
    assert run("tests", "--base", "HEAD", "--workers", "3") == check.OK
    assert [(c.argv, c.cwd.name) for c in suite.calls] == [
        (["uv", "run", "--frozen", "pytest", "-n", "3", "tests/test_other.py"], "backend"),
        (
            ["flutter", "test", "--concurrency=3", "--timeout", "15s", "test/utility_test.dart"],
            "frontend",
        ),
    ]
    assert run("tests", "--base", "HEAD") == check.OK
    assert len(suite.calls) == 2


def test_a_pass_of_fast_is_not_a_pass_of_tests(suite: Checkout) -> None:
    suite.write("backend/tests/test_other.py")
    assert run("fast", "--base", "HEAD") == check.OK
    run("tests", "--base", "HEAD")
    assert len(suite.argvs("pytest")) == 1


def test_the_side_with_changed_setup_is_left_to_ci(
    suite: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    suite.write("backend/tests/conftest.py")
    suite.write("frontend/test/utility_test.dart")
    for _ in range(2):
        assert run("tests", "--base", "HEAD") == check.OK
        assert capsys.readouterr().out == "check: this change needs the full suite; CI runs it\n"
    # not recorded, so the second run ran again
    assert [c.argv[0] for c in suite.calls] == ["flutter", "flutter"]


def test_files_with_no_test_are_noted_five_at_most(
    suite: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    for i in range(7):
        suite.write(f"backend/app/orphan{i}.py")
    for _ in range(2):
        assert run("tests", "--base", "HEAD") == check.OK
        assert capsys.readouterr().out.splitlines() == [
            *[check.NO_TEST.format(f"backend/app/orphan{i}.py") for i in range(5)],
            "check: and 2 more such files",
        ]
    assert not (suite.repo / ".git/osml-tests-passed").exists()


def test_a_failing_test_run_shows_its_last_lines(
    suite: Checkout, capsys: pytest.CaptureFixture[str]
) -> None:
    suite.write("backend/tests/test_other.py")
    said = [f"line {i}" for i in range(40)]
    suite.rules({"when": "pytest", "exit": 1, "say": "\n".join(said)})
    assert run("tests", "--base", "HEAD") == check.PROBLEMS
    assert capsys.readouterr().out.splitlines() == [
        "check: pytest failed:",
        "... 10 more lines",
        *said[-30:],
    ]


def test_selected_files_that_hold_no_test_pass(suite: Checkout) -> None:
    suite.write("backend/tests/test_other.py")
    suite.rules({"when": "pytest", "exit": 5})
    assert run("tests", "--base", "HEAD") == check.OK


@pytest.mark.parametrize(("tool", "ran"), [("ffmpeg", "flutter"), ("flutter", "uv")])
def test_a_missing_tool_leaves_the_other_side_running(
    suite: Checkout, capsys: pytest.CaptureFixture[str], tool: str, ran: str
) -> None:
    suite.absent.add(tool)
    suite.write("backend/tests/test_other.py")
    suite.write("frontend/test/utility_test.dart")
    assert run("tests", "--base", "HEAD") == check.MISSING
    assert capsys.readouterr().out == f"check: missing tool: {tool}\n"
    assert [c.argv[0] for c in suite.calls] == [ran]


def test_tests_takes_a_list_of_files(suite: Checkout) -> None:
    listing = suite.base / "list"
    listing.write_text("backend/app/models.py\n")
    (suite.repo / "backend/app/models.py").write_text("changed\n")
    assert run("tests", "--files-from", str(listing)) == check.OK
    assert suite.argvs("pytest")[0][3:] == [
        "tests/deep/test_models.py",
        "tests/test_models.py",
        "tests/test_models_api.py",
    ]

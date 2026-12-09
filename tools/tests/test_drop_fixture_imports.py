"""tools/codemods/drop_fixture_imports.py on a scratch tests package."""

from __future__ import annotations

from pathlib import Path

import pytest

from tools.codemods import drop_fixture_imports as codemod

NOQA = "# " + "noqa: F401"
PLUGIN = """import pytest


@pytest.fixture
def world():
    return 1


@pytest.fixture(scope="session")
def music():
    return 2


@pytest.fixture(name="renamed")
def _hidden():
    return 3


def helper():
    return 4
"""


@pytest.fixture
def tests_dir(tmp_path: Path) -> Path:
    tests = tmp_path / "tests"
    tests.mkdir()
    (tests / "conftest.py").write_text('pytest_plugins = ["tests.plug"]\n')
    (tests / "plug.py").write_text(PLUGIN)
    (tests / "other.py").write_text(
        "import pytest\n\n\n@pytest.fixture\ndef world():\n    return 0\n"
    )
    return tests


def run(tests: Path, source: str, *, check: bool = False) -> tuple[str, list[str]]:
    path = tests / "test_x.py"
    path.write_text(source)
    lines = [line for line, _ in codemod.run([path], tests / "conftest.py", check)]
    return path.read_text(), lines


def test_a_fixture_taken_as_a_parameter_is_dropped_with_its_noqa(tests_dir: Path) -> None:
    text, lines = run(
        tests_dir,
        f"from tests.plug import helper, world  {NOQA}  (the fixture)\n\n\n"
        "def test_a(world):\n    assert helper() + world\n",
    )
    assert text.startswith("from tests.plug import helper\n\n")
    assert lines == [f"{tests_dir / 'test_x.py'}: dropped world"]


def test_a_statement_holding_only_fixtures_goes(tests_dir: Path) -> None:
    text, _ = run(
        tests_dir,
        f"import os\nfrom tests.plug import music, world  {NOQA}\n\n\n"
        "def test_a(world, music):\n    assert os\n",
    )
    assert text == "import os\n\n\ndef test_a(world, music):\n    assert os\n"


def test_a_parenthesised_import_loses_the_fixture_line_and_the_header_noqa(
    tests_dir: Path,
) -> None:
    text, _ = run(
        tests_dir,
        f"from tests.plug import (  {NOQA}  (world)\n"
        "    helper,\n"
        f"    world,  {NOQA}  (the fixture)\n"
        ")\n\n\ndef test_a(world):\n    assert helper()\n",
    )
    assert text.startswith("from tests.plug import (\n    helper,\n)\n")


def test_the_noqa_stays_while_a_remaining_name_is_unused(tests_dir: Path) -> None:
    text, _ = run(
        tests_dir,
        f"from tests.plug import helper, world  {NOQA}\n\n\ndef test_a(world):\n    pass\n",
    )
    assert text.startswith(f"from tests.plug import helper  {NOQA}\n")


def test_a_noqa_naming_other_codes_is_left_as_it_is(tests_dir: Path) -> None:
    text, _ = run(
        tests_dir,
        "from tests.plug import helper, world  # noqa: E402, F401\n\n\n"
        "def test_a(world):\n    assert helper()\n",
    )
    assert text.startswith("from tests.plug import helper  # noqa: E402, F401\n")


@pytest.mark.parametrize(
    ("body", "reason"),
    [
        ("def test_a(world):\n    pass\n\n\nVALUE = world\n", "used outside a parameter list"),
        ("def test_a(world):\n    pass\n\n\ndef test_b():\n    assert world\n", "used outside"),
        ("def test_a(world):\n    pass\n\n\ndef world():\n    pass\n", "used outside"),
    ],
)
def test_a_name_read_or_bound_outside_its_parameters_is_kept(
    tests_dir: Path, body: str, reason: str
) -> None:
    source = f"from tests.plug import world  {NOQA}\n\n\n{body}"
    text, lines = run(tests_dir, source)
    assert text == source
    assert reason in lines[0]


def test_a_local_of_the_same_name_does_not_keep_the_import(tests_dir: Path) -> None:
    text, _ = run(
        tests_dir,
        f"from tests.plug import world  {NOQA}\n\n\n"
        "def test_a(world):\n    assert world\n\n\n"
        "def test_b():\n    world = 1\n    assert [world for _ in ()] == []\n",
    )
    assert text.startswith("\n\ndef test_a(world)")


def test_an_aliased_fixture_is_kept_and_named(tests_dir: Path) -> None:
    source = f"from tests.plug import world as w  {NOQA}\n\n\ndef test_a(w):\n    pass\n"
    text, lines = run(tests_dir, source)
    assert text == source
    assert lines == [f"{tests_dir / 'test_x.py'}:1: kept world (imported as w)"]


def test_names_that_are_not_registered_fixtures_stay(tests_dir: Path) -> None:
    source = (
        f"from tests.other import world  {NOQA}\n"
        f"from tests.plug import _hidden, helper  {NOQA}\n\n\n"
        "def test_a(world, _hidden, helper):\n    pass\n"
    )
    text, lines = run(tests_dir, source)
    assert text == source
    assert lines == []


def test_a_name_another_file_imports_from_this_one_is_kept(tests_dir: Path) -> None:
    (tests_dir / "test_y.py").write_text("from tests.test_x import world\n")
    source = f"from tests.plug import world  {NOQA}\n\n\ndef test_a(world):\n    pass\n"
    text, lines = run(tests_dir, source)
    assert text == source
    assert "another file imports it from here" in lines[0]


def test_an_import_inside_a_function_is_not_touched(tests_dir: Path) -> None:
    source = "def test_a(world):\n    from tests.plug import world\n"
    assert run(tests_dir, source)[0] == source


def test_a_layout_it_cannot_rewrite_is_reported_and_left(tests_dir: Path) -> None:
    source = (
        "from tests.plug import (\n    # a comment\n    world,\n)\n\n\n"
        "def test_a(world):\n    pass\n"
    )
    text, lines = run(tests_dir, source)
    assert text == source
    assert "import layout not handled" in lines[0]


def test_check_writes_nothing_and_a_second_run_changes_nothing(tests_dir: Path) -> None:
    source = f"from tests.plug import helper, world  {NOQA}\n\n\ndef test_a(world):\n    helper()\n"
    path = tests_dir / "test_x.py"
    path.write_text(source)
    conftest = ["--conftest", str(tests_dir / "conftest.py")]
    assert codemod.main([*conftest, "--check", str(path)]) == 1
    assert path.read_text() == source
    assert codemod.main([*conftest, str(path)]) == 0
    assert codemod.main([*conftest, "--check", str(path)]) == 0

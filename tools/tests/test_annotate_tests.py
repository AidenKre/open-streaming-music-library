"""tools/codemods/annotate_tests.py and inferred_returns.py on source text and pyright
output."""

from __future__ import annotations

import ast
import json
from pathlib import Path

import pytest

from tools.codemods import annotate_tests as codemod
from tools.codemods import inferred_returns

CONFTEST = (
    "from collections.abc import Iterator\n"
    "import pytest\n"
    "from app.database import Database\n\n"
    'pytest_plugins = ["tests.plugin"]\n\n\n'
    "@pytest.fixture\n"
    "def db(tmp_path) -> Iterator[Database]:\n"
    "    yield Database(tmp_path)\n\n\n"
    "@pytest.fixture\n"
    "def bare():\n"
    "    return 1\n"
)
PLUGIN = (
    "import pytest\n\n\n"
    "class Rig:\n    pass\n\n\n"
    "@pytest.fixture\n"
    "def rig() -> Rig:\n"
    "    return Rig()\n"
)


def registry(**modules: str) -> codemod.Registry:
    texts = {"tests/conftest.py": CONFTEST, "tests/plugin.py": PLUGIN}
    texts.update({f"tests/{name}.py": text for name, text in modules.items()})
    return codemod.Registry(Path("/nowhere"), texts)


def annotate(text: str, revealed: dict[int, str] | None = None, **modules: str) -> codemod.Edit:
    return codemod.edit("tests/test_a.py", text, registry(**modules), revealed)


def test_pytest_fixtures_get_their_types_and_imports() -> None:
    text = "import os\n\n\ndef test_a(tmp_path, monkeypatch):\n    pass\n"
    new = annotate(text).text
    assert new == (
        "import os\nfrom pathlib import Path\nimport pytest\n\n\n"
        "def test_a(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):\n    pass\n"
    )


def test_a_conftest_fixture_is_typed_with_what_it_yields_and_its_import_copied() -> None:
    new = annotate("def test_a(db):\n    pass\n").text
    assert new == "from app.database import Database\ndef test_a(db: Database):\n    pass\n"


def test_a_plugin_fixture_imports_a_class_of_the_plugin() -> None:
    new = annotate('"""Doc."""\n\n\ndef test_a(rig):\n    pass\n').text
    assert new.splitlines()[:2] == ['"""Doc."""', "from tests.plugin import Rig"]
    assert "def test_a(rig: Rig):" in new


def test_a_fixture_without_a_return_type_is_kept_and_noted() -> None:
    result = annotate("def test_a(bare):\n    pass\n")
    assert result.params == 0
    assert result.notes == ["1: kept `bare` (fixture `bare` in tests.conftest has no return type)"]


def test_a_module_fixture_wins_over_the_conftest_one() -> None:
    text = (
        "import pytest\n\n\n@pytest.fixture\ndef db() -> int:\n    return 1\n\n\n"
        "def test_a(db):\n    pass\n"
    )
    assert "def test_a(db: int):" in annotate(text).text


def test_a_class_fixture_wins_over_the_module_one() -> None:
    text = (
        "import pytest\n\n\n@pytest.fixture\ndef db() -> int:\n    return 1\n\n\n"
        "class TestA:\n"
        "    @pytest.fixture\n    def db(self) -> str:\n        return ''\n\n"
        "    def test_a(self, db):\n        pass\n"
    )
    assert "def test_a(self, db: str):" in annotate(text).text


def test_a_fixture_that_overrides_one_of_the_same_name_gets_the_outer_type() -> None:
    text = "import pytest\n\n\n@pytest.fixture\ndef db(db) -> int:\n    return 1\n"
    new = annotate(text).text
    assert "def db(db: Database) -> int:" in new


def test_a_fixture_imported_from_a_tests_module_is_read_there() -> None:
    helper = "import pytest\n\n\n@pytest.fixture\ndef music(tmp_path) -> str:\n    return ''\n"
    text = "from tests.helper import music\n\n\ndef test_a(music):\n    pass\n"
    assert "def test_a(music: str):" in annotate(text, helper=helper).text


def test_a_name_the_module_binds_differently_is_kept() -> None:
    text = "from other import Database\n\n\ndef test_a(db):\n    pass\n"
    result = annotate(text)
    assert result.text == text
    assert result.notes == ["4: kept `db` (`Database` means something else here)"]


def test_a_name_bound_after_the_function_is_quoted_without_the_future_import() -> None:
    text = (
        "import pytest\n\n\n@pytest.fixture\ndef w() -> World:\n    return World()\n\n\n"
        "def test_a(w):\n    pass\n\n\nclass World:\n    pass\n"
    )
    assert 'def test_a(w: "World"):' in annotate(text).text
    future = "from __future__ import annotations\n" + text
    assert "def test_a(w: World):" in annotate(future).text


def test_a_return_bound_later_is_quoted_unless_the_function_is_nested() -> None:
    later = "\n\n\nclass World:\n    pass\n"
    top = annotate("def w():\n    return World()" + later, {1: "World"}).text
    assert top.startswith('def w() -> "World":')
    nested = annotate("def f():\n    def w():\n        return World()" + later, {2: "World"})
    assert "    def w() -> World:" in nested.text


def test_helper_functions_and_annotated_parameters_are_left_alone() -> None:
    text = "def helper(tmp_path):\n    pass\n\n\ndef test_a(tmp_path: str):\n    pass\n"
    assert annotate(text).text == text


@pytest.mark.parametrize(
    ("decorator", "signature"),
    [
        ("@pytest.mark.parametrize('n', [1, 2])", "n: int"),
        ("@pytest.mark.parametrize('n', [1, None, -2])", "n: int | None"),
        ("@pytest.mark.parametrize('n', [True, 1])", "n: bool | int"),
        ("@pytest.mark.parametrize('n', ['a', f'b{1}'])", "n: str"),
        ("@pytest.mark.parametrize('n', [pytest.param(b'x', id='x')])", "n: bytes"),
        ("@pytest.mark.parametrize('n', VALUES)", "n: str"),
        ("@pytest.mark.parametrize('n', [1, other()])", "n"),
        ("@pytest.mark.parametrize('n', [[1]])", "n"),
        ("@pytest.mark.parametrize('n', make())", "n"),
    ],
)
def test_a_parametrized_argument_gets_the_type_of_its_literal_values(
    decorator: str, signature: str
) -> None:
    text = f"import pytest\n\nVALUES = ('a', 'b')\n\n\n{decorator}\ndef test_a(n):\n    pass\n"
    assert f"def test_a({signature}):" in annotate(text).text


def test_several_argument_names_take_their_column() -> None:
    text = (
        "import pytest\n\n\n"
        "@pytest.mark.parametrize('a, b', [(1, 'x'), pytest.param(2, None)])\n"
        "@pytest.mark.parametrize(['c'], [(1.5,)])\n"
        "def test_a(a, b, c):\n    pass\n"
    )
    assert "def test_a(a: int, b: str | None, c: float):" in annotate(text).text


def test_an_indirect_argument_is_typed_as_its_fixture() -> None:
    text = (
        "import pytest\n\n\n"
        "@pytest.mark.parametrize('db', ['x'], indirect=True)\n"
        "@pytest.mark.parametrize(('rig', 'n'), [('a', 1)], indirect=['rig'])\n"
        "def test_a(db, rig, n):\n    pass\n"
    )
    assert "def test_a(db: Database, rig: Rig, n: int):" in annotate(text).text


def test_class_and_module_marks_parametrize_their_tests() -> None:
    text = (
        "import pytest\n\npytestmark = pytest.mark.parametrize('m', [1])\n\n\n"
        "@pytest.mark.parametrize('n', ['a'])\n"
        "class TestA:\n"
        "    pytestmark = [pytest.mark.parametrize('k', [b''])]\n\n"
        "    def test_a(self, m, n, k):\n        pass\n"
    )
    assert "def test_a(self, m: int, n: str, k: bytes):" in annotate(text).text


def test_a_second_run_changes_nothing() -> None:
    text = (
        "import pytest\n\n\n@pytest.mark.parametrize('n', [1])\n"
        "def test_a(n, db, tmp_path, bare):\n    pass\n"
    )
    once = annotate(text, {5: "None"}).text
    assert annotate(once, {5: "None"}).text == once


@pytest.mark.parametrize(
    ("revealed", "annotation"),
    [
        ("Literal['a', 'b']", "str"),
        ("Literal[1] | None", "int | None"),
        ("(Literal[True] | LiteralString)", "bool | str"),
        ("Literal[Codec.FLAC]", "Codec"),
        ("dict[str, Any]", "dict[str, Any]"),
        ("Self@Rig", "Self"),
        ("Connection", "sqlite3.Connection"),
        ("tuple[int, ...]", "tuple[int, ...]"),
    ],
)
def test_an_inferred_type_is_written_plainly(revealed: str, annotation: str) -> None:
    function = ast.parse("def f():\n    pass\n").body[0]
    assert isinstance(function, ast.FunctionDef)
    value = inferred_returns.inferred(revealed, function)
    assert not isinstance(value, str)
    assert ast.unparse(value) == annotation


@pytest.mark.parametrize(
    "revealed",
    [
        "Unknown",
        "list[Unknown]",
        "Any",
        "Any | None",
        "(x: int) -> str",
        'Module("os")',
        "Literal[b, 1 + 2]",
    ],
)
def test_an_incomplete_inferred_type_is_refused(revealed: str) -> None:
    function = ast.parse("def f():\n    pass\n").body[0]
    assert isinstance(function, ast.FunctionDef)
    assert isinstance(inferred_returns.inferred(revealed, function), str)


def test_generators_and_coroutines_get_what_they_produce() -> None:
    gen = ast.parse("def f():\n    yield 1\n").body[0]
    agen = ast.parse("async def f():\n    yield 1\n").body[0]
    coro = ast.parse("async def f():\n    return 1\n").body[0]
    assert isinstance(gen, ast.FunctionDef)
    assert isinstance(agen, ast.AsyncFunctionDef)
    assert isinstance(coro, ast.AsyncFunctionDef)
    produced = inferred_returns.inferred("Generator[int, Any, None]", gen)
    assert not isinstance(produced, str)
    assert ast.unparse(produced) == "Iterator[int]"
    assert isinstance(inferred_returns.inferred("Generator[int, Any, str]", gen), str)
    produced = inferred_returns.inferred("AsyncGenerator[Rig, None]", agen)
    assert not isinstance(produced, str)
    assert ast.unparse(produced) == "AsyncIterator[Rig]"
    produced = inferred_returns.inferred("CoroutineType[Any, Any, Literal[1]]", coro)
    assert not isinstance(produced, str)
    assert ast.unparse(produced) == "int"


def test_returns_are_written_after_the_parameter_list_with_their_imports() -> None:
    text = (
        "import os\n\n\ndef f(\n    a,\n    b=(1, 2),\n):\n    return os\n\n\n"
        "def g(x) -> int:\n    return 1\n\n\ndef h():\n    yield\n"
    )
    result = annotate(text, {4: "Connection", 11: "str", 15: "Generator[None, Any, None]"})
    assert result.returns == 2
    assert result.text == (
        "import os\nfrom collections.abc import Iterator\nimport sqlite3\n\n\n"
        "def f(\n    a,\n    b=(1, 2),\n) -> sqlite3.Connection:\n    return os\n\n\n"
        "def g(x) -> int:\n    return 1\n\n\ndef h() -> Iterator[None]:\n    yield\n"
    )


def test_an_unwritable_return_is_noted() -> None:
    result = annotate("def f():\n    return g\n", {1: "Unknown"})
    assert result.notes == ["1: no return type for `f` (pyright cannot tell)"]
    result = annotate("def f():\n    return g\n", {1: "Thing"})
    assert result.notes == ["1: no return type for `f` (`Thing` is not bound)"]


def test_the_reveal_copy_blanks_decorators_and_reveals_each_unannotated_function() -> None:
    text = (
        "import pytest\n\n\n@pytest.fixture(\n    scope='module'\n)\ndef a():\n"
        "    def inner():\n        pass\n    return inner\n\n\ndef b() -> int:\n    return 1\n"
    )
    copy, marks = inferred_returns.reveal_copy(text)
    lines = copy.split("\n")
    assert lines[3:6] == ["", "", ""]
    assert lines[marks_line(marks, 8)] == "    reveal_type(inner)"
    assert lines[marks_line(marks, 7)] == "reveal_type(a)"
    assert set(marks.values()) == {7, 8}


def marks_line(marks: dict[int, int], def_line: int) -> int:
    return next(copy_line for copy_line, line in marks.items() if line == def_line)


def test_pyright_reveals_are_read_per_copy_by_def_line() -> None:
    copy = str(Path("/x/tests/_reveal_test_a.py").resolve())
    output = json.dumps(
        {
            "generalDiagnostics": [
                {
                    "file": copy,
                    "severity": "information",
                    "message": 'Type of "a" is "(x: int, *, y: (str) -> None) -> list[int]"',
                    "range": {"start": {"line": 9, "character": 0}},
                },
                {
                    "file": copy,
                    "severity": "error",
                    "message": 'Type of "b" is "() -> int"',
                    "range": {"start": {"line": 12, "character": 0}},
                },
                {
                    "file": copy,
                    "severity": "information",
                    "message": 'Type of "c" is "int"',
                    "range": {"start": {"line": 14, "character": 0}},
                },
            ]
        }
    )
    found = inferred_returns.read_reveals(output, {copy: {9: 7, 12: 11, 14: 13}})
    assert found == {copy: {7: "list[int]"}}


def test_check_writes_nothing_and_fails_while_a_file_would_change(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    tests = tmp_path / "tests"
    tests.mkdir()
    (tests / "conftest.py").write_text(CONFTEST)
    (tests / "plugin.py").write_text(PLUGIN)
    target = tests / "test_a.py"
    target.write_text("def test_a(rig, bare):\n    pass\n")
    argv = ["--root", str(tmp_path), str(target)]
    assert codemod.main(["--check", *argv]) == 1
    assert target.read_text() == "def test_a(rig, bare):\n    pass\n"
    assert codemod.main(argv) == 0
    assert "def test_a(rig: Rig, bare):" in target.read_text()
    assert codemod.main(["--check", *argv]) == 0
    out = capsys.readouterr().out
    assert f"{target}: would annotate 1 parameters, 0 returns" in out
    assert f"{target}:1: kept `bare` (fixture `bare` in tests.conftest has no return type)" in out


def test_the_table_lists_pytest_and_conftest_fixtures(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    tests = tmp_path / "tests"
    tests.mkdir()
    (tests / "conftest.py").write_text(CONFTEST)
    (tests / "plugin.py").write_text(PLUGIN)
    assert codemod.main(["--root", str(tmp_path), "--table"]) == 0
    lines = capsys.readouterr().out.splitlines()
    assert "db: Database" in lines
    assert "rig: Rig" in lines
    assert "bare: (no return type)" in lines
    assert "tmp_path: Path" in lines


def test_a_type_the_fixture_module_imports_only_for_type_checking_is_imported() -> None:
    helper = (
        "from typing import TYPE_CHECKING\nimport pytest\n\n"
        "if TYPE_CHECKING:\n    from app.world import World\n\n\n"
        '@pytest.fixture\ndef w() -> Iterator["World"]:\n    yield make()\n'
    )
    text = "from tests.helper import w\n\n\ndef test_a(w):\n    pass\n"
    new = annotate(text, helper=helper).text
    assert "from app.world import World" in new
    assert "def test_a(w: World):" in new


def test_a_name_this_module_imports_only_for_type_checking_is_quoted() -> None:
    text = (
        "from typing import TYPE_CHECKING\n\n"
        "if TYPE_CHECKING:\n    from app.database import Database\n\n\n"
        "def test_a(db):\n    def inner():\n        return 1\n"
    )
    new = annotate(text).text
    assert 'def test_a(db: "Database"):' in new
    assert new.count("import Database") == 1


def test_a_quoted_literal_keeps_its_strings() -> None:
    text = (
        "import pytest\nfrom typing import Literal\n\n\n"
        "@pytest.fixture\ndef mode() -> 'Literal[\"a\"]':\n    return 'a'\n\n\n"
        "def test_a(mode):\n    pass\n"
    )
    assert "def test_a(mode: Literal['a']):" in annotate(text).text


def test_a_fixture_two_plugins_define_is_kept() -> None:
    other = "import pytest\n\n\n@pytest.fixture\ndef rig() -> int:\n    return 1\n"
    conftest = CONFTEST.replace('["tests.plugin"]', '["tests.plugin", "tests.other"]')
    texts = {"tests/conftest.py": conftest, "tests/plugin.py": PLUGIN, "tests/other.py": other}
    result = codemod.edit(
        "tests/test_a.py", "def test_a(rig):\n    pass\n", codemod.Registry(Path("/x"), texts)
    )
    assert result.notes == [
        "1: kept `rig` (fixture `rig` is defined in tests.plugin and tests.other)"
    ]


def test_a_parameter_kept_unannotated_with_a_noqa_is_left_alone() -> None:
    text = "def test_a(\n    tmp_path,  # noqa: ANN001\n    monkeypatch,\n):\n    pass\n"
    result = annotate(text)
    assert "    tmp_path,  # noqa: ANN001\n" in result.text
    assert "monkeypatch: pytest.MonkeyPatch," in result.text


def test_a_return_kept_unannotated_with_a_noqa_is_left_alone() -> None:
    text = "def f():  # noqa: ANN201\n    return 1\n"
    assert annotate(text, {1: "int"}).text == text

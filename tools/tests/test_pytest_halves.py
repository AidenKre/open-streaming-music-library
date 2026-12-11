"""tools/pytest_halves.py: two halves of the server's test files, and the check that
they add up to the whole suite."""

from __future__ import annotations

import json
from pathlib import Path
from types import SimpleNamespace
from typing import Any, cast

import pytest

from tools import pytest_halves

PATTERNS = ("test_*.py", "*_test.py")
FILES = [
    "tests/test_a.py",
    "tests/test_b.py",
    "tests/sub/test_c.py",
    "tests/deep/er/test_d.py",
    "tests/e_test.py",
    "scripts/test_f.py",
] + [f"tests/test_n{n}.py" for n in range(40)]


@pytest.fixture
def root(tmp_path: Path) -> Path:
    for name in [*FILES, "tests/conftest.py", "tests/helpers.py", "tests/test_data.json"]:
        path = tmp_path / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("x = 1\n")
    return tmp_path


def walk(root: Path, half: int) -> pytest_halves.Halves:
    """What pytest's collection asks the plugin, for every path under the root."""
    halves = pytest_halves.Halves(half, root, PATTERNS)
    for path in sorted(root.rglob("*")):
        halves.ignore(path)
    return halves


def test_every_test_file_is_in_exactly_one_half(root: Path) -> None:
    zero, one = walk(root, 0), walk(root, 1)
    assert zero.kept | one.kept == set(FILES)
    assert not zero.kept & one.kept
    assert zero.kept == one.left
    assert one.kept == zero.left
    assert zero.kept and one.kept


def test_a_new_test_file_lands_in_one_half_without_moving_the_others(root: Path) -> None:
    before = walk(root, 0).kept
    new = root / "tests/new/test_new.py"
    new.parent.mkdir()
    new.write_text("x = 1\n")
    zero, one = walk(root, 0), walk(root, 1)
    assert ("tests/new/test_new.py" in zero.kept) != ("tests/new/test_new.py" in one.kept)
    assert zero.kept - {"tests/new/test_new.py"} == before


def test_only_test_files_are_ever_ignored(root: Path) -> None:
    halves = pytest_halves.Halves(0, root, PATTERNS)
    for name in ["tests", "tests/sub", "tests/conftest.py", "tests/helpers.py"]:
        assert halves.ignore(root / name) is None
    assert halves.ignore(root / "tests/test_data.json") is None


def test_a_file_of_this_half_is_left_to_pytest(root: Path) -> None:
    name = "tests/test_a.py"
    halves = pytest_halves.Halves(pytest_halves.half_of(name), root, PATTERNS)
    assert halves.ignore(root / name) is None
    other = pytest_halves.Halves(1 - pytest_halves.half_of(name), root, PATTERNS)
    assert other.ignore(root / name) is True


def test_the_half_depends_only_on_the_path() -> None:
    assert pytest_halves.half_of("tests/test_a.py") == pytest_halves.half_of("tests/test_a.py")
    assert {pytest_halves.half_of(f"tests/test_n{n}.py") for n in range(40)} == {0, 1}


# --- the plugin's hooks --------------------------------------------------------------


def config(root: Path, worker: str | None = None) -> pytest.Config:
    """A stand-in for pytest's config, as an xdist worker's when `worker` is given."""
    found = SimpleNamespace(rootpath=root, getini=lambda name: list(PATTERNS))
    if worker is not None:
        found.workerinput = {"workerid": worker}
    return cast("pytest.Config", found)


@pytest.mark.parametrize("value", ["2", "-1", "one", ""])
def test_a_bad_half_stops_the_run(root: Path, monkeypatch: pytest.MonkeyPatch, value: str) -> None:
    monkeypatch.setenv(pytest_halves.HALF, value)
    with pytest.raises(pytest.UsageError):
        pytest_halves.pytest_configure(config(root))


def test_without_a_half_nothing_is_ignored(root: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv(pytest_halves.HALF, raising=False)
    conf = config(root)
    pytest_halves.pytest_configure(conf)
    assert all(pytest_halves.pytest_ignore_collect(root / name, conf) is None for name in FILES)


@pytest.mark.parametrize(("worker", "writes"), [(None, True), ("gw0", True), ("gw1", False)])
def test_the_report_comes_from_one_process(
    root: Path, monkeypatch: pytest.MonkeyPatch, worker: str | None, writes: bool
) -> None:
    out = root / "report.json"
    monkeypatch.setenv(pytest_halves.HALF, "1")
    monkeypatch.setenv(pytest_halves.REPORT, str(out))
    conf = config(root, worker)
    pytest_halves.pytest_configure(conf)
    for path in sorted(root.rglob("*.py")):
        pytest_halves.pytest_ignore_collect(path, conf)
    items = [SimpleNamespace(nodeid="tests/test_b.py::test_x"), SimpleNamespace(nodeid="z::y")]
    session = cast("pytest.Session", SimpleNamespace(config=conf, items=items))
    pytest_halves.pytest_collection_finish(session)
    assert out.is_file() == writes
    if writes:
        report = json.loads(out.read_text())
        assert report["half"] == 1
        assert report["tests"] == ["tests/test_b.py::test_x", "z::y"]
        assert set(report["kept"]) | set(report["left"]) == set(FILES)


# --- check -----------------------------------------------------------------------------


def reports(root: Path) -> list[dict[str, Any]]:
    zero, one = walk(root, 0), walk(root, 1)
    return [
        zero.report([f"{n}::test" for n in sorted(zero.kept)]),
        one.report([f"{n}::test" for n in sorted(one.kept)]),
    ]


def test_two_halves_that_add_up_pass(root: Path) -> None:
    assert pytest_halves.check(reports(root)) == []


def test_a_file_both_halves_kept_fails(root: Path) -> None:
    zero, one = reports(root)
    extra = one["kept"][0]
    zero["kept"].append(extra)
    assert pytest_halves.check([zero, one]) == [
        f"{extra}: kept by half 0, not left to it by half 1"
    ]


def test_a_file_neither_half_kept_fails(root: Path) -> None:
    zero, one = reports(root)
    lost = one["kept"].pop()
    assert pytest_halves.check([zero, one]) == [f"{lost}: left to half 1 by half 0, not kept by it"]


def test_a_test_in_both_halves_fails(root: Path) -> None:
    zero, one = reports(root)
    one["tests"].append(zero["tests"][0])
    assert pytest_halves.check([zero, one]) == [f"{zero['tests'][0]}: in both halves"]


def test_a_half_with_no_tests_fails(root: Path) -> None:
    zero, one = reports(root)
    zero["tests"] = []
    assert pytest_halves.check([zero, one]) == ["half 0 collected no tests"]


def test_two_reports_of_the_same_half_fail(root: Path) -> None:
    zero, _ = reports(root)
    assert pytest_halves.check([zero, zero]) == ["the reports are of halves 0 and 0, not 0 and 1"]


def test_main_prints_the_totals(root: Path, capsys: pytest.CaptureFixture[str]) -> None:
    names = []
    for report in reports(root):
        path = root / f"r{report['half']}.json"
        path.write_text(json.dumps(report))
        names.append(str(path))
    assert pytest_halves.main(["check", *names]) == 0
    out = capsys.readouterr().out
    assert out.endswith(
        f"together: {len(FILES)} test files, {len(FILES)} tests, none in both halves\n"
    )


def test_main_fails_on_a_missing_report(root: Path, capsys: pytest.CaptureFixture[str]) -> None:
    assert pytest_halves.main(["check", str(root / "a.json"), str(root / "b.json")]) == 1
    assert "could not be read" in capsys.readouterr().out


def test_main_refuses_a_bad_command_line() -> None:
    assert pytest_halves.main(["check", "one.json"]) == 64

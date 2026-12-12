"""tools/pytest_shards.py: the server's test files split into shards, and the check
that they add up to the whole suite."""

from __future__ import annotations

import json
from pathlib import Path
from types import SimpleNamespace
from typing import Any, cast

import pytest

from tools import pytest_shards

FILES = [
    "tests/test_a.py",
    "tests/test_b.py",
    "tests/sub/test_c.py",
    "tests/deep/er/test_d.py",
    "tests/e_test.py",
] + [f"tests/test_n{n}.py" for n in range(40)]
SHARD_NUMBERS = range(pytest_shards.SHARDS)


@pytest.mark.parametrize("count", [2, 3, 44, 45])
def test_every_test_file_is_in_exactly_one_shard_and_the_shards_are_even(count: int) -> None:
    files = FILES[:count]
    shards = [pytest_shards.shard_files(files, n) for n in SHARD_NUMBERS]
    assert set().union(*shards) == set(files)
    assert sum(len(shard) for shard in shards) == len(files)
    assert max(len(s) for s in shards) - min(len(s) for s in shards) <= 1


def test_the_shard_depends_on_the_paths_and_not_on_their_order_or_repeats() -> None:
    assert pytest_shards.shard_files(FILES, 0) == pytest_shards.shard_files(
        [*reversed(FILES), FILES[0]], 0
    )


# --- the plugin's hooks --------------------------------------------------------------


def config(deselected: list[Any], worker: str | None = None) -> pytest.Config:
    """A stand-in for pytest's config, as an xdist worker's when `worker` is given."""

    def pytest_deselected(items: list[Any]) -> None:  # pytest passes `items` by name
        deselected.extend(items)

    found = SimpleNamespace(hook=SimpleNamespace(pytest_deselected=pytest_deselected))
    if worker is not None:
        found.workerinput = {"workerid": worker}
    return cast("pytest.Config", found)


def collected(files: list[str] = FILES) -> list[Any]:
    return [SimpleNamespace(nodeid=f"{name}::test_{n}") for name in files for n in (1, 2)]


@pytest.mark.parametrize("value", [str(pytest_shards.SHARDS), "-1", "one", ""])
def test_a_bad_shard_stops_the_run(monkeypatch: pytest.MonkeyPatch, value: str) -> None:
    monkeypatch.setenv(pytest_shards.SHARD, value)
    with pytest.raises(pytest.UsageError):
        pytest_shards.pytest_configure(config([]))


def test_without_a_shard_nothing_is_deselected(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv(pytest_shards.SHARD, raising=False)
    deselected: list[Any] = []
    items = collected()
    pytest_shards.pytest_configure(config(deselected))
    pytest_shards.pytest_collection_modifyitems(config(deselected), items)
    assert len(items) == 2 * len(FILES)
    assert deselected == []


def test_a_shard_keeps_whole_files_and_deselects_the_rest(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(pytest_shards.SHARD, "1")
    deselected: list[Any] = []
    items = collected()
    pytest_shards.pytest_collection_modifyitems(config(deselected), items)
    kept = pytest_shards.shard_files(FILES, 1)
    assert [i.nodeid for i in items] == [
        i.nodeid for i in collected() if i.nodeid.split("::")[0] in kept
    ]
    assert len(items) + len(deselected) == 2 * len(FILES)


@pytest.mark.parametrize(("worker", "writes"), [(None, True), ("gw0", True), ("gw1", False)])
def test_the_report_comes_from_one_process(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, worker: str | None, writes: bool
) -> None:
    out = tmp_path / "report.json"
    monkeypatch.setenv(pytest_shards.SHARD, "1")
    monkeypatch.setenv(pytest_shards.REPORT, str(out))
    conf = config([], worker)
    items = collected()
    pytest_shards.pytest_collection_modifyitems(conf, items)
    session = cast("pytest.Session", SimpleNamespace(config=conf, items=items))
    pytest_shards.pytest_collection_finish(session)
    assert out.is_file() == writes
    if writes:
        report = json.loads(out.read_text())
        assert report["shard"] == 1
        assert report["tests"] == sorted(i.nodeid for i in items)
        assert set(report["kept"]) | set(report["left"]) == set(FILES)
        assert not set(report["kept"]) & set(report["left"])


# --- check -----------------------------------------------------------------------------


def reports() -> list[dict[str, Any]]:
    found = []
    for n in SHARD_NUMBERS:
        kept = pytest_shards.shard_files(FILES, n)
        found.append(
            {
                "shard": n,
                "kept": sorted(kept),
                "left": sorted(set(FILES) - kept),
                "tests": [f"{name}::test" for name in sorted(kept)],
            }
        )
    return found


def test_shards_that_add_up_pass() -> None:
    assert pytest_shards.check(reports()) == []


def test_a_file_two_shards_kept_fails() -> None:
    zero, one = reports()
    extra = one["kept"][0]
    zero["kept"].append(extra)
    assert f"{extra}: kept by 2 shards, not 1" in pytest_shards.check([zero, one])


def test_a_file_no_shard_kept_fails() -> None:
    zero, one = reports()
    lost = one["kept"].pop()
    assert f"{lost}: kept by 0 shards, not 1" in pytest_shards.check([zero, one])


def test_a_test_in_two_shards_fails() -> None:
    zero, one = reports()
    one["tests"].append(zero["tests"][0])
    assert pytest_shards.check([zero, one]) == [f"{zero['tests'][0]}: in 2 shards"]


def test_a_shard_with_no_tests_fails() -> None:
    zero, one = reports()
    zero["tests"] = []
    assert pytest_shards.check([zero, one]) == ["shard 0 collected no tests"]


def test_uneven_shards_fail() -> None:
    zero, one = reports()
    for name in one["kept"][:2]:
        one["kept"].remove(name)
        zero["kept"].append(name)
    assert pytest_shards.check([zero, one])[-1].startswith("uneven shards: ")


def test_two_reports_of_the_same_shard_fail() -> None:
    zero, _ = reports()
    assert pytest_shards.check([zero, zero]) == ["the reports are of shards [0, 0], not [0, 1]"]


def test_main_prints_the_totals(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    names = []
    for report in reports():
        path = tmp_path / f"r{report['shard']}.json"
        path.write_text(json.dumps(report))
        names.append(str(path))
    assert pytest_shards.main(["check", *names]) == 0
    out = capsys.readouterr().out
    assert out.endswith(
        f"together: {len(FILES)} test files, {len(FILES)} tests, none in two shards\n"
    )


def test_main_fails_on_a_missing_report(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    assert pytest_shards.main(["check", str(tmp_path / "a.json")]) == 1
    assert "could not be read" in capsys.readouterr().out


def test_main_refuses_a_bad_command_line() -> None:
    assert pytest_shards.main(["check"]) == 64

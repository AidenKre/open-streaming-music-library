"""tools/pyright_baseline.py with pyright faked: what it counts and when it fails."""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest

from tools import pyright_baseline

APP = "backend/app/a.py"
OTHER = "backend/app/b.py"


class Pyright:
    """A fake pyright: it answers what the test says and records how it was run."""

    def __init__(self, root: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.root = root.resolve()
        self.diagnostics: list[dict] = []
        self.stdout: str | None = None
        self.calls: list[tuple[list[str], Path]] = []
        (self.root / "backend").mkdir()
        (self.root / "tools").mkdir()
        monkeypatch.setattr(
            pyright_baseline,
            "subprocess",
            SimpleNamespace(run=self._run, DEVNULL=subprocess.DEVNULL),
        )

    def _run(self, argv: list[str], cwd: Path, **_: object) -> subprocess.CompletedProcess[str]:
        self.calls.append((argv, cwd))
        out = self.stdout
        if out is None:
            out = json.dumps({"generalDiagnostics": self.diagnostics})
        return subprocess.CompletedProcess(argv, 1, stdout=out, stderr="")

    def error(self, path: str, rule: str | None = "reportArgumentType", n: int = 1) -> None:
        for _ in range(n):
            item = {"file": str(self.root / path), "severity": "error", "message": "m"}
            self.diagnostics.append({**item, **({"rule": rule} if rule else {})})

    def baseline(self, entries: dict[str, dict[str, int]]) -> None:
        (self.root / pyright_baseline.BASELINE).write_text(json.dumps(entries))

    def saved(self) -> dict[str, dict[str, int]]:
        return json.loads((self.root / pyright_baseline.BASELINE).read_text())

    def main(self, *args: str) -> int:
        return pyright_baseline.main(list(args), self.root)


@pytest.fixture
def pyright(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Pyright:
    return Pyright(tmp_path, monkeypatch)


def out(capsys: pytest.CaptureFixture[str]) -> str:
    return capsys.readouterr().out


def test_the_counts_equal_to_the_baseline_pass(
    pyright: Pyright, capsys: pytest.CaptureFixture[str]
) -> None:
    pyright.error(APP, n=3)
    pyright.error(APP, "reportCallIssue")
    pyright.baseline({APP: {"reportArgumentType": 3, "reportCallIssue": 1}})
    assert pyright.main() == pyright_baseline.OK
    assert out(capsys) == ""


def test_a_rule_the_baseline_lacks_for_the_file_fails(
    pyright: Pyright, capsys: pytest.CaptureFixture[str]
) -> None:
    pyright.error(APP, "reportCallIssue", n=2)
    pyright.baseline({APP: {"reportArgumentType": 1}, OTHER: {"reportCallIssue": 2}})
    assert pyright.main() == pyright_baseline.PROBLEMS
    assert out(capsys) == (
        "pyright errors beyond the baseline:\n"
        "backend/app/a.py: reportCallIssue x2, not in the baseline\n"
    )


def test_a_file_the_baseline_lacks_fails(
    pyright: Pyright, capsys: pytest.CaptureFixture[str]
) -> None:
    pyright.error(OTHER)
    pyright.baseline({APP: {"reportArgumentType": 1}})
    assert pyright.main() == pyright_baseline.PROBLEMS
    assert "backend/app/b.py: reportArgumentType x1, not in the baseline" in out(capsys)


def test_a_missing_baseline_allows_nothing(
    pyright: Pyright, capsys: pytest.CaptureFixture[str]
) -> None:
    pyright.error(APP)
    assert pyright.main() == pyright_baseline.PROBLEMS
    assert "not in the baseline" in out(capsys)


def test_a_raised_count_fails(pyright: Pyright, capsys: pytest.CaptureFixture[str]) -> None:
    pyright.error(APP, n=4)
    pyright.baseline({APP: {"reportArgumentType": 3}})
    assert pyright.main() == pyright_baseline.PROBLEMS
    assert out(capsys) == (
        "pyright errors beyond the baseline:\n"
        "backend/app/a.py: reportArgumentType x4, the baseline allows 3\n"
    )


def test_a_lowered_count_passes_and_asks_for_a_refresh(
    pyright: Pyright, capsys: pytest.CaptureFixture[str]
) -> None:
    pyright.error(APP)
    pyright.baseline({APP: {"reportArgumentType": 3}, OTHER: {"reportCallIssue": 1}})
    assert pyright.main() == pyright_baseline.OK
    text = out(capsys)
    assert text.startswith("2 counts are below the baseline; refresh tools/pyright_baseline.json")
    assert "pyright_baseline.py --write" in text


def test_only_errors_are_counted(pyright: Pyright, capsys: pytest.CaptureFixture[str]) -> None:
    for severity in ("warning", "information"):
        pyright.diagnostics.append({"file": str(pyright.root / APP), "severity": severity})
    assert pyright.main() == pyright_baseline.OK
    assert out(capsys) == ""


def test_an_error_without_a_rule_is_counted_under_its_own_name(pyright: Pyright) -> None:
    pyright.error(APP, None)
    pyright.baseline({APP: {pyright_baseline.NO_RULE: 1}})
    assert pyright.main() == pyright_baseline.OK


def test_a_long_list_of_problems_is_cut(
    pyright: Pyright, capsys: pytest.CaptureFixture[str]
) -> None:
    for number in range(pyright_baseline.MAX_SHOWN + 3):
        pyright.error(f"backend/app/f{number:02}.py")
    assert pyright.main() == pyright_baseline.PROBLEMS
    lines = out(capsys).splitlines()
    assert len(lines) == pyright_baseline.MAX_SHOWN + 2
    assert lines[-1] == "... 3 more"


def test_files_named_on_the_command_line_limit_what_is_compared(
    pyright: Pyright, capsys: pytest.CaptureFixture[str]
) -> None:
    pyright.error(APP, n=2)
    pyright.baseline({APP: {"reportArgumentType": 2}, OTHER: {"reportCallIssue": 5}})
    assert pyright.main(str(pyright.root / APP)) == pyright_baseline.OK
    argv, cwd = pyright.calls[0]
    assert argv == [
        sys.executable,
        "-m",
        "pyright",
        "--outputjson",
        "-p",
        "pyproject.toml",
        str(pyright.root / APP),
    ]
    assert cwd == pyright.root / "backend"
    assert out(capsys) == ""


def test_a_named_file_that_is_clean_now_counts_as_lowered(
    pyright: Pyright, capsys: pytest.CaptureFixture[str]
) -> None:
    pyright.baseline({APP: {"reportArgumentType": 2}, OTHER: {"reportCallIssue": 5}})
    assert pyright.main(str(pyright.root / APP)) == pyright_baseline.OK
    assert out(capsys).startswith("1 counts are below the baseline")


def test_a_folder_names_the_files_below_it(
    pyright: Pyright, capsys: pytest.CaptureFixture[str]
) -> None:
    pyright.error(OTHER)
    assert pyright.main(str(pyright.root / "backend/app")) == pyright_baseline.PROBLEMS
    assert "backend/app/b.py" in out(capsys)


def test_write_records_the_counts_of_a_whole_run(
    pyright: Pyright, capsys: pytest.CaptureFixture[str]
) -> None:
    pyright.error(OTHER, "reportCallIssue")
    pyright.error(APP, n=2)
    pyright.baseline({"backend/app/gone.py": {"reportCallIssue": 1}})
    assert pyright.main("--write") == pyright_baseline.OK
    assert pyright.saved() == {APP: {"reportArgumentType": 2}, OTHER: {"reportCallIssue": 1}}
    assert out(capsys) == "2 entries written\n"
    assert pyright.main() == pyright_baseline.OK


def test_write_takes_no_paths(pyright: Pyright) -> None:
    with pytest.raises(SystemExit) as stopped:
        pyright.main("--write", "app/a.py")
    assert stopped.value.code == 2


@pytest.mark.parametrize("stdout", ["", "Traceback: boom", "[]", '{"version": "1"}'])
def test_output_that_is_no_report_fails(
    pyright: Pyright, capsys: pytest.CaptureFixture[str], stdout: str
) -> None:
    pyright.stdout = stdout
    pyright.baseline({})
    assert pyright.main() == pyright_baseline.PROBLEMS
    assert out(capsys).startswith("pyright gave no report:")

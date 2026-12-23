"""The admin tool's ``--help`` is useful to an operator who never read the
README: the tool names each group, each group names each command, and each
command's own help says in a sentence what it does."""

import re
from pathlib import Path
from types import ModuleType

import pytest

COMMANDS = [
    ("users", "list"),
    ("users", "reset-password"),
    ("users", "disable"),
    ("users", "enable"),
    ("users", "delete"),
    ("users", "set-storage-limit"),
    ("lastfm", "purge"),
    ("library", "check"),
    ("library", "write-marks"),
]


def _help(capsys: pytest.CaptureFixture[str], *argv: str) -> str:
    from app.cli import main

    assert main([*argv, "--help"]) == 0
    return capsys.readouterr().out


@pytest.mark.parametrize("group", ["users", "lastfm", "library"])
def test_the_tools_help_describes_every_group(
    capsys: pytest.CaptureFixture[str], group: str
) -> None:
    text = _help(capsys)
    assert re.search(rf"^\s+{group}\s+\S", text, re.M), text


@pytest.mark.parametrize("group,command", COMMANDS)
def test_a_groups_help_describes_every_command(
    capsys: pytest.CaptureFixture[str], group: str, command: str
) -> None:
    text = _help(capsys, group)
    assert re.search(rf"^\s+{re.escape(command)}\s+\S", text, re.M), text


@pytest.mark.parametrize("group,command", COMMANDS)
def test_a_commands_help_says_what_it_does(
    capsys: pytest.CaptureFixture[str], group: str, command: str
) -> None:
    paragraphs = [p for p in _help(capsys, group, command).split("\n\n") if p.strip()]
    # After the usage line comes a sentence on what it does, before its arguments.
    assert not paragraphs[1].startswith(("positional arguments", "options")), paragraphs


def test_the_checks_help_says_what_it_does_not_write(capsys: pytest.CaptureFixture[str]) -> None:
    assert "writes no library file and no database row" in _help(capsys, "library", "check")


def _fresh_cli(monkeypatch: pytest.MonkeyPatch, tmp_path: Path, **env: str) -> ModuleType:
    """``app.cli`` imported afresh from an empty folder with the given settings in
    the environment, as an operator's shell with a bad ``.env`` would meet it."""
    import importlib
    import sys

    monkeypatch.chdir(tmp_path)  # no .env here
    for name, value in env.items():
        monkeypatch.setenv(name, value)
    # Removed through monkeypatch with the package's attributes, which the fresh
    # imports overwrite: after the test every later one reads the original modules
    # again, not this test's settings that refuse every read.
    import app as app_package

    for name in ("config", "cli"):
        monkeypatch.setitem(sys.modules, f"app.{name}", sys.modules.get(f"app.{name}"))
        monkeypatch.setattr(app_package, name, getattr(app_package, name, None), raising=False)
        del sys.modules[f"app.{name}"]
    return importlib.import_module("app.cli")


@pytest.mark.parametrize(
    "env",
    [{"STORAGE_LIMIT_DEFAULT_BYTES": "0"}, {"WORK_POOL_SLOTS": ""}],
)
def test_help_works_and_a_bad_setting_gives_one_line(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
    env: dict[str, str],
) -> None:
    import io

    cli = _fresh_cli(monkeypatch, tmp_path, **env)
    assert cli.main(["--help"]) == 0
    assert "users" in capsys.readouterr().out

    out, err = io.StringIO(), io.StringIO()
    assert cli.main(["users", "list"], out=out, err=err) == 2
    lines = err.getvalue().strip().splitlines()
    assert len(lines) == 1, lines
    assert next(iter(env)) in lines[0]
    assert "Traceback" not in err.getvalue()
    assert out.getvalue() == ""


def test_a_refused_rule_over_several_settings_names_them_and_no_empty_name(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    import io

    cli = _fresh_cli(monkeypatch, tmp_path, FP_POSSIBLE="0.95", FP_STRONG="0.9")
    out, err = io.StringIO(), io.StringIO()
    assert cli.main(["users", "list"], out=out, err=err) == 2
    lines = err.getvalue().strip().splitlines()
    assert len(lines) == 1, lines
    assert ". :" not in lines[0]
    assert "fp_possible" in lines[0]
    assert out.getvalue() == ""


def test_a_bad_setting_still_refuses_the_server(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    from pydantic import ValidationError

    _fresh_cli(monkeypatch, tmp_path, STORAGE_LIMIT_DEFAULT_BYTES="0")
    import app.config

    with pytest.raises(ValidationError):
        _ = app.config.settings.app_data_dir


@pytest.mark.parametrize("group,command", [("users", "list"), ("users", "set-storage-limit")])
def test_the_help_of_a_command_that_shows_the_default_limit_says_a_change_needs_a_restart(
    capsys: pytest.CaptureFixture[str], group: str, command: str
) -> None:
    text = " ".join(_help(capsys, group, command).split())
    assert "STORAGE_LIMIT_DEFAULT_BYTES" in text and "restart" in text, text

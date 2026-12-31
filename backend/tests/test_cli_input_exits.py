"""The admin tool's quiet exits: a taken instance lock, Ctrl-C at a prompt and
input that ends (a closed standard input, as under cron or a pipe) each give
one line on standard error and exit code 1, with no traceback and nothing
changed.

The lock and closed-input cases call the real ``app.cli.main`` in-process, with the
real instance lock and the default prompt reading the standard input, so what
reaches its standard error is what an operator sees. Everything lives under the
test's ``tmp_path`` (see ``cli_fixtures``)."""

import io
import sys
from collections.abc import Callable, Sequence
from pathlib import Path
from typing import NoReturn

import pytest

from app.config import Settings
from app.core.instance_lock import acquire_instance_lock
from app.database.database import Database
from tests.cli_fixtures import (
    ADMIN,
    CliResult,
    add_user,
    cli_settings,
    open_server_database,
    run_cli,
    sql,
)
from tests.user_delete_world import World, dump, exists

GOOD_PASSWORD = "a-good-new-password"
# The commands that ask for a confirmation, with the answer that confirms.
CONFIRMING = [(("users", "delete", "Sam"), "Sam"), (("lastfm", "purge"), "purge")]


def _one_line(text: str) -> str:
    assert "Traceback" not in text, text
    lines = text.splitlines()
    assert len(lines) == 1, lines
    return lines[0]


def _unchanged(world: World, before: dict[str, set[tuple]]) -> None:
    assert dump(world.db) == before
    assert all(exists(p) for p in world.files.values())


def _in_process(
    settings: Settings, tmp_path: Path, *argv: str, **answers: Callable[[str], str]
) -> CliResult:
    try:
        return run_cli(settings, tmp_path, *argv, **answers)
    except (KeyboardInterrupt, EOFError) as exc:  # would end the tool with a traceback
        pytest.fail(f"{type(exc).__name__} escaped the tool")


def _raising(exc_type: type[BaseException], after: Sequence[str] = ()) -> Callable[[str], str]:
    """A prompt that returns ``after`` answers in turn, then raises."""
    answers = list(after)

    def ask(text: str) -> str:
        if answers:
            return answers.pop(0)
        raise exc_type()

    return ask


# --- a taken lock ---------------------------------------------------------------------


@pytest.mark.parametrize(
    "argv,done",
    [(CONFIRMING[0][0], "deleted"), (CONFIRMING[1][0], "purged")],
    ids=["users-delete", "lastfm-purge"],
)
def test_a_taken_lock_prints_one_line_and_exits_1(
    user_delete_world: World, tmp_path: Path, argv: tuple[str, ...], done: str
) -> None:
    before = dump(user_delete_world.db)
    lock = acquire_instance_lock(user_delete_world.settings.app_data_dir)
    try:
        result = _in_process(user_delete_world.settings, tmp_path, *argv)
    finally:
        lock.release()

    assert result.code == 1
    lock_path = Path(user_delete_world.settings.app_data_dir).resolve() / "osml.lock"
    assert _one_line(result.err) == (
        f"Another OSML process is using this data folder (it holds {lock_path}): a running "
        "server, or an admin command that is still working. Stop it or wait for it to finish, "
        f"then run the command again; nothing was {done}."
    )
    assert result.out == ""
    _unchanged(user_delete_world, before)


# --- input that ends at a confirmation ------------------------------------------------


class _ClosedInput(io.StringIO):
    """A standard input that has ended, recording each read."""

    def __init__(self) -> None:
        super().__init__("")
        self.reads = 0

    def readline(self, *args: int) -> str:
        self.reads += 1
        return super().readline(*args)


@pytest.mark.parametrize(
    "argv", [argv for argv, _ in CONFIRMING], ids=["users-delete", "lastfm-purge"]
)
def test_a_closed_standard_input_at_the_confirmation_deletes_nothing(
    user_delete_world: World,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    argv: tuple[str, ...],
) -> None:
    before = dump(user_delete_world.db)
    closed = _ClosedInput()
    monkeypatch.setattr(sys, "stdin", closed)

    result = _in_process(user_delete_world.settings, tmp_path, *argv)

    assert closed.reads == 1  # the default prompt did read the standard input
    assert result.code == 1
    assert "nothing was deleted" in _one_line(result.err)
    _unchanged(user_delete_world, before)
    acquire_instance_lock(user_delete_world.settings.app_data_dir).release()  # the lock was let go


@pytest.mark.parametrize("exc_type", [KeyboardInterrupt, EOFError], ids=["ctrl-c", "end-of-input"])
@pytest.mark.parametrize("argv,_answer", CONFIRMING, ids=["users-delete", "lastfm-purge"])
def test_no_answer_at_the_confirmation_deletes_nothing(
    user_delete_world: World,
    tmp_path: Path,
    argv: tuple[str, ...],
    _answer: str,
    exc_type: type[BaseException],
) -> None:
    before = dump(user_delete_world.db)

    result = _in_process(user_delete_world.settings, tmp_path, *argv, confirm=_raising(exc_type))

    assert result.code == 1
    assert "nothing was deleted" in _one_line(result.err)
    _unchanged(user_delete_world, before)
    acquire_instance_lock(user_delete_world.settings.app_data_dir).release()  # the lock was let go


# --- Ctrl-C or end of input at a password prompt --------------------------------------


@pytest.fixture
def sam(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> tuple[Settings, Database, int]:
    monkeypatch.chdir(tmp_path)
    settings = cli_settings(tmp_path)
    db = open_server_database(settings)
    add_user(db, ADMIN, master=True)
    uid = add_user(db, "Sam")
    return settings, db, uid


@pytest.mark.parametrize("answered", [0, 1], ids=["first-prompt", "repeat-prompt"])
@pytest.mark.parametrize("exc_type", [KeyboardInterrupt, EOFError], ids=["ctrl-c", "end-of-input"])
def test_no_answer_at_a_password_prompt_changes_nothing(
    sam: tuple[Settings, Database, int],
    tmp_path: Path,
    exc_type: type[BaseException],
    answered: int,
) -> None:
    settings, db, uid = sam
    before = sql(db, "SELECT password_hash FROM users WHERE id = ?", (uid,))

    result = _in_process(
        settings,
        tmp_path,
        "users",
        "reset-password",
        "Sam",
        prompt=_raising(exc_type, after=[GOOD_PASSWORD] * answered),
    )

    assert result.code == 1
    assert "not changed" in _one_line(result.err)
    assert result.out == ""
    assert sql(db, "SELECT password_hash FROM users WHERE id = ?", (uid,)) == before


@pytest.mark.parametrize(
    "argv",
    [("library", "check"), ("users", "list"), ("users", "delete", "Sam")],
    ids=["library-check", "users-list", "users-delete"],
)
def test_ctrl_c_during_the_schema_check_ends_in_one_line(
    user_delete_world: World,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    argv: tuple[str, ...],
) -> None:
    # The check can copy the whole database when its -wal has no -shm: it can take a while.
    from app.database.database import Database

    def interrupted(self: Database) -> NoReturn:
        raise KeyboardInterrupt

    monkeypatch.setattr(Database, "require_current_schema", interrupted)
    before = dump(user_delete_world.db)

    result = _in_process(user_delete_world.settings, tmp_path, *argv, confirm=lambda text: "Sam")

    assert result.code == 1
    assert _one_line(result.err) == "Stopped before anything was done."
    _unchanged(user_delete_world, before)

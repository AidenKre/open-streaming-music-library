"""``users set-storage-limit <name> <size>``: a size is stored as the user's own limit
in whole bytes, through ``Database.set_storage_limit``; zero, an unreadable value, a
missing argument and an unknown user store nothing."""

import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.config import Settings
from app.core.byte_sizes import SizeTooLarge, format_bytes, parse_size
from app.core.instance_lock import acquire_instance_lock
from app.database.database import Database
from tests.cli_fixtures import (
    ADMIN,
    add_track,
    add_user,
    cli_settings,
    cli_test_settings,  # noqa: F401
    run_cli,
    sql,
)
from tests.rows import must

GIB = 1024**3
DEFAULT = 100 * GIB


@pytest.fixture
def db(cli_admin_db: Database) -> Database:
    return cli_admin_db


NOT_A_LIMIT = (
    "Not a storage limit: '{value}'. Give a size such as 200G or 750M, none, or default. "
    "Nothing was changed."
)
ZERO = (
    "A limit of zero would refuse every upload. Give a size, none for no limit, or default. "
    "Nothing was changed."
)


def _stored(db: Database, uid: int) -> tuple[object, object]:
    user = must(db.get_user(uid))
    return user["storage_limit_kind"], user["storage_limit_bytes"]


@pytest.mark.parametrize(
    "value,nbytes",
    [
        ("200G", 200 * GIB),
        ("1.5T", int(1.5 * 1024**4)),
        ("750M", 750 * 1024**2),
        ("123456", 123456),
    ],
)
def test_a_size_is_stored_as_bytes_for_that_user_only(
    db: Database, settings: Settings, tmp_path: Path, value: str, nbytes: int
) -> None:
    alice = add_user(db, "alice")
    bob = add_user(db, "bob")

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", value)

    assert result.code == 0, result.err
    assert _stored(db, alice) == ("bytes", nbytes)
    assert _stored(db, bob) == ("default", None)
    assert result.out == (
        f"alice: limit {format_bytes(nbytes)}, {format_bytes(0)} in the library, "
        f"{format_bytes(0)} waiting\n"
    )
    assert result.err == ""


def test_200g_is_214748364800_bytes(db: Database, settings: Settings, tmp_path: Path) -> None:
    alice = add_user(db, "alice")

    run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "200G")

    assert _stored(db, alice) == ("bytes", 214748364800)


@pytest.mark.parametrize("value", ["0", "0G", "0.4"])
def test_zero_is_refused_with_nothing_stored(
    db: Database, settings: Settings, tmp_path: Path, value: str
) -> None:
    alice = add_user(db, "alice")

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", value)

    assert result.code == 2
    assert result.err.strip() == ZERO
    assert result.out == ""
    assert _stored(db, alice) == ("default", None)


@pytest.mark.parametrize("value", ["-1", "abc", "10GB"])
def test_an_unreadable_value_is_refused_with_nothing_stored(
    db: Database, settings: Settings, tmp_path: Path, value: str
) -> None:
    alice = add_user(db, "alice")

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", value)

    assert result.code == 2
    assert result.err.strip() == NOT_A_LIMIT.format(value=value)
    assert result.out == ""
    assert _stored(db, alice) == ("default", None)


@pytest.mark.parametrize("value", ["9000000T", "9223372036854775808"])
def test_a_limit_too_large_to_store_is_refused_with_nothing_stored(
    db: Database, settings: Settings, tmp_path: Path, value: str
) -> None:
    alice = add_user(db, "alice")

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", value)

    assert result.code == 2
    assert result.err.strip() == NOT_A_LIMIT.format(value=value)
    assert "Traceback" not in result.err
    assert result.out == ""
    assert _stored(db, alice) == ("default", None)


def test_a_value_of_thousands_of_digits_is_too_large_not_zero() -> None:
    with pytest.raises(SizeTooLarge):
        parse_size("1" * 5000)


def test_a_value_of_thousands_of_digits_is_not_called_a_limit_of_zero(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    alice = add_user(db, "alice")
    value = "1" * 5000

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", value)

    assert result.code == 2
    assert "A limit of zero" not in result.err
    assert result.err.strip() == NOT_A_LIMIT.format(value=value)
    assert result.out == ""
    assert _stored(db, alice) == ("default", None)


def test_the_largest_storable_limit_is_accepted(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    alice = add_user(db, "alice")

    result = run_cli(
        settings, tmp_path, "users", "set-storage-limit", "alice", "9223372036854775807"
    )

    assert result.code == 0, result.err
    assert _stored(db, alice) == ("bytes", 2**63 - 1)


def test_a_user_removed_before_the_write_is_the_unknown_user_refusal(
    db: Database, settings: Settings, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    add_user(db, "alice")
    monkeypatch.setattr(type(db), "set_storage_limit", lambda self, *a, **k: False)

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "200G")

    assert result.code == 1
    assert result.err.strip() == "No user named 'alice'"
    assert result.out == ""


def test_a_missing_value_is_a_usage_error(db: Database, settings: Settings, tmp_path: Path) -> None:
    alice = add_user(db, "alice")

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice")

    assert result.code == 2
    assert result.err.startswith("usage:")
    assert _stored(db, alice) == ("default", None)


def test_an_unknown_user_exits_1_with_the_existing_line(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "nobody", "200G")

    assert result.code == 1
    assert result.err.strip() == "No user named 'nobody'"


def test_the_command_writes_while_the_server_holds_the_instance_lock(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    alice = add_user(db, "alice")
    lock = acquire_instance_lock(settings.app_data_dir)
    try:
        result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "200G")
    finally:
        lock.release()

    assert result.code == 0, result.err
    usage = db.owner_usage(owner_id=alice, default_limit_bytes=DEFAULT)
    assert usage.limit_bytes == 200 * GIB


def test_none_stores_the_kind_none_with_no_bytes(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    alice = add_user(db, "alice")
    run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "200G")

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "none")

    assert result.code == 0, result.err
    assert _stored(db, alice) == ("none", None)
    assert result.out == (
        f"alice: limit none, {format_bytes(0)} in the library, {format_bytes(0)} waiting\n"
    )


def test_default_after_a_size_stores_the_kind_default_and_names_the_default(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    alice = add_user(db, "alice")
    run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "200G")

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "default")

    assert result.code == 0, result.err
    assert _stored(db, alice) == ("default", None)
    assert result.out == (
        f"alice: limit {format_bytes(DEFAULT)} (default), {format_bytes(0)} in the library, "
        f"{format_bytes(0)} waiting\n"
    )


def test_default_for_a_user_never_set_succeeds_the_same(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    alice = add_user(db, "alice")

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "default")

    assert result.code == 0, result.err
    assert _stored(db, alice) == ("default", None)
    assert result.out.startswith(f"alice: limit {format_bytes(DEFAULT)} (default), ")


def test_default_says_none_when_the_server_default_is_no_limit(
    db: Database, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.chdir(tmp_path)
    settings = cli_settings(tmp_path, storage_limit_default_bytes=None)
    alice = add_user(db, "alice")

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "default")

    assert result.code == 0, result.err
    assert _stored(db, alice) == ("default", None)
    assert result.out == (
        f"alice: limit none (default), {format_bytes(0)} in the library, "
        f"{format_bytes(0)} waiting\n"
    )


@pytest.mark.parametrize(
    "value,stored",
    [("200G", ("bytes", 200 * GIB)), ("none", ("none", None)), ("default", ("default", None))],
)
def test_the_command_works_for_the_master_admin(
    db: Database,
    settings: Settings,
    tmp_path: Path,
    value: str,
    stored: tuple[str, int | None],
) -> None:
    admin = must(db.get_user_by_username_key(ADMIN))["id"]
    if value == "default":
        run_cli(settings, tmp_path, "users", "set-storage-limit", ADMIN, "1G")

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", ADMIN, value)

    assert result.code == 0, result.err
    assert _stored(db, admin) == stored
    assert result.out.startswith(f"{ADMIN}: limit ")


def test_unknown_sizes_are_said_to_be_at_least_not_the_whole_library(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    alice = add_user(db, "alice")
    known = add_track(db, settings, alice, title="Known", track_number=1)
    unknown = add_track(db, settings, alice, title="Unknown", track_number=2)
    sql(db, "UPDATE tracks SET file_size = 1024 WHERE file_path = ?", (str(known.file_path),))
    sql(db, "UPDATE tracks SET file_size = NULL WHERE file_path = ?", (str(unknown.file_path),))

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "1G")

    assert result.code == 0, result.err
    assert result.out == (
        f"alice: limit {format_bytes(GIB)}, at least {format_bytes(1024)} in the library "
        f"(1 track of unknown size), {format_bytes(0)} waiting\n"
    )


def test_several_unknown_sizes_are_counted_in_the_plural(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    alice = add_user(db, "alice")
    add_track(db, settings, alice, title="One", track_number=1)
    add_track(db, settings, alice, title="Two", track_number=2)
    sql(db, "UPDATE tracks SET file_size = NULL")

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "1G")

    assert result.code == 0, result.err
    assert result.out == (
        f"alice: limit {format_bytes(GIB)}, at least {format_bytes(0)} in the library "
        f"(2 tracks of unknown size), {format_bytes(0)} waiting\n"
    )


def _raise(error: Exception) -> Callable[..., NoReturn]:
    def fail(self: Database, *args: object, **kwargs: object) -> NoReturn:
        raise error

    return fail


def test_a_busy_database_says_nothing_was_changed(
    db: Database, settings: Settings, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    add_user(db, "alice")
    monkeypatch.setattr(
        type(db), "set_storage_limit", _raise(sqlite3.OperationalError("database is locked"))
    )

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "200G")

    assert result.code == 1
    assert result.err.strip() == (
        "The database is busy (database is locked); nothing was changed. Run the command again."
    )
    assert result.out == ""


def test_a_write_that_fails_otherwise_says_nothing_was_changed(
    db: Database, settings: Settings, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    add_user(db, "alice")
    monkeypatch.setattr(
        type(db), "set_storage_limit", _raise(sqlite3.OperationalError("disk I/O error"))
    )

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "200G")

    assert result.code == 1
    assert result.err.strip() == (
        "The database could not be written (disk I/O error); nothing was changed."
    )
    assert result.out == ""


def test_a_usage_read_that_fails_after_the_write_says_the_limit_was_changed(
    db: Database, settings: Settings, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    alice = add_user(db, "alice")
    monkeypatch.setattr(
        type(db), "owner_usage", _raise(sqlite3.OperationalError("database is locked"))
    )

    result = run_cli(settings, tmp_path, "users", "set-storage-limit", "alice", "200G")

    assert result.code == 0
    assert result.out == (
        "alice: the limit was changed; the usage could not be read now (database is locked).\n"
    )
    assert _stored(db, alice) == ("bytes", 200 * GIB)


def test_the_help_says_the_limit_refuses_uploads_from_the_app_only(
    capsys: pytest.CaptureFixture[str],
) -> None:
    from app.cli import main

    assert main(["users", "set-storage-limit", "--help"]) == 0

    text = " ".join(capsys.readouterr().out.split())
    assert (
        "Set a user's storage limit for uploads from the app: a size such as 200G, none, or "
        "default. Files in the user's import folder count toward it but are never refused for "
        "it. The default is STORAGE_LIMIT_DEFAULT_BYTES in this tool's settings; the running "
        "server uses a changed value only after a restart."
    ) in text

"""A database at any other schema version is refused, untouched.

The server opens exactly the schema version ``init.sql`` creates. A file at
another ``user_version`` (a database from before the version reset, one
written by a later server, or tables with no version at all) is refused
through a read-only version check that runs before any pragma or write, so
the refused file and its ``-wal`` keep their exact bytes and mtime, and a file
without a ``-wal`` gains no sidecar. Startup raises instead of serving; the
admin tool's check (``require_current_schema``) refuses the same way.

The sentences for a refused version are pinned whole in
``test_the_refusal_sentences``.
"""

import hashlib
import os
import sqlite3
import tempfile
from pathlib import Path
from typing import NoReturn

import pytest
from fastapi.testclient import TestClient

from app.database.database import (
    Database,
    DatabaseContext,
)
from app.database.schema import (
    DatabaseMissing,
    DatabaseUnreadable,
    SchemaVersionRefused,
)
from tests.conftest import ConfigureApp
from tests.schema_fixtures import (
    FIXTURES,
    INIT_SQL,
    PRE_RESET_VERSION,
    REFUSED_VERSIONS,
    make_database_at,
    make_pre_reset_database,
    open_database,
    user_version,
)
from tests.sqlite_helpers import sqlite_error

# A fixed, clearly-past mtime: any write by the refusal path would move it.
_PAST_NS = 1_000_000_000_000_000_000
LATEST = Database.LATEST_SCHEMA_VERSION


def _database(path: Path) -> Database:
    return Database(DatabaseContext(database_path=path, init_sql_path=INIT_SQL))


def _snapshot(path: Path) -> tuple[bytes, int, list[str]]:
    os.utime(path, ns=(_PAST_NS, _PAST_NS))
    return path.read_bytes(), path.stat().st_mtime_ns, sorted(os.listdir(path.parent))


def _assert_untouched(path: Path, before: tuple[bytes, int, list[str]]) -> None:
    data, mtime, listing = before
    assert path.read_bytes() == data
    assert path.stat().st_mtime_ns == mtime
    assert sorted(os.listdir(path.parent)) == listing


# --- the words ----------------------------------------------------------------------------------


@pytest.mark.parametrize(
    "found,latest,minimum,sentence",
    [
        # One or more steps behind a server that has steps: only the admin tool says this.
        (
            1,
            2,
            1,
            "This database is at schema 1; start the server once to upgrade it to schema 2, "
            "then run this command again.",
        ),
        # A version below the oldest one the server upgrades from,
        (
            0,
            1,
            1,
            "This database has schema 0; this server reads schema 1. Back it up and start "
            "with a fresh APP_DATA_DIR.",
        ),
        # above the latest version,
        (
            17,
            1,
            1,
            "This database has schema 17; this server reads schema 1. A newer server made "
            "it: start that version again.",
        ),
        # and both on a server that has steps.
        (
            1,
            3,
            2,
            "This database has schema 1; this server reads schema 3. Back it up and start "
            "with a fresh APP_DATA_DIR.",
        ),
        (
            4,
            3,
            2,
            "This database has schema 4; this server reads schema 3. A newer server made "
            "it: start that version again.",
        ),
    ],
    ids=[
        "behind-a-server-with-steps",
        "below-the-window",
        "above-the-window",
        "below-the-window-of-a-server-with-steps",
        "above-the-window-of-a-server-with-steps",
    ],
)
def test_the_refusal_sentences(found: int, latest: int, minimum: int, sentence: str) -> None:
    refused = SchemaVersionRefused(found, latest, minimum)

    assert str(refused) == sentence
    assert refused.found_version == found


def test_a_refused_file_is_told_this_servers_own_version(tmp_path: Path) -> None:
    """The supported number in the sentence is ``LATEST_SCHEMA_VERSION``, the
    number this server reads, whatever version the file has."""
    path = tmp_path / "database.db"
    make_pre_reset_database(path)

    with pytest.raises(SchemaVersionRefused) as refused:
        _database(path).initialize()

    assert str(refused.value) == (
        f"This database has schema {PRE_RESET_VERSION}; this server reads schema "
        f"{Database.LATEST_SCHEMA_VERSION}. A newer server made it: start that version again."
    )


# --- another version, at start-up ---------------------------------------------------------------


@pytest.mark.parametrize("version", REFUSED_VERSIONS)
def test_a_database_of_another_version_is_refused_untouched(tmp_path: Path, version: int) -> None:
    path = tmp_path / "database.db"
    make_database_at(path, version)
    before = _snapshot(path)

    with pytest.raises(SchemaVersionRefused) as refused:
        _database(path).initialize()

    assert refused.value.found_version == version
    _assert_untouched(path, before)


def test_the_pre_reset_database_is_a_real_version_17_file(tmp_path: Path) -> None:
    """What the refusal tests call "17" is a database built from the schema
    file of the last commit before the reset, holding two users' libraries."""
    path = tmp_path / "database.db"
    make_pre_reset_database(path)

    # init.sql at the last commit before the reset, byte for byte.
    frozen = (FIXTURES / "schema_v17.sql").read_bytes()
    assert hashlib.sha256(frozen).hexdigest() == (
        "dcc3623a2aae959a3f224c0b88ebebcbfe6e8baca00e02dfdd2112912b4e8472"
    )
    assert user_version(path) == PRE_RESET_VERSION == 17
    conn = sqlite3.connect(path)
    try:
        assert conn.execute("SELECT count(*) FROM users").fetchone()[0] == 2
        assert conn.execute("SELECT count(*) FROM tracks").fetchone()[0] == 4
        assert conn.execute("SELECT count(*) FROM sqlite_master").fetchone()[0] > 100
    finally:
        conn.close()


def test_unversioned_database_with_tables_is_refused_untouched(tmp_path: Path) -> None:
    path = tmp_path / "database.db"
    conn = sqlite3.connect(path)
    conn.execute("CREATE TABLE not_ours (id INTEGER PRIMARY KEY)")
    conn.commit()
    conn.close()
    before = _snapshot(path)

    with pytest.raises(SchemaVersionRefused) as refused:
        _database(path).initialize()

    assert refused.value.found_version == 0
    _assert_untouched(path, before)


def test_version_is_checked_before_any_write_connection(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The WAL pragma in ``_connection()`` would rewrite a non-WAL header, so
    the refusal must never reach it."""
    path = tmp_path / "database.db"
    make_pre_reset_database(path)

    def _no_write_connection(self: Database, **kwargs: object) -> NoReturn:
        raise AssertionError("_connection() opened before the version check")

    monkeypatch.setattr(Database, "_connection", _no_write_connection)
    with pytest.raises(SchemaVersionRefused):
        _database(path).initialize()


def test_startup_raises_on_a_pre_reset_database(
    tmp_path: Path, configure_app: ConfigureApp
) -> None:
    path = tmp_path / "data" / "database" / "database.db"
    make_pre_reset_database(path)
    before = _snapshot(path)
    main = configure_app()

    with pytest.raises(SchemaVersionRefused) as refused, TestClient(main.app):
        pass

    assert refused.value.found_version == PRE_RESET_VERSION
    _assert_untouched(path, before)


# --- write-ahead-log files ------------------------------------------------------------------------


def _without_wal_sidecars(path: Path) -> None:
    """Leave a WAL-mode file the way a clean shutdown does on Linux: fully
    checkpointed, with no ``-wal``/``-shm`` next to it."""
    conn = sqlite3.connect(path)
    try:
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    finally:
        conn.close()
    for suffix in ("-wal", "-shm"):
        Path(f"{path}{suffix}").unlink(missing_ok=True)


def test_wal_mode_database_of_another_version_without_sidecars_is_refused_untouched(
    tmp_path: Path,
) -> None:
    path = tmp_path / "database.db"
    make_pre_reset_database(path)
    _without_wal_sidecars(path)
    before = _snapshot(path)

    with pytest.raises(SchemaVersionRefused) as refused:
        _database(path).initialize()

    assert refused.value.found_version == PRE_RESET_VERSION
    _assert_untouched(path, before)


# A server stopped uncleanly leaves a -wal next to the file, with or without its
# -shm index. The refusal leaves the file and its -wal untouched.

# Neither the main file's 17 nor a version the server opens, whatever the latest is.
_ONLY_IN_THE_WAL = max(LATEST, PRE_RESET_VERSION) + 4


def _file_whose_wal_holds_its_version(
    tmp_path: Path, *, in_main: int = PRE_RESET_VERSION, in_wal: int = _ONLY_IN_THE_WAL
) -> Path:
    """A WAL-mode database and its sidecars copied while a writer still has
    uncheckpointed frames, the way an unclean shutdown leaves them. ``in_wal``
    lives only in the log, so a reader that skips the log sees ``in_main``."""
    source = tmp_path / "writer" / "database.db"
    make_database_at(source, in_main)
    path = tmp_path / "data" / "database.db"
    path.parent.mkdir()
    conn = sqlite3.connect(source)
    try:
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA wal_autocheckpoint=0")
        conn.execute(f"PRAGMA user_version = {in_wal}")
        conn.commit()
        for suffix in ("", "-wal", "-shm"):
            Path(f"{path}{suffix}").write_bytes(Path(f"{source}{suffix}").read_bytes())
    finally:
        conn.close()
    return path


def _database_and_wal(path: Path) -> list[tuple[bytes, int]]:
    return [
        (member.read_bytes(), member.stat().st_mtime_ns) for member in (path, Path(f"{path}-wal"))
    ]


@pytest.mark.parametrize("index_file", [True, False], ids=["with_shm", "without_shm"])
def test_a_newer_version_that_is_only_in_the_wal_is_read_and_left_there(
    tmp_path: Path, index_file: bool
) -> None:
    path = _file_whose_wal_holds_its_version(tmp_path)
    if not index_file:
        Path(f"{path}-shm").unlink()
    for member in (path, Path(f"{path}-wal")):
        os.utime(member, ns=(_PAST_NS, _PAST_NS))
    before = _database_and_wal(path)

    with pytest.raises(SchemaVersionRefused) as refused:
        _database(path).initialize()

    assert refused.value.found_version == _ONLY_IN_THE_WAL
    assert "start that version again" in str(refused.value)
    assert _database_and_wal(path) == before


def test_a_database_starts_without_a_temporary_folder(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    stopped_cleanly = tmp_path / "clean" / "database.db"
    open_database(stopped_cleanly)
    _without_wal_sidecars(stopped_cleanly)
    # The main file alone would be refused: the current version is in the log.
    killed = _file_whose_wal_holds_its_version(tmp_path, in_main=LATEST + 1, in_wal=LATEST)
    Path(f"{killed}-shm").unlink()
    monkeypatch.setattr(tempfile, "tempdir", str(tmp_path / "no-temporary-folder"))

    assert _database(stopped_cleanly).initialize() is True
    assert _database(killed).initialize() is True


# One friendly, read-only version check, shared by the server and the admin CLI.


def test_non_sqlite_file_is_refused_untouched_with_a_clear_message(tmp_path: Path) -> None:
    path = tmp_path / "database.db"
    path.write_bytes(b"this is a text file, not a database\n" * 200)
    before = _snapshot(path)

    with pytest.raises(DatabaseUnreadable) as refused:
        _database(path).initialize()

    message = str(refused.value)
    assert str(path) in message
    assert "not a SQLite database" in message
    assert "fresh APP_DATA_DIR" in message
    _assert_untouched(path, before)


def _refusal_when_sqlite_raises(
    path: Path, monkeypatch: pytest.MonkeyPatch, sentence: str, code: int
) -> str:
    def connect(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error(sentence, code=code)

    monkeypatch.setattr("app.database.schema.sqlite3.connect", connect)
    with pytest.raises(DatabaseUnreadable) as refused:
        _database(path).require_current_schema()
    return str(refused.value)


@pytest.mark.parametrize(
    ("sentence", "code", "says"),
    [
        ("another sentence", sqlite3.SQLITE_NOTADB, "is not a SQLite database"),
        (
            "malformed: not a database page",
            sqlite3.SQLITE_CORRUPT,
            "cannot be read as a SQLite database",
        ),
    ],
    ids=["not_a_database", "damaged"],
)
def test_sqlites_result_code_says_whether_the_file_is_a_database(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, sentence: str, code: int, says: str
) -> None:
    path = tmp_path / "database.db"
    path.write_bytes(b"x")

    assert f"{path} {says}" in _refusal_when_sqlite_raises(path, monkeypatch, sentence, code)


def test_only_a_damaged_file_is_advised_to_start_over(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = tmp_path / "database.db"
    path.write_bytes(b"x")

    def refusal(sentence: str, code: int) -> str:
        return _refusal_when_sqlite_raises(path, monkeypatch, sentence, code)

    assert refusal("disk I/O error", sqlite3.SQLITE_IOERR_READ) == (
        f"{path} cannot be read (disk I/O error)."
    )
    # An extended result code of a damaged file.
    assert refusal("database disk image is malformed", sqlite3.SQLITE_CORRUPT_INDEX) == (
        f"{path} cannot be read as a SQLite database (database disk image is malformed). "
        "Back it up and start with a fresh APP_DATA_DIR."
    )
    # A folder, which SQLite cannot open either.
    path.unlink()
    path.mkdir()
    assert refusal("unable to open database file", sqlite3.SQLITE_CANTOPEN) == (
        f"{path} cannot be read (unable to open database file)."
    )


def test_require_current_schema_accepts_the_current_version_without_writing(tmp_path: Path) -> None:
    path = tmp_path / "database.db"
    open_database(path)
    for suffix in ("-wal", "-shm"):
        Path(f"{path}{suffix}").unlink(missing_ok=True)
    before = _snapshot(path)

    _database(path).require_current_schema()

    _assert_untouched(path, before)


@pytest.mark.parametrize("version", REFUSED_VERSIONS)
def test_require_current_schema_refuses_other_versions_untouched(
    tmp_path: Path, version: int
) -> None:
    path = tmp_path / "database.db"
    make_database_at(path, version)
    before = _snapshot(path)

    with pytest.raises(SchemaVersionRefused) as refused:
        _database(path).require_current_schema()

    assert refused.value.found_version == version
    _assert_untouched(path, before)


def test_require_current_schema_refuses_a_non_sqlite_file(tmp_path: Path) -> None:
    path = tmp_path / "database.db"
    path.write_bytes(b"garbage" * 1000)

    with pytest.raises(DatabaseUnreadable):
        _database(path).require_current_schema()


def test_require_current_schema_never_creates_a_missing_database(tmp_path: Path) -> None:
    path = tmp_path / "database.db"

    with pytest.raises(DatabaseMissing) as missing:
        _database(path).require_current_schema()

    assert str(path) in str(missing.value)
    assert os.listdir(tmp_path) == []


def test_a_directory_at_the_database_path_is_a_clear_error(tmp_path: Path) -> None:
    path = tmp_path / "database.db"
    path.mkdir()

    with pytest.raises(DatabaseUnreadable) as refused:
        _database(path).require_current_schema()

    assert str(path) in str(refused.value)


# A database file the server's user cannot read is a
# file-system problem, not a damaged database: the refusal says what to check
# instead of "Back it up and start with a fresh APP_DATA_DIR".


def _permissions_hint(path: Path, error: str) -> str:
    return (
        f"{path} cannot be read ({error}). Check the permissions and owner of this file, "
        "its -wal and -shm files and its folder: the user the server runs as must be able "
        "to read and write them."
    )


@pytest.mark.requires_chmod_denial
def test_an_unreadable_database_file_is_refused_with_what_to_check(tmp_path: Path) -> None:
    path = tmp_path / "database.db"
    open_database(path)
    for suffix in ("-wal", "-shm"):
        Path(f"{path}{suffix}").unlink(missing_ok=True)
    os.chmod(path, 0)
    try:
        with pytest.raises(DatabaseUnreadable) as refused:
            _database(path).initialize()
    finally:
        os.chmod(path, 0o600)

    assert str(refused.value) == _permissions_hint(path, "unable to open database file")


@pytest.mark.requires_chmod_denial
def test_an_unreadable_wal_file_is_refused_with_what_to_check(tmp_path: Path) -> None:
    path = _file_whose_wal_holds_its_version(tmp_path)
    Path(f"{path}-shm").unlink()
    wal = Path(f"{path}-wal")
    os.chmod(wal, 0)
    try:
        with pytest.raises(DatabaseUnreadable) as refused:
            _database(path).require_current_schema()
    finally:
        os.chmod(wal, 0o600)

    assert str(refused.value) == _permissions_hint(path, "unable to open database file")


@pytest.mark.requires_chmod_denial
@pytest.mark.parametrize("check", ["require_current_schema", "initialize"])
def test_a_database_in_a_folder_the_server_cannot_search_is_refused_with_what_to_check(
    tmp_path: Path, check: str
) -> None:
    """Looking for the file itself is denied (the folder has no search
    permission). That is the same file-system problem, not a raw error."""
    folder = tmp_path / "database"
    folder.mkdir()
    path = folder / "database.db"
    open_database(path)
    os.chmod(folder, 0)
    try:
        with pytest.raises(DatabaseUnreadable) as refused:
            getattr(_database(path), check)()
    finally:
        os.chmod(folder, 0o700)

    assert str(refused.value) == _permissions_hint(path, f"[Errno 13] Permission denied: '{path}'")


def test_a_directory_at_the_database_path_is_not_advised_to_start_over(tmp_path: Path) -> None:
    path = tmp_path / "database.db"
    path.mkdir()

    with pytest.raises(DatabaseUnreadable) as refused:
        _database(path).require_current_schema()

    # The words in the parentheses are SQLite's own and differ between its versions.
    sqlite_reasons = ("unable to open database file", "disk I/O error")
    assert str(refused.value) in {f"{path} cannot be read ({reason})." for reason in sqlite_reasons}

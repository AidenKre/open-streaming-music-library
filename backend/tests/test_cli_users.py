"""``python -m app.cli users ...``.

Every test runs the CLI in-process against a temporary data dir (see
``tests/cli_fixtures.py``). The CLI loads ``Settings`` without the admin
bootstrap and refuses any schema version but the current one.
"""

import os
from pathlib import Path

import pytest

from app.config import Settings
from app.core.storage_limit import StorageLimitKind
from app.database.database import Database
from app.database.schema import SchemaVersionRefused
from tests.cli_fixtures import (
    ADMIN,
    add_track,
    add_user,
    cli_settings,
    cli_test_settings,  # noqa: F401
    database_file,
    open_server_database,
    run_cli,
    sql,
)
from tests.generated_rows import fill_user
from tests.schema_fixtures import REFUSED_VERSIONS, make_database_at

PAST_NS = 1_000_000_000_000_000_000

LIST_HEADER = (
    "id\tusername\trole\tfolder\tcreated\tdisabled\tdeleting\ttracks\tlibrary_bytes"
    "\tlibrary_sizes_unknown\twaiting_bytes\tlimit_bytes\tlimit_source"
)
DEFAULT_LIMIT = 100 * 1024**3


@pytest.fixture
def db(cli_admin_db: Database) -> Database:
    return cli_admin_db


def _rows(out: str) -> dict[str, dict[str, str]]:
    lines = [line for line in out.splitlines() if line.strip()]
    header = lines[0].split("\t")
    assert "\t".join(header) == LIST_HEADER
    rows = [dict(zip(header, line.split("\t"), strict=False)) for line in lines[1:]]
    return {row["username"]: row for row in rows}


def _snapshot(path: Path) -> tuple[bytes, int]:
    os.utime(path, ns=(PAST_NS, PAST_NS))
    return path.read_bytes(), path.stat().st_mtime_ns


# --- users list ---------------------------------------------------------------


def test_list_shows_every_user_with_flags_folder_dates_and_track_count(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    sam = add_user(db, "Sam", created_at=1_700_000_000)
    alex = add_user(db, "Alex")
    lucky = add_track(db, settings, sam, title="Lucky", track_number=1)
    airbag = add_track(db, settings, sam, title="Airbag", track_number=2)
    planted = lucky.file_path.stat().st_size + airbag.file_path.stat().st_size
    sql(db, "UPDATE users SET disabled_at = 1700000060 WHERE id = ?", (alex,))

    result = run_cli(settings, tmp_path, "users", "list")

    assert result.code == 0, result.err
    rows = _rows(result.out)
    assert set(rows) == {ADMIN, "Sam", "Alex"}
    assert rows[ADMIN]["role"] == "master-admin"
    assert rows["Sam"] == {
        "id": str(sam),
        "username": "Sam",
        "role": "user",
        "folder": "Sam",
        "created": "2023-11-14T22:13:20Z",
        "disabled": "-",
        "deleting": "-",
        "tracks": "2",
        "library_bytes": str(planted),
        "library_sizes_unknown": "0",
        "waiting_bytes": "0",
        "limit_bytes": str(DEFAULT_LIMIT),
        "limit_source": "default",
    }
    assert rows["Alex"]["disabled"] == "2023-11-14T22:14:20Z"
    assert rows["Alex"]["tracks"] == "0"

    # A track whose size is unknown is counted as unknown and adds no bytes.
    sql(db, "UPDATE tracks SET file_size = NULL WHERE file_path = ?", (str(airbag.file_path),))
    rows = _rows(run_cli(settings, tmp_path, "users", "list").out)
    assert rows["Sam"]["tracks"] == "2"
    assert rows["Sam"]["library_sizes_unknown"] == "1"
    assert rows["Sam"]["library_bytes"] == str(lucky.file_path.stat().st_size)


def test_list_shows_the_use_and_the_limit_of_each_user(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    own = add_user(db, "Own")
    unlimited = add_user(db, "Unlimited")
    back = add_user(db, "Back")
    unknown = add_user(db, "Unknown")
    db.set_storage_limit(StorageLimitKind.BYTES, 5000, owner_id=own)
    db.set_storage_limit(StorageLimitKind.NONE, owner_id=unlimited)
    db.set_storage_limit(StorageLimitKind.BYTES, 5000, owner_id=back)
    db.set_storage_limit(StorageLimitKind.DEFAULT, owner_id=back)
    fill_user(db, owner_id=own, tracks=2, size=300, reservations=1)
    for index in range(2):
        sql(
            db,
            "INSERT INTO tracks (uuid_id, file_path, file_path_fold, file_folder_fold, owner_id)"
            " VALUES (?, ?, ?, ?, ?)",
            (f"u{index}", f"/g/{index}.flac", f"/g/{index}.flac", "/g", unknown),
        )
    fill_user(db, owner_id=unknown, tracks=1, size=40)

    rows = _rows(run_cli(settings, tmp_path, "users", "list").out)

    def use(name: str) -> dict[str, str]:
        return {
            key: rows[name][key]
            for key in (
                "library_bytes",
                "library_sizes_unknown",
                "waiting_bytes",
                "limit_bytes",
                "limit_source",
            )
        }

    assert use("Own") == {
        "library_bytes": "600",
        "library_sizes_unknown": "0",
        "waiting_bytes": "300",
        "limit_bytes": "5000",
        "limit_source": "user",
    }
    assert use("Unlimited") == {
        "library_bytes": "0",
        "library_sizes_unknown": "0",
        "waiting_bytes": "0",
        "limit_bytes": "none",
        "limit_source": "user",
    }
    assert use("Back") == {
        "library_bytes": "0",
        "library_sizes_unknown": "0",
        "waiting_bytes": "0",
        "limit_bytes": str(DEFAULT_LIMIT),
        "limit_source": "default",
    }
    assert use("Unknown") == {
        "library_bytes": "40",
        "library_sizes_unknown": "2",
        "waiting_bytes": "0",
        "limit_bytes": str(DEFAULT_LIMIT),
        "limit_source": "default",
    }


def test_list_shows_no_limit_for_a_user_on_a_server_with_no_default(
    db: Database, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.chdir(tmp_path)
    settings = cli_settings(tmp_path, storage_limit_default_bytes=None)
    add_user(db, "Sam")

    rows = _rows(run_cli(settings, tmp_path, "users", "list").out)

    assert rows["Sam"]["limit_bytes"] == "none"
    assert rows["Sam"]["limit_source"] == "default"


def test_list_shows_a_user_being_deleted(db: Database, settings: Settings, tmp_path: Path) -> None:
    sam = add_user(db, "Sam")
    sql(db, "UPDATE users SET deleting_at = 1700000000 WHERE id = ?", (sam,))

    rows = _rows(run_cli(settings, tmp_path, "users", "list").out)

    assert rows["Sam"]["deleting"] == "2023-11-14T22:13:20Z"


def test_list_never_bootstraps_or_renames_the_admin(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Admin env vars present and different: the CLI must not act on them."""
    monkeypatch.chdir(tmp_path)
    settings = cli_settings(
        tmp_path, osml_admin_username="someone-else", osml_admin_password="a-different-password"
    )
    db = open_server_database(settings)
    add_user(db, ADMIN, master=True)
    before = sql(db, "SELECT id, username, password_hash FROM users")

    result = run_cli(settings, tmp_path, "users", "list")

    assert result.code == 0, result.err
    assert sql(db, "SELECT id, username, password_hash FROM users") == before


def test_cli_loads_settings_from_the_environment_without_admin_vars(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """No ``settings`` passed: ``main`` builds ``Settings()`` itself, and works
    with none of the master-admin variables set."""
    monkeypatch.chdir(tmp_path)
    for name in ("OSML_ADMIN_USERNAME", "OSML_ADMIN_PASSWORD", "OSML_ADMIN_PASSWORD_FILE"):
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("APP_DATA_DIR", str(tmp_path / "data"))
    monkeypatch.setenv("MUSIC_LIBRARY_DIR", str(tmp_path / "music"))
    monkeypatch.setenv("IMPORT_DIR", str(tmp_path / "import"))
    monkeypatch.setenv("USER_IMPORT_DIR", str(tmp_path / "import-users"))
    db = open_server_database(cli_settings(tmp_path))
    add_user(db, ADMIN, master=True)
    add_user(db, "Sam")

    import io

    from app.cli import main

    out, err = io.StringIO(), io.StringIO()
    code = main(["users", "list"], out=out, err=err)

    assert code == 0, err.getvalue()
    assert set(_rows(out.getvalue())) == {ADMIN, "Sam"}


# --- schema refusal (every command) ---------------------------------------------

COMMANDS = [
    ("users", "list"),
    ("users", "disable", "Sam"),
    ("users", "enable", "Sam"),
    ("users", "reset-password", "Sam"),
    ("users", "delete", "Sam"),
    ("users", "set-storage-limit", "Sam", "200G"),
    # The operator purge checks the schema first, like delete.
    ("lastfm", "purge"),
    ("work", "status"),
]


@pytest.mark.parametrize("argv", COMMANDS)
def test_every_command_refuses_a_missing_database_and_creates_nothing(
    settings: Settings, tmp_path: Path, argv: tuple[str, ...]
) -> None:
    result = run_cli(settings, tmp_path, *argv, prompt=lambda _: "x" * 12, confirm=lambda _: "Sam")

    assert result.code == 1
    assert "No database" in result.err
    assert not database_file(settings).exists()


@pytest.mark.parametrize("argv", COMMANDS)
@pytest.mark.parametrize("version", REFUSED_VERSIONS)
def test_every_command_refuses_another_schema_version_untouched(
    settings: Settings, tmp_path: Path, argv: tuple[str, ...], version: int
) -> None:
    path = database_file(settings)
    make_database_at(path, version)
    before = _snapshot(path)
    listing = sorted(os.listdir(path.parent))

    result = run_cli(settings, tmp_path, *argv, prompt=lambda _: "x" * 12, confirm=lambda _: "Sam")

    assert result.code == 1
    # The command prints the refusal itself and nothing else (its words are
    # pinned in test_schema_refusal.py).
    assert result.err.strip() == str(
        SchemaVersionRefused(
            version, Database.LATEST_SCHEMA_VERSION, Database.MINIMUM_SCHEMA_VERSION
        )
    )
    assert _snapshot_now(path) == before
    assert sorted(os.listdir(path.parent)) == listing


def _snapshot_now(path: Path) -> tuple[bytes, int]:
    return path.read_bytes(), path.stat().st_mtime_ns


@pytest.mark.parametrize("argv", COMMANDS)
def test_every_command_refuses_a_non_sqlite_file(
    settings: Settings, tmp_path: Path, argv: tuple[str, ...]
) -> None:
    path = database_file(settings)
    path.parent.mkdir(parents=True)
    path.write_bytes(b"not a database" * 500)
    before = _snapshot(path)

    result = run_cli(settings, tmp_path, *argv, prompt=lambda _: "x" * 12, confirm=lambda _: "Sam")

    assert result.code == 1
    assert "not a SQLite database" in result.err
    assert _snapshot_now(path) == before


def test_an_unknown_command_is_a_usage_error(
    db: Database, settings: Settings, tmp_path: Path
) -> None:
    result = run_cli(settings, tmp_path, "users", "promote", "Sam")

    assert result.code == 2

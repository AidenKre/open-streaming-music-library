"""Test databases built under ``tmp_path`` (xdist-safe), from the product's
``init.sql``.

- ``make_db``: the owner-taking test adapter (``OwnedTestDatabase``) most
  database tests use; ``tests/conftest.py``'s ``db`` fixture returns one. A new
  target of the default adapter class is a copy of a closed template image
  (built once per worker, by ordinary initialization), with its own owner
  and server instance ID; an existing target, a subclass and ``fresh=True``
  go through ``initialize()``.
- ``plain_database``: the product's own ``Database``, as the app uses it, for
  tests that must not go through the adapter.
"""

import atexit
import shutil
import sqlite3
import tempfile
import threading
import uuid
from pathlib import Path

from app.database import Database, DatabaseContext
from tests.owned_database import OwnedTestDatabase
from tests.schema_fixtures import INIT_SQL

_template_lock = threading.Lock()
_template: tuple[bytes, int] | None = None  # the closed main-file image, its owner id


def _template_image() -> tuple[bytes, int]:
    """Built on first use, once per worker, in a private temporary folder that
    is removed at exit; only the closed main file's bytes are kept."""
    # Reason: one template per worker process, built under the lock
    global _template  # noqa: PLW0603
    with _template_lock:
        if _template is None:
            folder = Path(tempfile.mkdtemp(prefix="osml-db-template-"))
            atexit.register(shutil.rmtree, folder, ignore_errors=True)
            path = folder / "template.sqlite"
            database = OwnedTestDatabase(
                DatabaseContext(database_path=path, init_sql_path=INIT_SQL)
            )
            assert database.initialize()
            # The last connection closed, so the log is checkpointed and gone:
            # the main file alone is the whole image.
            log = Path(str(path) + "-wal")
            assert not log.exists() or log.stat().st_size == 0
            _template = (path.read_bytes(), database.owner_id)
            shutil.rmtree(folder, ignore_errors=True)
        return _template


def _sidecars_exist(path: Path) -> bool:
    return any(Path(str(path) + suffix).exists() for suffix in ("-wal", "-shm"))


def make_db(
    tmp_path: Path,
    *,
    cls: type[OwnedTestDatabase] = OwnedTestDatabase,
    name: str = "db.sqlite",
    fresh: bool = False,
    held: bool = False,
) -> OwnedTestDatabase:
    """A database under ``tmp_path``. A caller that passes ``held=True`` owns
    ``close()``; the ``db`` fixture closes its own."""
    target = tmp_path / name
    database = cls(DatabaseContext(database_path=target, init_sql_path=INIT_SQL))
    if (
        cls is OwnedTestDatabase
        and not fresh
        and target.parent.is_dir()
        and not target.exists()
        and not _sidecars_exist(target)
    ):
        image, owner_id = _template_image()
        with open(target, "xb") as f:  # never over an existing file
            f.write(image)
        database.owner_id = owner_id
        conn = sqlite3.connect(target)
        try:
            conn.execute(
                "UPDATE app_settings SET value = ? WHERE key = 'server_instance_id'",
                (str(uuid.uuid4()),),
            )
            conn.commit()
        finally:
            conn.close()
    else:
        assert database.initialize()
    if held:
        database.hold_open()
    return database


def plain_database(tmp_path: Path) -> Database:
    database = Database(
        DatabaseContext(database_path=tmp_path / "db.sqlite", init_sql_path=INIT_SQL)
    )
    assert database.initialize()
    return database

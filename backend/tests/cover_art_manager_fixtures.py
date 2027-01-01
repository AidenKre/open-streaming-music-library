"""A cover art manager over a test database whose owner the tests can read."""

from dataclasses import dataclass
from pathlib import Path

from app.database.database import DatabaseContext
from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from tests.identity_worker_fixtures import sql
from tests.owned_database import OwnedTestDatabase
from tests.upload_commit_fixtures import accept, ready_item


@dataclass(frozen=True)
class OwnedContext(CoverArtContext):
    database: OwnedTestDatabase


class OwnedManager(CoverArtManager):
    ctx: OwnedContext


def files_under(folder: Path) -> list[Path]:
    """Every file in the cover art folder, one still being written included."""
    return sorted(path for path in folder.rglob("*") if not path.is_dir())


def stored_paths(db: OwnedTestDatabase) -> set[str]:
    with db._connection() as conn:
        return {row[0] for row in conn.execute("SELECT file_path FROM cover_arts")}


def create_database(tmp_path: Path) -> OwnedTestDatabase:
    database_path = tmp_path / "database.db"
    context = DatabaseContext(
        database_path=database_path,
        init_sql_path=Path(__file__).parent.parent / "app" / "database" / "init.sql",
    )
    db = OwnedTestDatabase(context=context)
    db.initialize()
    return db


def create_manager(tmp_path: Path, database: OwnedTestDatabase | None = None) -> OwnedManager:
    if database is None:
        database = create_database(tmp_path)
    cover_art_dir = tmp_path / "cover_art"
    ctx = OwnedContext(cover_art_dir=cover_art_dir, database=database)
    return OwnedManager(ctx=ctx)


def journal_naming(
    db: OwnedTestDatabase, tmp_path: Path, owner_id: int, cover_art_id: int, op: str | None = None
) -> dict:
    """An upload commit journal row of this owner that names the image (no track does)."""
    uploads = tmp_path / f"uploads-{owner_id}" / ".uploads"
    uploads.mkdir(parents=True)
    commit = accept(db, ready_item(db, uploads, owner_id=owner_id), op=op)
    sql(
        db,
        "UPDATE upload_commit_journal SET cover_art_id = ?, cover_art_created = 1"
        " WHERE owner_id = ? AND operation_uuid = ?",
        (cover_art_id, owner_id, commit["op"]),
    )
    return commit

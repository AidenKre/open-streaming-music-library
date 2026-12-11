"""A cover art manager over a test database whose owner the tests can read."""

from dataclasses import dataclass
from pathlib import Path

from app.database.database import DatabaseContext
from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from tests.owned_database import OwnedTestDatabase


@dataclass(frozen=True)
class OwnedContext(CoverArtContext):
    database: OwnedTestDatabase


class OwnedManager(CoverArtManager):
    ctx: OwnedContext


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

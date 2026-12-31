"""Three accounts that look alike, for the removal worker's tests.

Sam (id 1, folder ``sam``) is closed. Alex (id 10, folder ``sam-2``) and the
admin must not lose a byte or a row. Sam and Alex share one cover.

Everything lives under the test's ``tmp_path`` (see ``cli_fixtures``).
"""

import io
import time
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

import pytest
from PIL import Image

from app.config import Settings
from app.database.database import Database
from app.services.account_removal import AccountRemovalWorker
from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from app.services.disk_marks import create_disk_marks_if_none
from app.services.encoded_cache import EncodedCache, EncodedCacheContext
from app.services.transcoder import QUALITY_BITRATES_KBPS
from app.services.user_delete import DeletePaths
from tests.cli_fixtures import ADMIN, add_track, add_user, cli_settings, open_server_database, sql
from tests.rows import must
from tests.user_delete_world import (
    World,
    _lastfm_rows,
    _per_user_rows,
    _upload_rows,
    dump,
    user_rows,
)

QUALITY = next(iter(QUALITY_BITRATES_KBPS))


def picture(shade: int) -> bytes:
    out = io.BytesIO()
    Image.new("RGB", (8, 8), (shade, 0, 255 - shade)).save(out, format="PNG")
    return out.getvalue()


@dataclass
class Removal:
    world: World
    paths: DeletePaths
    covers: CoverArtManager
    caches: tuple[EncodedCache, EncodedCache]

    def worker(self, clock: Callable[[], float] = time.monotonic) -> AccountRemovalWorker:
        return AccountRemovalWorker(
            self.world.db,
            self.paths,
            cover_lock=self.covers.held,
            caches=self.caches,
            clock=clock,
        )

    def close_sam(self) -> None:
        self.world.db.mark_user_deleting(self.world.sam, 1)

    def sam_row(self) -> dict | None:
        return self.world.db.get_user(self.world.sam)

    def sam_has_rows(self) -> bool:
        rows = user_rows(self.world.db, self.world.sam)
        return any(rows[t] for t in rows if t not in ("users", "user_delete_art_capture"))

    def sam_folders(self) -> list[Path]:
        music = self.world.settings.music_library_dir
        uid = str(self.world.sam)
        return [
            music / "sam",
            self.world.settings.user_import_dir / "sam",
            music / ".import-unpack" / f"u{uid}",
            music / ".uploads" / uid,
            music / ".deleting" / uid,
        ]

    def sam_loose_files(self) -> list[Path]:
        return [p for k, p in self.world.files.items() if k.startswith("sam_")]

    def files(self) -> dict[Path, bytes]:
        """Every file under the test's folder but the database, by its bytes."""
        root = self.world.settings.app_data_dir.parent
        database = self.world.settings.app_data_dir / "database"
        return {
            p: p.read_bytes()
            for p in root.rglob("*")
            if p.is_file() and not p.is_relative_to(database)
        }

    def kept_files(self, files: dict[Path, bytes]) -> dict[Path, bytes]:
        """``files`` without what is Sam's."""
        folders, loose = self.sam_folders(), set(self.sam_loose_files())
        return {
            p: data
            for p, data in files.items()
            if p not in loose and not any(p.is_relative_to(f) for f in folders)
        }

    def others_rows(self) -> list[dict[str, set]]:
        return [user_rows(self.world.db, uid) for uid in (self.world.admin, self.world.alex)]


@dataclass
class Before:
    files: dict[Path, bytes]
    rows: list[dict[str, set]]
    every_row: dict[str, set]


def before(removal: Removal) -> Before:
    return Before(removal.files(), removal.others_rows(), dump(removal.world.db))


def assert_only_sam_went(removal: Removal, was: Before, new: tuple[Path, ...] = ()) -> None:
    """Every file and row that is not Sam's is as it was, plus ``new`` files."""
    now = removal.files()
    assert removal.kept_files(now) == removal.kept_files(was.files) | {p: now[p] for p in new}
    assert [p for p in removal.sam_loose_files() if p.exists()] == []
    assert [p for p in removal.sam_folders() if p.exists()] == []
    assert removal.others_rows() == was.rows
    assert not removal.sam_has_rows()


def _users(db: Database, settings: Settings) -> World:
    sam = add_user(db, "sam")
    admin = add_user(db, ADMIN, master=True)
    sql(db, "UPDATE sqlite_sequence SET seq = 9 WHERE name = 'users'")
    alex = add_user(db, "Alex")
    sql(db, "UPDATE users SET library_folder = 'sam-2' WHERE id = ?", (alex,))
    assert (sam, alex) == (1, 10)
    return World(settings=settings, db=db, admin=admin, sam=sam, alex=alex)


def _loose_files(removal: Removal, uuids: dict[str, str]) -> None:
    """What each account has beside its music folder."""
    world = removal.world
    music = world.settings.music_library_dir
    data = world.settings.app_data_dir
    for name, uid in (("sam", world.sam), ("alex", world.alex)):
        folder = must(world.db.get_user(uid))["library_folder"]
        uuid_id = uuids[name]
        planted = {
            f"{name}_edit_temp": music / ".staging" / f"{uuid_id}.flac",
            f"{name}_cache": data / "encoded_cache" / f"{uuid_id}__q{QUALITY}.m4a",
            f"{name}_default_cache": data / "default_cache" / f"{uuid_id}__q{QUALITY}.m4a",
            f"{name}_import": world.settings.user_import_dir / folder / "waiting.flac",
            f"{name}_unpack": music / ".import-unpack" / f"u{uid}" / "partial.zip",
            f"{name}_upload": music / ".uploads" / str(uid) / "staged",
            f"{name}_quarantine": music / ".deleting" / str(uid) / "op" / "track.flac",
        }
        for path in planted.values():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(f"{name} {path.name}".encode())
        world.files.update(planted)
    shared = world.settings.import_dir / "waiting.flac"
    shared.parent.mkdir(parents=True, exist_ok=True)
    shared.write_bytes(b"the admin's")


def build(tmp_path: Path) -> Removal:
    settings = cli_settings(tmp_path)
    db = open_server_database(settings)
    world = _users(db, settings)
    (settings.app_data_dir / "cover_art").mkdir(parents=True, exist_ok=True)
    covers = CoverArtManager(
        CoverArtContext(cover_art_dir=settings.app_data_dir / "cover_art", database=db)
    )
    shared = covers.add_album_art(picture(10), owner_id=world.sam)
    sam_only = covers.add_album_art(picture(80), owner_id=world.sam)
    uuids = {}
    for name, uid, art in (("sam", world.sam, shared), ("alex", world.alex, shared)):
        track = add_track(db, settings, uid, cover_art_id=art)
        uuids[name] = track.uuid_id
        _per_user_rows(world, uid, track.uuid_id, name)
        _upload_rows(world, uid, track.uuid_id)
        _lastfm_rows(world, uid, name)
    add_track(db, settings, world.sam, title="Only", track_number=2, cover_art_id=sam_only)
    add_track(db, settings, world.admin, title="Admins")
    removal = Removal(
        world=world,
        paths=DeletePaths.from_settings(settings),
        covers=covers,
        caches=(
            EncodedCache(EncodedCacheContext(settings.app_data_dir / "encoded_cache", 0)),
            EncodedCache(EncodedCacheContext(settings.app_data_dir / "default_cache", 0)),
        ),
    )
    _loose_files(removal, uuids)
    row = must(db.get_cover_art_by_id(sam_only))
    world.files["sam_art"] = row.file_path
    create_disk_marks_if_none(db, settings.music_library_dir, settings.user_import_dir)
    return removal


@pytest.fixture
def removal(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Removal:
    monkeypatch.chdir(tmp_path)
    return build(tmp_path)

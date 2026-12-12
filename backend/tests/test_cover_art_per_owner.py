"""Near-identical cover art is matched only within one owner's art.

An identical image (same SHA-256) still shares one row server-wide; a
perceptual match is a different image, so one user must never be served
another user's picture."""

from __future__ import annotations

from collections.abc import Callable
from io import BytesIO
from pathlib import Path
from typing import Literal, NotRequired, TypedDict, Unpack
from unittest.mock import patch

import pytest
from PIL import Image

from app.core.owner import Owner
from app.database import Database
from app.library import Library
from app.models import Track, TrackMetaData
from app.services.cover_art_manager import (
    CoverArtAddResult,
    CoverArtContext,
    CoverArtManager,
)
from app.services.import_outcome import ImportOutcome
from app.services.organizer import Organizer, OrganizerContext
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.owned_database import add_test_user
from tests.rows import must
from tests.upload_commit_fixtures import NOW, FakeArt, journal, make_commit_worker
from tests.upload_recovery_fixtures import WITH_ART, World, art_ids
from tests.upload_validation_fixtures import FakeProbe


def _png(size: int) -> bytes:
    """The same picture at two sizes: different bytes, near-identical hash."""
    img = Image.new("RGB", (200, 200), (0, 0, 0))
    for x in range(200):
        for y in range(100):
            img.putpixel((x, y), (255, 255, 255))
    buf = BytesIO()
    img.resize((size, size)).save(buf, format="PNG")
    return buf.getvalue()


class _DeleteArtOptions(TypedDict):
    owner_id: Owner
    remove_file: NotRequired[Callable[[], None] | None]
    keep_if_journaled: NotRequired[Literal["any"] | tuple[int, str] | None]


class _World:
    def __init__(self, tmp_path: Path, db: OwnedTestDatabase) -> None:
        self.db = db
        self.sam_id = add_test_user(self.db, "sam")
        self.alex_id = add_test_user(self.db, "alex")
        self.sam = Library(self.db, self.sam_id)
        self.alex = Library(self.db, self.alex_id)
        self.manager = CoverArtManager(
            ctx=CoverArtContext(cover_art_dir=tmp_path / "art", database=self.db)
        )

    def give_track(self, library: Library, title: str, cover_art_id: int | None) -> Track:
        track = Track(
            file_path=f"/music/{title}.flac",
            metadata=TrackMetaData(
                title=title,
                artist="A",
                album="B",
                codec="flac",
                duration=1.0,
                cover_art_id=cover_art_id,
            ),
        )
        assert library.add_track(track)
        return track


def test_two_users_near_identical_covers_each_get_their_own_row(
    tmp_path: Path, db: OwnedTestDatabase
) -> None:
    world = _World(tmp_path, db)
    first, second = _png(200), _png(180)
    assert first != second

    sam_art = world.manager.add_album_art_with_status(first, owner_id=world.sam_id)
    world.give_track(world.sam, "one", sam_art.cover_art_id)
    alex_art = world.manager.add_album_art_with_status(second, owner_id=world.alex_id)
    world.give_track(world.alex, "two", alex_art.cover_art_id)

    assert sam_art.was_created and alex_art.was_created
    assert sam_art.cover_art_id != alex_art.cover_art_id
    assert must(world.manager.get_album_art(sam_art.cover_art_id)).read_bytes() == first
    assert must(world.manager.get_album_art(alex_art.cover_art_id)).read_bytes() == second


def test_one_users_near_identical_cover_is_stored_as_its_own(
    tmp_path: Path, db: OwnedTestDatabase
) -> None:
    world = _World(tmp_path, db)
    first = world.manager.add_album_art_with_status(_png(200), owner_id=world.sam_id)
    world.give_track(world.sam, "one", first.cover_art_id)

    again = world.manager.add_album_art_with_status(_png(180), owner_id=world.sam_id)

    assert again.was_created is True
    assert again.cover_art_id != first.cover_art_id
    assert must(world.manager.get_album_art(again.cover_art_id)).read_bytes() == _png(180)


def test_identical_bytes_still_share_one_row_across_users(
    tmp_path: Path, db: OwnedTestDatabase
) -> None:
    world = _World(tmp_path, db)
    image = _png(200)
    first = world.manager.add_album_art_with_status(image, owner_id=world.sam_id)
    world.give_track(world.sam, "one", first.cover_art_id)

    other = world.manager.add_album_art_with_status(image, owner_id=world.alex_id)

    assert other == CoverArtAddResult(cover_art_id=first.cover_art_id, was_created=False)


def test_the_organizer_registers_art_for_its_contexts_owner(tmp_path: Path) -> None:
    calls = []

    def fake_add(data: bytes, owner: int | None) -> CoverArtAddResult:
        calls.append((data, owner))
        return CoverArtAddResult(cover_art_id=7, was_created=True)

    organizer = Organizer(
        OrganizerContext(
            music_library_dir=tmp_path / "music",
            should_organize_files=True,
            should_copy_files=False,
            add_to_database=lambda track: True,
            add_cover_art=fake_add,
            owner_id=42,
        )
    )
    source = tmp_path / "song.mp3"
    source.write_bytes(b"audio")

    with (
        patch(
            "app.services.organizer.get_track_metadata",
            return_value=TrackMetaData(duration=1.0, artist="a", has_album_art=True),
        ),
        patch("app.services.organizer.extract_cover_art_bytes", return_value=b"art"),
    ):
        assert organizer.organize(file_path=source) is ImportOutcome.IMPORTED

    assert calls == [(b"art", 42)]


def _journal_holding(
    world: _World,
    owner_id: int,
    cover_art_id: int | None,
    tmp_path: Path,
    name: str,
    op: str | None = None,
) -> dict:
    """An upload commit journal row of this owner that names the art (no track does)."""
    from tests.identity_worker_fixtures import sql
    from tests.upload_commit_fixtures import accept, ready_item

    uploads = tmp_path / name / ".uploads"
    uploads.mkdir(parents=True)
    commit = accept(world.db, ready_item(world.db, uploads, owner_id=owner_id), op=op)
    sql(
        world.db,
        "UPDATE upload_commit_journal SET cover_art_id = ?, cover_art_created = 1"
        " WHERE owner_id = ? AND operation_uuid = ?",
        (cover_art_id, owner_id, commit["op"]),
    )
    return commit


def test_a_look_alike_of_art_the_owners_journal_holds_is_stored_as_its_own(
    tmp_path: Path, db: OwnedTestDatabase
) -> None:
    world = _World(tmp_path, db)
    first = world.manager.add_album_art_with_status(_png(200), owner_id=world.sam_id)
    _journal_holding(world, world.sam_id, first.cover_art_id, tmp_path, "sam")

    again = world.manager.add_album_art_with_status(_png(180), owner_id=world.sam_id)

    assert again.was_created is True
    assert again.cover_art_id != first.cover_art_id


def test_art_only_another_owners_journal_holds_is_not_reused(
    tmp_path: Path, db: OwnedTestDatabase
) -> None:
    world = _World(tmp_path, db)
    first = world.manager.add_album_art_with_status(_png(200), owner_id=world.sam_id)
    _journal_holding(world, world.sam_id, first.cover_art_id, tmp_path, "sam")

    other = world.manager.add_album_art_with_status(_png(180), owner_id=world.alex_id)

    assert other.was_created and other.cover_art_id != first.cover_art_id
    assert must(world.manager.get_album_art(other.cover_art_id)).read_bytes() == _png(180)


# ---- the commit's art release: the check that another journal names the art
# is made inside the delete's own transaction ----


def _earlier_art_of_a_crashed_commit(
    db: OwnedTestDatabase, music: Path
) -> tuple[World, dict, int, Path | None]:
    """A commit whose first run registered and journaled art A, then crashed."""
    world = World(db, music, image=_png(200))
    commit = world.crash_at("before_prepared_journal")
    [earlier] = art_ids(db)
    assert (journal(db, commit)["cover_art_id"], journal(db, commit)["cover_art_created"]) == (
        earlier,
        1,
    )
    return world, commit, earlier, world.cover_art.get_album_art(earlier)


def test_a_journal_naming_the_earlier_art_while_the_rerun_releases_it_keeps_it(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """No other journal names A when the art step starts; one does by the time
    the delete runs. The check inside the delete's transaction sees it."""
    world, _commit, earlier, path = _earlier_art_of_a_crashed_commit(db, music)
    other = world.commit(created_at=NOW + 60)
    real = Database.delete_cover_art

    def journal_first(
        self: Database, cover_art_id: int, **kwargs: Unpack[_DeleteArtOptions]
    ) -> bool:
        if cover_art_id == earlier:
            sql(
                db,
                "UPDATE upload_commit_journal SET cover_art_id = ?, cover_art_created = 0"
                " WHERE owner_id = ? AND operation_uuid = ?",
                (earlier, other["owner_id"], other["op"]),
            )
        return real(self, cover_art_id, **kwargs)

    monkeypatch.setattr(Database, "delete_cover_art", journal_first)
    worker = make_commit_worker(
        db,
        music,
        boot_id="boot-racing-art",
        probe=FakeProbe(WITH_ART),
        art=FakeArt(_png(200)),
        cover_art=world.cover_art,
    )
    assert worker.process_one() == "prepared"

    assert earlier in art_ids(db)
    assert must(path).exists()
    assert journal(db, other)["cover_art_id"] == earlier


def test_another_owners_journal_with_the_same_operation_uuid_refuses_the_release(
    tmp_path: Path, db: OwnedTestDatabase
) -> None:
    world = _World(tmp_path, db)
    art = world.manager.add_album_art_with_status(_png(200), owner_id=world.sam_id)
    path = must(world.manager.get_album_art(art.cover_art_id))
    mine = _journal_holding(world, world.sam_id, art.cover_art_id, tmp_path, "sam")
    _journal_holding(world, world.alex_id, art.cover_art_id, tmp_path, "alex", op=mine["op"])

    assert (
        world.manager.release_for_commit(
            art.cover_art_id, owner_id=world.sam_id, operation_uuid=mine["op"]
        )
        is False
    )

    assert art_ids(world.db) == [art.cover_art_id]
    assert path.exists()


def test_with_no_other_journal_the_rerun_gives_back_the_earlier_art(
    db: OwnedTestDatabase, music: Path
) -> None:
    world, commit, earlier, path = _earlier_art_of_a_crashed_commit(db, music)

    worker = make_commit_worker(
        db,
        music,
        boot_id="boot-alone",
        probe=FakeProbe(WITH_ART),
        art=FakeArt(None),
        cover_art=world.cover_art,
    )
    worker.process_one()

    assert earlier not in art_ids(db)
    assert not must(path).exists()
    assert journal(db, commit)["cover_art_id"] is None


def test_releasing_art_already_gone_removes_nothing(tmp_path: Path, db: OwnedTestDatabase) -> None:
    world = _World(tmp_path, db)
    kept = world.manager.add_album_art_with_status(_png(200), owner_id=world.sam_id)
    commit = _journal_holding(world, world.sam_id, kept.cover_art_id, tmp_path, "sam")

    assert (
        world.manager.release_for_commit(
            kept.cover_art_id + 1, owner_id=world.sam_id, operation_uuid=commit["op"]
        )
        is False
    )

    assert art_ids(world.db) == [kept.cover_art_id]
    assert must(world.manager.get_album_art(kept.cover_art_id)).exists()

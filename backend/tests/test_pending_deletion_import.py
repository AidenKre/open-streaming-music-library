"""An import while a deletion of the same songs is accepted and not yet done.

The person's archive may be the only copy left once the deletion ends, so a
track that a deletion still names does not count as in the library.
"""

import logging
import zipfile
from collections.abc import Callable
from pathlib import Path

import pytest

from app.database.database import Database
from app.services.import_outcome import ImportOutcome
from tests.deletion_world import (
    BOOT,
    NOW,
    World,
    accept_deletion,
    accept_deletion_of,
    accept_job,
    add_master,
    end_next_item,
    path_of,
    revision,
)
from tests.deletion_world import world as world
from tests.pending_deletion import mark_pending_deletion
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.test_lost_tracks import LostRig
from tests.test_lost_tracks import rig as rig

SONGS = {"a.flac": b"one|tags", "b.flac": b"two|tags"}


def _album_archive(rig: LostRig) -> Path:
    archive = rig.import_folder / "album.zip"
    with zipfile.ZipFile(archive, "w") as z:
        for name, content in SONGS.items():
            z.writestr(name, content)
    return archive


def _drop_the_album(rig: LostRig) -> ImportOutcome:
    archive = _album_archive(rig)
    outcome = rig.look_at(archive)
    assert not archive.exists()
    return outcome


def test_an_archive_is_set_aside_and_not_deleted_while_its_album_waits_for_deletion(
    rig: LostRig,
) -> None:
    for name, content in SONGS.items():
        rig.seed_track(name, content)
    set_aside = rig.import_folder / ".imported" / "album.zip"

    assert _drop_the_album(rig) is ImportOutcome.IMPORTED
    assert not set_aside.exists()  # every song is in and stays in: the archive is deleted

    accept_deletion(rig.db, rig.db.owner_id, *[(t.uuid_id, t.revision) for t in rig.tracks()])
    _drop_the_album(rig)

    with zipfile.ZipFile(set_aside) as z:
        assert {name: z.read(name) for name in z.namelist()} == SONGS
    assert rig.names() == ["a.flac", "b.flac"]


def _after_song(rig: LostRig, name: str, then: Callable[[], object]) -> None:
    """Run ``then`` once, right after the import has judged the song ``name``."""
    organize = rig.ingestor.organize_function
    left = [then]

    def judged(path: Path) -> ImportOutcome | bool:
        outcome = organize(path)
        if path.name == name and left:
            left.pop()()
        return outcome

    rig.ingestor.organize_function = judged


def _seed_both(rig: LostRig) -> None:
    for name, content in SONGS.items():
        rig.seed_track(name, content)


def _seed_none(rig: LostRig) -> None:
    pass


def _lose_the_first(rig: LostRig) -> None:
    rig.lose("a.flac", SONGS["a.flac"])


@pytest.mark.parametrize("library", [_seed_both, _seed_none, _lose_the_first])
def test_a_deletion_accepted_after_the_songs_were_judged_keeps_the_archive(
    rig: LostRig, caplog: pytest.LogCaptureFixture, library: Callable[[LostRig], None]
) -> None:
    library(rig)

    def delete_the_first() -> None:
        accept_deletion_of(rig.db, rig.track_at(rig.folder / "a.flac").uuid_id)

    _after_song(rig, "b.flac", delete_the_first)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert _drop_the_album(rig) is ImportOutcome.IMPORTED

    with zipfile.ZipFile(rig.import_folder / ".imported" / "album.zip") as z:
        assert {name: z.read(name) for name in z.namelist()} == SONGS
    assert (
        f"An archive in an import folder of user {rig.db.owner_id} was moved to .imported as"
        " .imported/album.zip (it was album.zip): all 2 songs were in the library, but a deletion"
        " of at least one of them was accepted since."
    ) in caplog.messages


def test_a_song_deleted_while_its_archive_waits_for_another_keeps_the_archive(
    rig: LostRig,
) -> None:
    rig.seed_track("other.flac", b"three|tags")
    organize = rig.ingestor.organize_function
    rig.ingestor.organize_function = lambda path: (
        ImportOutcome.DATABASE_ERROR if path.name == "b.flac" else organize(path)
    )
    archive = _album_archive(rig)
    assert rig.look_at(archive) is ImportOutcome.DATABASE_ERROR
    rig.ingestor.organize_function = organize

    accept_deletion_of(rig.db, rig.track_at(rig.folder / "a.flac").uuid_id)
    assert rig.look_at(archive) is ImportOutcome.IMPORTED

    set_aside = rig.import_folder / ".imported" / "album.zip"
    assert set_aside.exists()

    # Only a deletion of its own songs keeps an archive.
    set_aside.unlink()
    end_next_item(rig.db, "conflict")
    accept_deletion_of(rig.db, rig.track_at(rig.folder / "other.flac").uuid_id)
    _drop_the_album(rig)
    assert not set_aside.exists()


def test_an_archive_stays_while_the_library_cannot_be_asked_about_its_songs(
    rig: LostRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = _album_archive(rig)

    def locked(*args: object, **kwargs: object) -> bool:
        raise sqlite_error("database is locked")

    with monkeypatch.context() as busy:
        busy.setattr(Database, "tracks_stay", locked)
        assert rig.look_at(archive) is ImportOutcome.DATABASE_ERROR
    assert archive.exists()

    # The next look asks again and offers no song a second time.
    offered: list[Path] = []
    organize = rig.ingestor.organize_function
    rig.ingestor.organize_function = lambda path: offered.append(path) or organize(path)
    assert rig.look_at(archive) is ImportOutcome.IMPORTED
    assert offered == []
    assert rig.waiting() == []
    assert rig.names() == ["a.flac", "b.flac"]


def test_every_song_has_to_stay_a_track_of_the_owner(world: World) -> None:
    a, b = _album_of_two(world)
    theirs = add_master(world, "Radiohead/c.flac", owner=world.sam)

    assert world.db.tracks_stay([a, b], owner_id=world.owner)
    assert not world.db.tracks_stay([a, theirs], owner_id=world.owner)

    accept_job(world, (b, revision(world, b)))
    assert not world.db.tracks_stay([a, b], owner_id=world.owner)
    assert world.db.tracks_stay([a], owner_id=world.owner)

    end_next_item(world.db, "conflict")
    assert world.db.tracks_stay([a, b], owner_id=world.owner)

    mark_pending_deletion(world.db.context.database_path, a)
    assert not world.db.tracks_stay([a, b], owner_id=world.owner)


def _album_of_two(world: World) -> tuple[str, str]:
    return add_master(world, "Radiohead/a.flac"), add_master(world, "Radiohead/b.flac")


def _live(world: World, uuid_id: str) -> dict[str, int]:
    """``live`` of every track in the folder of this one."""
    rows = world.db.track_identities_in_folder(
        str(path_of(world, uuid_id).parent), owner_id=world.owner
    )
    return {row["uuid_id"]: row["live"] for row in rows}


def test_a_track_is_live_again_once_its_own_item_ended_without_deleting_it(world: World) -> None:
    a, b = _album_of_two(world)
    accept_job(world, (a, revision(world, a)), (b, revision(world, b)))
    assert _live(world, a) == {a: 0, b: 0}

    end_next_item(world.db, "conflict")
    assert _live(world, a) == {a: 1, b: 0}  # the job goes on with the other track

    end_next_item(world.db, "busy")
    assert _live(world, a) == {a: 1, b: 1}

    accept_job(world, (a, revision(world, a)))
    assert _live(world, a) == {a: 0, b: 1}

    item = must(world.db.claim_next_deletion_item(boot_id=BOOT))
    del item["must_remain"]
    journaled = world.db.begin_track_deletion(
        **item,
        boot_id=BOOT,
        original_path=str(path_of(world, a)),
        quarantine_path=None,
        identity=None,
        cover_art_id=None,
        master_missing=True,
        now=NOW,
    )
    assert journaled == "ok"
    del item["base_revision"]
    assert world.db.mark_deletion_recovery_required(**item, boot_id="next boot")
    assert _live(world, a) == {a: 0, b: 1}  # ended, but its journal row stays


def test_a_track_is_not_live_between_the_claim_of_its_item_and_the_journal(world: World) -> None:
    a, b = _album_of_two(world)
    accept_job(world, (a, revision(world, a)))

    must(world.db.claim_next_deletion_item(boot_id=BOOT))

    assert _live(world, a) == {a: 0, b: 1}


def test_a_deletion_another_user_asked_for_leaves_the_owners_track_live(world: World) -> None:
    a, b = _album_of_two(world)
    accept_job(world, (a, revision(world, a)), owner=world.sam)
    accept_job(world, (b, revision(world, b)))

    assert _live(world, a) == {a: 1, b: 0}

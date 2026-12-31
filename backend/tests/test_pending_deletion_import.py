"""An import while a deletion of the same songs is accepted and not yet done.

The person's archive may be the only copy left once the deletion ends, so a
track that a deletion still names does not count as in the library.
"""

import zipfile

from app.services.import_outcome import ImportOutcome
from tests.deletion_world import (
    BOOT,
    NOW,
    World,
    accept_deletion,
    accept_job,
    add_master,
    path_of,
    revision,
)
from tests.deletion_world import world as world
from tests.rows import must
from tests.test_lost_tracks import LostRig
from tests.test_lost_tracks import rig as rig

SONGS = {"a.flac": b"one|tags", "b.flac": b"two|tags"}


def _drop_the_album(rig: LostRig) -> ImportOutcome:
    archive = rig.import_folder / "album.zip"
    with zipfile.ZipFile(archive, "w") as z:
        for name, content in SONGS.items():
            z.writestr(name, content)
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


def _album_of_two(world: World) -> tuple[str, str]:
    return add_master(world, "Radiohead/a.flac"), add_master(world, "Radiohead/b.flac")


def _live(world: World, uuid_id: str) -> dict[str, int]:
    """``live`` of every track in the folder of this one."""
    rows = world.db.track_identities_in_folder(
        str(path_of(world, uuid_id).parent), owner_id=world.owner
    )
    return {row["uuid_id"]: row["live"] for row in rows}


def _end_next_item(world: World, status: str) -> None:
    item = must(world.db.claim_next_deletion_item(boot_id=BOOT))
    del item["base_revision"], item["must_remain"]
    assert world.db.finish_deletion_item(**item, boot_id=BOOT, status=status)


def test_a_track_is_live_again_once_its_own_item_ended_without_deleting_it(world: World) -> None:
    a, b = _album_of_two(world)
    accept_job(world, (a, revision(world, a)), (b, revision(world, b)))
    assert _live(world, a) == {a: 0, b: 0}

    _end_next_item(world, "conflict")
    assert _live(world, a) == {a: 1, b: 0}  # the job goes on with the other track

    _end_next_item(world, "busy")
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

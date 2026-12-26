"""What the disk says of a file besides its size: a device number that another
mount changes, and numbers beyond SQLite's signed 64 bits. Neither stops an
import, an upload, a hash or a deletion, and a deletion that was cut off is
resolved by the file's size and time of change."""

import os
from pathlib import Path

import pytest

from app.services.cover_art_manager import CoverArtManager
from app.services.import_outcome import ImportOutcome
from tests.database_fixtures import OwnedTestDatabase
from tests.deletion_recovery_helpers import crashed_at, disk
from tests.deletion_world import (
    World,
    accept_job,
    add_master,
    dump,
    files_under,
    item,
    journal,
    live,
    make_executor,
    path_of,
    revision,
    tombstone,
)
from tests.disk_numbers import shift_disk_numbers
from tests.identity_worker_fakes import FakeCompute, bytes_digest, make_worker
from tests.identity_worker_fixtures import add_track, identity
from tests.rows import must, stored_tracks
from tests.test_deletion_crash_matrix import restart
from tests.test_identity_ingest import ANSWERS, _flac, _identity_tools, _metadata_tool, _pipeline
from tests.upload_commit_fixtures import accept, make_commit_worker, ready_item
from tests.upload_publish_fixtures import identity_of, make_publisher, track_row
from tests.upload_validation_fixtures import exact_for

BEYOND_SQLITE = 2**63
OTHER_MOUNT = 10**12


# --- numbers SQLite cannot hold -------------------------------------------------


@pytest.mark.parametrize("mtime_ns", [BEYOND_SQLITE, -2 * BEYOND_SQLITE])
def test_a_file_with_numbers_beyond_sqlite_is_deleted(
    world: World, monkeypatch: pytest.MonkeyPatch, mtime_ns: int
) -> None:
    uuid_id = add_master(world, "A/Album/a.flac")
    op = accept_job(world, (uuid_id, revision(world, uuid_id)))
    shift_disk_numbers(monkeypatch, inode=BEYOND_SQLITE, mtime_ns=mtime_ns)

    make_executor(world).run_one()

    after = item(world, op, uuid_id)
    assert (after["status"], after["error"], after["details"]) == ("deleted", None, [])
    assert files_under(world.music) == {}
    assert journal(world, uuid_id) is None


def test_a_file_with_an_inode_beyond_sqlite_is_imported_with_its_hash(
    env: tuple[OwnedTestDatabase, CoverArtManager, Path], monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _, tmp = env
    source = _flac(tmp / "import" / "lucky.flac")
    _metadata_tool(monkeypatch, source)
    _identity_tools(monkeypatch)
    shift_disk_numbers(monkeypatch, inode=BEYOND_SQLITE)

    assert _pipeline(env).organize(source) is ImportOutcome.IMPORTED

    [track] = stored_tracks(db)
    assert track.master_size == len(b"flac stand-in")
    row = must(identity(db, track.uuid_id))
    assert (row["exact_state"], row["exact_digest"]) == ("current", ANSWERS["digest"])


def test_an_upload_whose_file_gets_an_inode_beyond_sqlite_is_published(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit = accept(db, ready_item(db, music / ".uploads"))
    shift_disk_numbers(monkeypatch, inode=BEYOND_SQLITE)

    outcome = make_commit_worker(db, music, after_prepared=make_publisher(db, music)).process_one()

    assert outcome == "imported"
    assert must(track_row(db, commit["track"]))["file_size"] == len(b"audio-A")
    row = identity_of(db, commit["track"])
    assert (row["exact_state"], row["exact_digest"]) == ("current", exact_for(b"audio-A").digest)


def test_the_hash_of_a_file_with_an_inode_beyond_sqlite_is_stored_with_its_size(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = music / "a.flac"
    path.write_bytes(b"eleven byte")
    uuid_id = add_track(db, path)
    shift_disk_numbers(monkeypatch, inode=BEYOND_SQLITE)

    make_worker(db, compute=FakeCompute()).process_one()

    row = must(identity(db, uuid_id))
    assert (row["exact_state"], row["exact_digest"]) == ("current", bytes_digest(path))
    assert must(track_row(db, uuid_id))["file_size"] == 11


# --- a deletion cut off, then a start with the disk under another number --------


@pytest.mark.parametrize("point", ["after_journal", "after_rename", "after_moved"])
def test_a_deletion_cut_off_before_its_commit_is_undone_on_a_disk_mounted_anew(
    world: World, monkeypatch: pytest.MonkeyPatch, point: str
) -> None:
    uuid_id, rev, op = crashed_at(world, point, data=b"the master")
    shift_disk_numbers(monkeypatch, device=OTHER_MOUNT)

    restart(world)

    assert path_of(world, uuid_id).read_bytes() == b"the master"
    assert files_under(world.music / ".deleting") == {}
    assert journal(world, uuid_id) is None
    assert live(world, uuid_id) and revision(world, uuid_id) == rev
    assert item(world, op, uuid_id)["status"] == "pending"  # the worker does it again


def test_a_deletion_cut_off_after_its_commit_is_finished_on_a_disk_mounted_anew(
    world: World, monkeypatch: pytest.MonkeyPatch
) -> None:
    uuid_id, _rev, op = crashed_at(world, "after_commit")
    shift_disk_numbers(monkeypatch, device=OTHER_MOUNT)

    restart(world)

    assert files_under(world.music) == {}
    assert journal(world, uuid_id) is None
    assert tombstone(world, uuid_id) is not None
    after = item(world, op, uuid_id)
    assert (after["status"], after["details"]) == ("deleted", [])


# --- another file where the server left its own ---------------------------------


@pytest.mark.parametrize("point", ["after_journal", "after_commit"])
def test_another_file_of_the_same_size_under_a_reused_inode_is_never_deleted(
    world: World, point: str
) -> None:
    """After the note the file is at the track's place, after the commit in the
    holding folder. A disk gives a freed inode number to the next file."""
    uuid_id, _rev, _op = crashed_at(world, point, data=b"the master")
    note = must(journal(world, uuid_id))
    place = Path(note["original_path" if point == "after_journal" else "quarantine_path"])
    changed = os.stat(place).st_mtime_ns + 1_000_000_000
    place.write_bytes(b"a stranger")
    os.utime(place, ns=(changed, changed))
    before = disk(world)

    restart(world)
    while make_executor(world).run_one():
        pass

    assert disk(world) == before
    assert place.read_bytes() == b"a stranger"


def test_another_file_of_the_same_size_in_the_holding_folder_does_not_hold_up_the_undo(
    world: World, monkeypatch: pytest.MonkeyPatch
) -> None:
    uuid_id, _rev, _op = crashed_at(world, "after_journal", data=b"the master")
    master = path_of(world, uuid_id)
    held = Path(must(journal(world, uuid_id))["quarantine_path"])
    held.parent.mkdir(parents=True)
    held.write_bytes(b"a stranger")
    changed = os.stat(master).st_mtime_ns + 1_000_000_000
    os.utime(held, ns=(changed, changed))
    shift_disk_numbers(monkeypatch, device=OTHER_MOUNT)

    restart(world)

    assert journal(world, uuid_id) is None and live(world, uuid_id)
    assert (master.read_bytes(), held.read_bytes()) == (b"the master", b"a stranger")


def test_a_file_at_the_place_of_a_deleted_track_stays_when_the_deletion_is_finished(
    world: World, monkeypatch: pytest.MonkeyPatch
) -> None:
    uuid_id, _rev, _op = crashed_at(world, "after_commit", data=b"the master")
    note = must(journal(world, uuid_id))
    place, held = Path(note["original_path"]), Path(note["quarantine_path"])
    place.write_bytes(b"a stranger")
    shift_disk_numbers(monkeypatch, device=OTHER_MOUNT)

    restart(world)

    assert place.read_bytes() == b"a stranger"
    assert not held.exists() and journal(world, uuid_id) is None


# --- what the database keeps ----------------------------------------------------


def test_the_database_keeps_no_device_or_inode_number(
    env: tuple[OwnedTestDatabase, CoverArtManager, Path],
    world: World,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    db, _, tmp = env
    source = _flac(tmp / "import" / "lucky.flac")
    _metadata_tool(monkeypatch, source)
    _identity_tools(monkeypatch)
    shift_disk_numbers(monkeypatch, device=OTHER_MOUNT, inode=2 * OTHER_MOUNT)
    assert _pipeline(env).organize(source) is ImportOutcome.IMPORTED
    imported = stored_tracks(db)[0].file_path
    uuid_id, _rev, _op = crashed_at(world, "after_moved")
    held = must(journal(world, uuid_id))["quarantine_path"]

    kept = {
        value
        for database in (db, world.db)
        for rows in dump(database).values()
        for row in rows
        for value in row
    }

    for path in (imported, held):
        found = os.lstat(path)
        assert kept.isdisjoint({found.st_dev, found.st_ino})

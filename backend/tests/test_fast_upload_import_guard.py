"""The import's guards for a file of an Import without review upload: a
server-made commit that meets a library track with the same audio before the
move, or only once its file is placed, is skipped when the title, artist and
album also match, and held as a conflict when they differ; a commit a person
made is never skipped. A skipped file's work copy, placed file and created art
are cleaned up as for a conflict, and its staged source is given back from
``duplicate`` only."""

import json
import os
from collections.abc import Callable
from pathlib import Path
from typing import Any, Unpack

import pytest

from app.services import upload_placement
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import add_track, sql
from tests.owned_database import add_test_user
from tests.upload_commit_fixtures import FakeCoverArt, journal, reservations
from tests.upload_publish_fixtures import (
    library_track,
    make_publisher,
    meta_row,
    prepared_commit,
    track_row,
)
from tests.upload_validation_fixtures import item_row

FINAL = {"v": 1, "title": "Airbag", "artist": "Radiohead", "album": "OK Computer"}


def _commit(db: OwnedTestDatabase, music: Path, *, decided_by: str) -> dict:
    """A ``prepared`` commit of an Import without review upload, with its work
    copy and work reservation on disk and art it created journaled."""
    commit = prepared_commit(db, music)
    owner = commit["owner_id"]
    sql(
        db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (owner, commit["batch_uuid"]),
    )
    sql(
        db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND item_uuid = ?",
        (owner, commit["item_uuid"]),
    )
    sql(
        db,
        "UPDATE upload_commit_journal SET decided_by = ?, final_metadata = ?, cover_art_id = 500,"
        " cover_art_created = 1 WHERE owner_id = ? AND operation_uuid = ?",
        (decided_by, json.dumps(FINAL), owner, commit["op"]),
    )
    commit["work"].write_bytes(commit["content"])
    sql(
        db,
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, "
        "lease_boot_id, created_at) VALUES (?, 'upload_work', ?, ?, NULL, 0)",
        (owner, commit["op"], len(commit["content"])),
    )
    return commit


def _library_copy(
    db: OwnedTestDatabase,
    music: Path,
    *,
    title: str = "Airbag",
    artist: str = "Radiohead",
    album: str = "OK Computer",
) -> str:
    track = library_track(db, music)
    sql(
        db,
        "UPDATE trackmetadata SET title = ?, artist = ?, album = ? WHERE uuid_id = ?",
        (title, artist, album, track),
    )
    return track


def _rows(db: OwnedTestDatabase, commit: dict, purpose: str) -> list[dict]:
    return [
        r
        for r in reservations(db, commit["owner_id"])
        if r["purpose"] == purpose and r["subject_ref"] in (commit["op"], commit["item_uuid"])
    ]


def _publish(
    db: OwnedTestDatabase,
    music: Path,
    commit: dict,
    seam: Callable[[str], object] | None = None,
) -> tuple[str, FakeCoverArt]:
    covers = FakeCoverArt()
    outcome = make_publisher(db, music, cover_art=covers, seam=seam)(journal(db, commit))
    return outcome, covers


def _after_the_move(
    db: OwnedTestDatabase, music: Path, commit: dict, effect: Callable[[Path], str]
) -> tuple[Callable[[str], None], dict[str, Any]]:
    """The commit's final name moved into a folder of the owner's library, and
    a seam that runs ``effect`` once the file is placed there, just before the
    insert's transaction (the copy is found by the guard in that transaction)."""
    root = upload_placement.owner_library_root(music, db.get_user(commit["owner_id"]))
    sql(
        db,
        "UPDATE upload_commit_journal SET final_path = ? WHERE owner_id = ? AND operation_uuid = ?",
        (str(root / "Radiohead" / "OK Computer" / "Airbag.flac"), commit["owner_id"], commit["op"]),
    )
    seen = {}

    def seam(name: str) -> None:
        if name == "before_insert_commit" and not seen:
            seen["final"] = Path(journal(db, commit)["final_path"])
            seen["track"] = effect(seen["final"])

    return seam, seen


def _held_with_source_kept(db: OwnedTestDatabase, commit: dict, track: str) -> None:
    item = item_row(db, commit)
    assert (item["state"], item["hold_reason"]) == ("duplicate_conflict", None)
    assert json.loads(item["conflict_track_uuids"]) == [track]
    assert journal(db, commit)["state"] == "duplicate_conflict"
    assert commit["source"].read_bytes() == commit["content"]
    assert len(_rows(db, commit, "upload_source")) == 1


def test_a_server_made_import_whose_copy_has_the_same_tags_is_skipped(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _commit(db, music, decided_by="server")
    track = _library_copy(db, music, title=" airbag", album="ok computer")

    outcome, covers = _publish(db, music, commit)

    assert outcome == "duplicate"
    assert journal(db, commit)["state"] == "duplicate_conflict"
    item = item_row(db, commit)
    assert (item["state"], item["duplicate_kind"], item["result_track_uuid"]) == (
        "duplicate",
        "exact",
        track,
    )
    assert (item["hold_reason"], item["conflict_track_uuids"]) == (None, None)
    assert track_row(db, commit["track"]) is None
    assert not commit["work"].exists()
    assert _rows(db, commit, "upload_work") == []
    assert covers.released == [500]
    assert not commit["source"].exists()
    assert _rows(db, commit, "upload_source") == []


def test_the_skip_names_the_first_copy_whose_tags_match(db: OwnedTestDatabase, music: Path) -> None:
    commit = _commit(db, music, decided_by="server")
    _library_copy(db, music, title="Lucky")
    track = _library_copy(db, music)

    assert _publish(db, music, commit)[0] == "duplicate"

    assert item_row(db, commit)["result_track_uuid"] == track


@pytest.mark.parametrize("field", ["title", "artist", "album"])
def test_a_server_made_import_whose_copy_has_other_tags_is_held_with_its_source(
    db: OwnedTestDatabase, music: Path, field: str
) -> None:
    commit = _commit(db, music, decided_by="server")
    track = _library_copy(db, music, **{field: "Something else"})

    outcome, covers = _publish(db, music, commit)

    assert outcome == "duplicate_conflict"
    _held_with_source_kept(db, commit, track)
    assert not commit["work"].exists()
    assert covers.released == [500]


def test_a_commit_a_person_made_is_never_skipped(db: OwnedTestDatabase, music: Path) -> None:
    commit = _commit(db, music, decided_by="user")
    track = _library_copy(db, music)

    outcome, _ = _publish(db, music, commit)

    assert outcome == "duplicate_conflict"
    _held_with_source_kept(db, commit, track)


def test_the_conflict_record_answers_the_skip_and_the_hold(
    db: OwnedTestDatabase, music: Path
) -> None:
    skipped = _commit(db, music, decided_by="server")
    same = _library_copy(db, music)
    held = _commit(db, music, decided_by="user")

    assert (
        db.record_upload_commit_conflict(
            owner_id=skipped["owner_id"], operation_uuid=skipped["op"], track_uuids=[same], now=2000
        )
        == "duplicate"
    )
    assert (
        db.record_upload_commit_conflict(
            owner_id=held["owner_id"], operation_uuid=held["op"], track_uuids=[same], now=2000
        )
        == "duplicate_conflict"
    )
    assert (
        db.record_upload_commit_conflict(
            owner_id=held["owner_id"], operation_uuid=held["op"], track_uuids=[same], now=2001
        )
        is None
    )


def test_a_copy_found_after_the_move_with_the_same_tags_is_skipped(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _commit(db, music, decided_by="server")
    seam, seen = _after_the_move(
        db, music, commit, lambda final: _library_copy(db, music, album="OK COMPUTER")
    )

    outcome, covers = _publish(db, music, commit, seam)

    assert outcome == "duplicate"
    assert journal(db, commit)["state"] == "duplicate_conflict"
    item = item_row(db, commit)
    assert (item["state"], item["duplicate_kind"], item["result_track_uuid"]) == (
        "duplicate",
        "exact",
        seen["track"],
    )
    assert (item["hold_reason"], item["conflict_track_uuids"]) == (None, None)
    assert track_row(db, commit["track"]) is None
    assert not os.path.lexists(seen["final"])
    assert not seen["final"].parent.exists()  # the folder made for it is pruned
    assert not commit["work"].exists()
    assert _rows(db, commit, "upload_work") == []
    assert covers.released == [500]
    assert not commit["source"].exists()
    assert _rows(db, commit, "upload_source") == []


def test_a_placed_file_whose_path_a_track_now_names_is_never_removed(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _commit(db, music, decided_by="server")

    def copy_and_a_track_on_the_path(final: Path) -> str:
        add_track(db, final, owner_id=add_test_user(db, "bob"))
        return _library_copy(db, music)

    seam, seen = _after_the_move(db, music, commit, copy_and_a_track_on_the_path)

    outcome, _ = _publish(db, music, commit, seam)

    assert outcome == "duplicate"
    assert item_row(db, commit)["state"] == "duplicate"
    assert seen["final"].read_bytes() == commit["content"]


def test_a_copy_found_after_the_move_with_other_tags_is_held_with_its_source(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _commit(db, music, decided_by="server")
    seam, seen = _after_the_move(
        db, music, commit, lambda final: _library_copy(db, music, artist="Muse")
    )

    outcome, covers = _publish(db, music, commit, seam)

    assert outcome == "duplicate_conflict"
    _held_with_source_kept(db, commit, seen["track"])
    assert not os.path.lexists(seen["final"])
    assert covers.released == [500]


# ── two identical files in one upload, both checked before either imports ──

from tests.upload_commit_fixtures import make_commit_worker  # noqa: E402
from tests.upload_validation_fixtures import (  # noqa: E402
    FakeProbe,
    ProbeKwargs,
    detected,
    make_worker,
    stage_item,
)


def _two_identical_files(db: OwnedTestDatabase, music: Path) -> list[dict]:
    """Two files with the same audio, staged in one Import without review upload."""
    first = stage_item(db, music / ".uploads", content=b"twice")
    second = stage_item(
        db, music / ".uploads", content=b"twice", batch_uuid=first["batch_uuid"], filename="b.flac"
    )
    sql(
        db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (first["owner_id"], first["batch_uuid"]),
    )
    sql(
        db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (first["owner_id"], first["batch_uuid"]),
    )
    return [first, second]


class _ProbeByFolder(FakeProbe):
    """The probe's answer for a file of each item's folder (its staged source
    at the check, its work copy at the import): that item's own title."""

    def __init__(self, titles: dict[Path, str]) -> None:
        super().__init__()
        self.titles = titles

    def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> object:
        self.result = detected(title=self.titles[Path(path).parent])
        return super().__call__(path, **kwargs)


@pytest.mark.parametrize(
    "second_title, ends", [("Airbag", "duplicate"), ("Lucky", "duplicate_conflict")]
)
def test_two_identical_files_of_one_upload_both_import_and_the_second_meets_the_first(
    db: OwnedTestDatabase, music: Path, second_title: str, ends: str
) -> None:
    items = _two_identical_files(db, music)
    probe = _ProbeByFolder(
        {items[0]["source"].parent: "Airbag", items[1]["source"].parent: second_title}
    )
    checker = make_worker(db, music / ".uploads", probe=probe)
    assert [checker.process_one(), checker.process_one()] == [
        "committing",
        "committing",
    ]  # rule 4 for both
    importer = make_commit_worker(db, music, probe=probe, after_prepared=make_publisher(db, music))

    assert importer.process_one() == "imported"
    [first] = [i for i in items if item_row(db, i)["state"] == "imported"]
    [second] = [i for i in items if i is not first]
    track = item_row(db, first)["result_track_uuid"]
    kept = (track_row(db, track), meta_row(db, track))
    placed = Path(journal_of(db, first)["final_path"])

    assert importer.process_one() == ends

    assert (track_row(db, track), meta_row(db, track)) == kept  # the first's track is never touched
    assert placed.read_bytes() == b"twice"
    row = item_row(db, second)
    assert row["hold_reason"] is None
    if ends == "duplicate":
        assert (row["state"], row["duplicate_kind"], row["result_track_uuid"]) == (
            "duplicate",
            "exact",
            track,
        )
        assert not second["source"].exists()
    else:
        assert row["state"] == "duplicate_conflict"
        assert json.loads(row["conflict_track_uuids"]) == [track]
        assert second["source"].read_bytes() == b"twice"
    assert sql(db, "SELECT COUNT(*) AS n FROM tracks")[0]["n"] == 1


def journal_of(db: OwnedTestDatabase, staged: dict) -> dict:
    [row] = sql(
        db,
        "SELECT * FROM upload_commit_journal WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return row

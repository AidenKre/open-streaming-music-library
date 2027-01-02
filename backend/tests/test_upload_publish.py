"""The publisher moves the prepared work file to its final path (no-replace
link under the organizer lock, journal ``moved``, work link removed), then
inserts track, metadata, identity and FTS in one transaction that also marks
the item and journal ``imported``; the identity worker is woken only after that
commit. Prepared state comes from the real commit worker."""

import errno
import json
import os
import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn, TypedDict, Unpack

import pytest

from app.services.audio_identity import AudioIdentity, ExactUnavailable
from app.services.upload_publish import SEAM_POINTS, SimulatedCrash, UploadPublisher
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.owned_database import add_test_user
from tests.rows import must
from tests.upload_commit_fixtures import (
    FakeExact,
    FakeTagWriter,
    accept,
    journal,
    library_root,
    make_commit_worker,
    ready_item,
    reservations,
)
from tests.upload_publish_fixtures import (
    FakeSignal,
    PublisherOptions,
    RecordingSeam,
    identity_of,
    item_state_via_new_connection,
    library_track,
    make_publisher,
    meta_row,
    track_row,
)
from tests.upload_validation_fixtures import exact_for, item_row, print_of, stage_item


class _WorkerOptions(TypedDict, total=False):
    exact: FakeExact
    tag_writer: FakeTagWriter


def _publish(
    db: OwnedTestDatabase,
    music: Path,
    *,
    edits: dict[str, str] | None = None,
    write_tags: bool = False,
    ready: dict[str, AudioIdentity] | None = None,
    publisher: UploadPublisher | None = None,
    worker: _WorkerOptions | None = None,
    **publisher_kwargs: Unpack[PublisherOptions],
) -> tuple[dict, object]:
    """Accept an item and run the real commit worker with the publisher."""
    staged = ready_item(db, music / ".uploads", **(ready or {}))
    commit = accept(db, staged, edits=edits, write_tags=write_tags)
    publisher = publisher or make_publisher(db, music, **publisher_kwargs)
    outcome = make_commit_worker(
        db, music, after_prepared=publisher, **(worker or {})
    ).process_one()
    return commit, outcome


def _final_path(db: OwnedTestDatabase, commit: dict) -> str:
    return journal(db, commit)["final_path"]


def test_happy_path_publishes_the_track(db: OwnedTestDatabase, music: Path) -> None:
    commit, outcome = _publish(db, music, edits={"title": "New"})

    assert outcome == "imported"
    row = journal(db, commit)
    final = row["final_path"]
    assert os.path.isfile(final)
    assert final.startswith(str(library_root(db, music, commit["owner_id"])) + os.sep)
    assert Path(final).read_bytes() == b"audio-A"
    assert not commit["work"].exists()
    assert not commit["source"].exists()  # given back after the import

    track = must(track_row(db, commit["track"]))
    assert track["file_path"] == final
    assert track["owner_id"] == commit["owner_id"]
    meta = meta_row(db, commit["track"])
    assert meta["title"] == "New"
    assert meta["codec"] == "flac"
    [names] = sql(
        db,
        "SELECT a.name AS artist, b.name AS album FROM trackmetadata m"
        " LEFT JOIN artists a ON a.id = m.artist_id LEFT JOIN albums b ON b.id = m.album_id"
        " WHERE m.uuid_id = ?",
        (commit["track"],),
    )
    assert names == {"artist": "Radiohead", "album": "OK Computer"}

    item = item_row(db, commit)
    assert item["state"] == "imported"
    assert item["result_track_uuid"] == commit["track"]
    assert item["result_revision"] == track["revision"]
    assert item["error_code"] is None
    assert row["state"] == "imported"
    assert [
        r for r in reservations(db, commit["owner_id"]) if r["subject_ref"] == commit["op"]
    ] == []
    assert sql(db, "SELECT rowid FROM fts_tracks WHERE fts_tracks MATCH 'New'") != []


def test_the_identity_row_carries_the_digest_and_the_track_the_final_size(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit, outcome = _publish(db, music)

    assert outcome == "imported"
    row = identity_of(db, commit["track"])
    assert row["exact_state"] == "current"
    assert row["exact_digest"] == exact_for(b"audio-A").digest
    assert must(track_row(db, commit["track"]))["file_size"] == len(b"audio-A")


def test_only_an_import_whose_audio_has_no_hash_yet_is_stored_pending(
    db: OwnedTestDatabase, music: Path
) -> None:
    exact = FakeExact()
    exact.result = ExactUnavailable("failed", "decode_error")
    not_hashed = AudioIdentity(
        exact=ExactUnavailable("failed", "timeout"), tool_versions=None, computed_at=1700
    )

    def stored(ready: dict[str, AudioIdentity]) -> tuple[str, str | None]:
        commit, outcome = _publish(
            db, music, edits={"title": "T"}, write_tags=True, ready=ready, worker={"exact": exact}
        )
        assert outcome == "imported"
        row = identity_of(db, commit["track"])
        return row["exact_state"], row["exact_digest"]

    assert stored({}) == ("current", exact_for(b"audio-A").digest)
    assert stored({"identity": not_hashed}) == ("pending", None)


def test_without_a_print_the_fingerprint_is_unavailable_when_no_fingerprinter(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit, outcome = _publish(db, music, fingerprinter_present=False)

    assert outcome == "imported"
    assert identity_of(db, commit["track"])["fp_state"] == "unavailable"


def test_without_a_print_the_fingerprint_is_pending_when_a_fingerprinter_exists(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit, outcome = _publish(db, music, fingerprinter_present=True)

    assert outcome == "imported"
    assert identity_of(db, commit["track"])["fp_state"] == "pending"


def test_a_current_staged_print_is_stored_with_the_track(
    db: OwnedTestDatabase, music: Path
) -> None:
    identity = AudioIdentity(
        exact=exact_for(b"audio-A"),
        tool_versions="ffmpeg 8.1",
        computed_at=1700,
        fingerprint=print_of(),
    )

    commit, outcome = _publish(db, music, ready={"identity": identity})

    assert outcome == "imported"
    assert identity_of(db, commit["track"])["fp_state"] == "current"
    assert (
        len(
            sql(
                db,
                "SELECT uuid_id FROM track_audio_fingerprint WHERE uuid_id = ?",
                (commit["track"],),
            )
        )
        == 1
    )


def test_the_identity_worker_is_woken_only_after_the_commit(
    db: OwnedTestDatabase, music: Path
) -> None:
    holder = {}
    signal = FakeSignal(
        probe=lambda: item_state_via_new_connection(db, holder["commit"]) == "imported"
    )
    staged = ready_item(db, music / ".uploads")
    holder["commit"] = accept(db, staged)

    outcome = make_commit_worker(
        db, music, after_prepared=make_publisher(db, music, identity_signal=signal)
    ).process_one()

    assert outcome == "imported"
    assert signal.notifies == 1
    assert signal.observed == [True]


def test_the_seams_fire_in_order(db: OwnedTestDatabase, music: Path) -> None:
    seam = RecordingSeam()

    _commit, outcome = _publish(db, music, seam=seam)

    assert outcome == "imported"
    assert [p for p in seam.points if p.startswith("after_")][:4] == [
        "after_link",
        "after_moved_journal",
        "after_work_unlink",
        "after_insert_commit",
    ]
    assert set(seam.points) <= set(SEAM_POINTS)


def _crash(db: OwnedTestDatabase, music: Path, point: str) -> dict:
    seam = RecordingSeam(crash_at=point)
    staged = ready_item(db, music / ".uploads")
    commit = accept(db, staged, edits={"title": "New"})
    worker = make_commit_worker(db, music, after_prepared=make_publisher(db, music, seam=seam))
    with pytest.raises(SimulatedCrash):
        worker.process_one()
    assert seam.points[-1] == point  # nothing after the crash point ran
    return commit


def test_a_crash_after_the_link_leaves_both_names_and_a_prepared_journal(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _crash(db, music, "after_link")

    row = journal(db, commit)
    assert row["state"] == "prepared"
    assert os.path.exists(commit["work"]) and os.path.exists(row["final_path"])
    assert os.path.samefile(commit["work"], row["final_path"])
    assert track_row(db, commit["track"]) is None
    assert item_row(db, commit)["state"] == "committing"


def test_a_crash_after_the_moved_journal_keeps_the_work_link(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _crash(db, music, "after_moved_journal")

    row = journal(db, commit)
    assert row["state"] == "moved"
    assert os.path.samefile(commit["work"], row["final_path"])
    assert track_row(db, commit["track"]) is None


def test_a_crash_after_the_work_unlink_keeps_the_reservation(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _crash(db, music, "after_work_unlink")

    row = journal(db, commit)
    assert row["state"] == "moved"
    assert not commit["work"].exists()
    assert os.path.isfile(row["final_path"])
    assert track_row(db, commit["track"]) is None
    assert [
        r
        for r in reservations(db, commit["owner_id"])
        if r["purpose"] == "upload_work" and r["subject_ref"] == commit["op"]
    ] != []


def test_a_crash_after_the_insert_commit_is_already_imported(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _crash(db, music, "after_insert_commit")

    assert item_row(db, commit)["state"] == "imported"
    assert track_row(db, commit["track"]) is not None


def test_another_users_identical_track_does_not_block_this_users_commit(
    db: OwnedTestDatabase, music: Path
) -> None:
    other = add_test_user(db, "other")
    library_track(db, music, b"audio-A", owner_id=other)

    commit, outcome = _publish(db, music)

    assert outcome == "imported"
    assert item_row(db, commit)["state"] == "imported"


def test_write_tags_publishes_the_tagged_work_copy(db: OwnedTestDatabase, music: Path) -> None:
    from tests.upload_commit_fixtures import FakeTagWriter

    writer = FakeTagWriter(extra=b"+tags")

    commit, outcome = _publish(
        db, music, edits={"title": "New"}, write_tags=True, worker={"tag_writer": writer}
    )

    assert outcome == "imported"
    assert Path(_final_path(db, commit)).read_bytes() == b"audio-A+tags"
    assert json.loads(journal(db, commit)["final_metadata"])["title"] == "New"


def test_the_final_name_is_made_durable_before_the_journal_says_moved(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The new directory entry of the final file is synced (its parent directory
    fsynced) after the link and before the journal says ``moved``, so the row,
    the source unlink and the name cannot outlive it."""
    from app.services.upload_receipt import ReceiptFiles

    events = []
    real_sync = ReceiptFiles.sync_dir
    real_moved: Callable[..., bool] = db.mark_upload_commit_moved

    def sync_dir(self: ReceiptFiles, path: Path) -> None:
        events.append(("sync", os.fspath(path)))
        return real_sync(self, path)

    def moved(**kwargs: object) -> bool:
        events.append(("moved",))
        return real_moved(**kwargs)

    monkeypatch.setattr(ReceiptFiles, "sync_dir", sync_dir)
    monkeypatch.setattr(db, "mark_upload_commit_moved", moved)
    seam = RecordingSeam()

    def recording_seam(name: str) -> None:
        events.append(("seam", name))
        seam(name)

    commit, outcome = _publish(db, music, seam=recording_seam)

    assert outcome == "imported"
    final = must(track_row(db, commit["track"]))["file_path"]
    parent = os.fspath(os.path.dirname(final))
    linked = events.index(("seam", "before_link"))
    synced = [i for i, e in enumerate(events) if e == ("sync", parent) and i > linked]
    assert synced, events
    assert synced[0] < events.index(("moved",)), events


def _remembered_files(db: OwnedTestDatabase) -> list[dict]:
    return sql(db, "SELECT owner_id, sha256, byte_length, track_uuid FROM uploaded_files")


def test_an_imported_selected_file_is_remembered_with_the_new_track(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit, outcome = _publish(db, music)

    assert outcome == "imported"
    item = item_row(db, commit)
    assert _remembered_files(db) == [
        {
            "owner_id": commit["owner_id"],
            "sha256": item["expected_sha256"],
            "byte_length": item["expected_bytes"],
            "track_uuid": commit["track"],
        }
    ]


def test_the_remembered_file_is_written_in_the_transaction_of_the_track(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.database.core import DatabaseCore

    original: Callable[..., None] = DatabaseCore._record_uploaded_file_in

    def record_then_fail(conn: sqlite3.Connection, **values: object) -> NoReturn:
        original(conn, **values)
        raise RuntimeError("injected after the track insert")

    monkeypatch.setattr(DatabaseCore, "_record_uploaded_file_in", staticmethod(record_then_fail))
    staged = ready_item(db, music / ".uploads")
    commit = accept(db, staged)
    publisher = make_publisher(db, music)

    outcome = make_commit_worker(db, music, after_prepared=publisher).process_one()

    assert outcome != "imported"
    assert track_row(db, commit["track"]) is None
    assert _remembered_files(db) == []
    assert item_row(db, commit)["state"] != "imported"


def test_deleting_the_track_removes_the_remembered_file(db: OwnedTestDatabase, music: Path) -> None:
    commit, outcome = _publish(db, music)
    assert outcome == "imported" and len(_remembered_files(db)) == 1

    with db._connection(commit=True) as conn:
        db._delete_track_in(conn, commit["track"], owner_id=commit["owner_id"])

    assert _remembered_files(db) == []


def test_an_imported_zip_member_is_not_remembered(db: OwnedTestDatabase, music: Path) -> None:
    root = music / ".uploads"
    parent = stage_item(db, root, state="validating", content=b"zip-bytes")
    sql(
        db,
        "UPDATE upload_items SET kind = 'zip', state = 'expanded' WHERE owner_id = "
        "? AND item_uuid = ?",
        (parent["owner_id"], parent["item_uuid"]),
    )
    member = ready_item(db, root, batch_uuid=parent["batch_uuid"])
    sql(
        db,
        "UPDATE upload_items SET parent_item_uuid = ?, member_order_key = 'a.flac'"
        " WHERE owner_id = ? AND item_uuid = ?",
        (parent["item_uuid"], member["owner_id"], member["item_uuid"]),
    )
    commit = accept(db, member)

    outcome = make_commit_worker(db, music, after_prepared=make_publisher(db, music)).process_one()

    assert outcome == "imported"
    assert track_row(db, commit["track"]) is not None
    assert _remembered_files(db) == []


def _art_gone_then_journal_refused(
    db: OwnedTestDatabase,
    music: Path,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    refuse: Callable[..., bool],
) -> object:
    """A moved journal whose art row vanished; the image is made again from the
    file and the journal write for it is refused by ``refuse``."""
    from app.services.cover_art_manager import CoverArtContext, CoverArtManager
    from tests.upload_commit_fixtures import FakeArt, FakeProbe
    from tests.upload_recovery_fixtures import png
    from tests.upload_validation_fixtures import detected

    manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
    image = png()
    publisher = make_publisher(
        db, music, cover_art=manager, extract_art=lambda path, **kwargs: image
    )
    commit = accept(db, ready_item(db, music / ".uploads"))
    monkeypatch.setattr(db, "record_upload_publish_art", refuse)

    def after_prepared(prepared: dict) -> str:
        sql(db, "DELETE FROM cover_arts WHERE id = ?", (journal(db, commit)["cover_art_id"],))
        return publisher(prepared)

    meta = {**detected(), "has_album_art": True}
    return make_commit_worker(
        db,
        music,
        cover_art=manager,
        after_prepared=after_prepared,
        probe=FakeProbe(meta),
        art=FakeArt(image),
    ).process_one()


def test_art_made_again_is_released_when_the_journal_refuses_to_name_it(
    db: OwnedTestDatabase, music: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    outcome = _art_gone_then_journal_refused(
        db, music, tmp_path, monkeypatch, lambda **kwargs: False
    )

    assert outcome == "failed"
    assert sql(db, "SELECT id FROM cover_arts") == []


def test_art_made_again_is_released_when_the_journal_write_raises(
    db: OwnedTestDatabase, music: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def refuse(**kwargs: object) -> NoReturn:
        raise OSError(errno.ENOSPC, "No space left on device")

    outcome = _art_gone_then_journal_refused(db, music, tmp_path, monkeypatch, refuse)

    assert outcome == "failed"
    assert sql(db, "SELECT id FROM cover_arts") == []

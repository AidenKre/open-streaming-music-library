"""A fault on the server's side is told as what it is: a staged file changed on its
disk, a library folder refused after the preparation, a failure that waited for a
full disk, and a cover that could not be read."""

import json
import logging
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest

from app.services import cover_art_manager
from app.services.import_outcome import ImportOutcome
from app.services.metadata import TagWriteError
from app.services.upload_publish import SimulatedCrash
from app.services.upload_recovery import clean_finished_journal, reconcile_upload_commits
from app.services.waiting_work import LOOK_INTERVAL_S, WaitingWork
from app.services.work_pool import WorkLevel
from tests.cover_art_manager_fixtures import create_manager
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.name_clash_rig import META, ImportRig
from tests.pool_rig import no_room_question
from tests.sqlite_helpers import sqlite_error
from tests.upload_commit_fixtures import (
    NOW,
    CommitPool,
    FakeArt,
    FakeCoverArt,
    FakeExact,
    FakeProbe,
    FakeTagWriter,
    accept,
    journal,
    library_root,
    make_commit_worker,
    ready_item,
)
from tests.upload_publish_fixtures import (
    RecordingSeam,
    make_publisher,
    prepared_commit,
    track_row,
)
from tests.upload_recovery_fixtures import png
from tests.upload_validation_fixtures import detected, item_row

STORED_CHANGED = "This file changed on the server after it was received. Add it again to upload it."
UNUSABLE = (
    "This account's music folder on the server is not usable. The server's admin needs to fix it."
)


def _accepted(db: OwnedTestDatabase, music: Path) -> dict:
    return accept(db, ready_item(db, music / ".uploads"))


def _accepted_with_tags(db: OwnedTestDatabase, music: Path) -> dict:
    staged = ready_item(db, music / ".uploads")
    return accept(db, staged, edits={"title": "New"}, write_tags=True)


def _refusal(db: OwnedTestDatabase, commit: dict) -> tuple:
    item = item_row(db, commit)
    return item["state"], item["error_code"], item["error_message"], item["error_retryable"]


def _lines(caplog: pytest.LogCaptureFixture, part: str) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and part in r.getMessage()
    ]


def test_a_staged_file_changed_on_the_server_has_an_error_of_its_own(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _accepted(db, music)
    commit["source"].write_bytes(b"audio-B")

    assert make_commit_worker(db, music).process_one() == "failed"

    assert _refusal(db, commit) == ("failed", "upload_stored_file_changed", STORED_CHANGED, 0)


def test_a_file_that_changes_while_the_tag_tool_fails_on_it_is_told_as_changed(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _accepted_with_tags(db, music)

    class DamagingWriter(FakeTagWriter):
        def __call__(self, source: Path, *args: object, **kwargs: object) -> None:
            Path(source).write_bytes(b"audio-B")
            raise TagWriteError("tag write failed")

    worker = make_commit_worker(db, music, tag_writer=DamagingWriter())

    assert worker.process_one() == "failed"

    assert _refusal(db, commit)[:2] == ("failed", "upload_stored_file_changed")


def test_a_tag_tool_that_fails_on_an_unchanged_file_is_still_a_tag_write_failure(
    db: OwnedTestDatabase, music: Path
) -> None:
    # The second commit, of a changed file, is what the old code cannot tell apart.
    writer = FakeTagWriter()
    writer.raises = TagWriteError("tag write failed")
    worker = make_commit_worker(db, music, tag_writer=writer)
    sound = _accepted_with_tags(db, music)

    assert worker.process_one() == "failed"
    changed = _accepted_with_tags(db, music)
    changed["source"].write_bytes(b"audio-B")
    assert worker.process_one() == "failed"

    assert _refusal(db, sound)[:2] == ("review_ready", "tag_write_failed")
    assert _refusal(db, changed)[:2] == ("failed", "upload_stored_file_changed")


def test_a_source_that_vanishes_under_the_tag_tool_is_told_as_missing(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _accepted_with_tags(db, music)

    class RemovingWriter(FakeTagWriter):
        def __call__(self, source: Path, *args: object, **kwargs: object) -> None:
            Path(source).unlink()
            raise TagWriteError("tag write failed")

    assert make_commit_worker(db, music, tag_writer=RemovingWriter()).process_one() == "failed"

    assert _refusal(db, commit)[:2] == ("failed", "upload_source_missing")


@pytest.mark.requires_chmod_denial
def test_a_source_that_cannot_be_read_after_the_tag_tool_failed_keeps_the_tag_failure(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _accepted_with_tags(db, music)

    class LockingWriter(FakeTagWriter):
        def __call__(self, source: Path, *args: object, **kwargs: object) -> None:
            Path(source).chmod(0)
            raise TagWriteError("tag write failed")

    assert make_commit_worker(db, music, tag_writer=LockingWriter()).process_one() == "failed"

    assert _refusal(db, commit)[:2] == ("review_ready", "tag_write_failed")


def test_a_stop_while_the_tag_tool_runs_reads_the_source_no_more(
    db: OwnedTestDatabase, music: Path, caplog: pytest.LogCaptureFixture
) -> None:
    _accepted_with_tags(db, music)

    class StoppedWriter(FakeTagWriter):
        def __call__(self, source: Path, *args: object, **kwargs: object) -> None:
            worker.request_stop()
            Path(source).unlink()  # a second read would now say the source is missing
            raise TagWriteError("tag write failed")

    worker = make_commit_worker(db, music, tag_writer=StoppedWriter())

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert worker.process_one() == "interrupted"  # nothing recorded: given back

    [line] = _lines(caplog, "stopped by the shutdown")
    assert line.endswith("TagWriteError")


def _link_library_out(db: OwnedTestDatabase, music: Path, outside: Path) -> None:
    outside.mkdir()
    library_root(db, music, db.owner_id).symlink_to(outside, target_is_directory=True)


def test_a_library_folder_refused_after_the_preparation_ends_the_import_as_failed(
    db: OwnedTestDatabase, music: Path, tmp_path: Path
) -> None:
    commit = _accepted(db, music)
    publisher = make_publisher(db, music)

    def publish(prepared: dict) -> str:
        _link_library_out(db, music, tmp_path / "outside")
        return publisher(prepared)

    assert make_commit_worker(db, music, after_prepared=publish).process_one() == "failed"

    assert _refusal(db, commit)[:2] == ("review_ready", "upload_library_changed")
    assert journal(db, commit)["state"] == "failed"
    cancelled, _, _ = db.cancel_upload_item(
        commit["item_uuid"], owner_id=db.owner_id, from_states={"review_ready"}, now=NOW
    )
    assert cancelled


@pytest.mark.parametrize("work_copy", ["there", "gone"])
def test_a_start_with_a_refused_library_folder_records_the_prepared_import_as_failed(
    db: OwnedTestDatabase, music: Path, tmp_path: Path, work_copy: str
) -> None:
    commit = prepared_commit(db, music)
    if work_copy == "there":
        commit["work"].write_bytes(b"audio-A")
    _link_library_out(db, music, tmp_path / "outside")

    reconcile_upload_commits(
        db,
        publisher=make_publisher(db, music),
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=FakeCoverArt(),
        compute_exact=FakeExact(),
    )

    assert _refusal(db, commit)[:2] == ("review_ready", "upload_library_changed")
    assert journal(db, commit)["state"] == "failed"


def test_a_start_with_an_unreadable_library_folder_says_the_folder_is_unusable(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = prepared_commit(db, music)
    library_root(db, music, db.owner_id).symlink_to(music / "gone", target_is_directory=True)

    reconcile_upload_commits(
        db,
        publisher=make_publisher(db, music),
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=FakeCoverArt(),
        compute_exact=FakeExact(),
    )

    assert _refusal(db, commit) == ("review_ready", "library_folder_unusable", UNUSABLE, 0)


@pytest.mark.parametrize(
    ("crash", "work_copy"),
    [("after_link", "there"), ("after_link", "gone"), ("before_link", "there")],
)
def test_a_refused_library_folder_at_a_start_keeps_the_name_of_a_placed_file(
    db: OwnedTestDatabase, music: Path, tmp_path: Path, crash: str, work_copy: str
) -> None:
    commit = prepared_commit(db, music)
    commit["work"].write_bytes(b"audio-A")
    final = library_root(db, music, db.owner_id) / "Radiohead" / f"{commit['track']}.flac"
    sql(db, "UPDATE upload_commit_journal SET final_path = ?", (str(final),))
    final.parent.mkdir(parents=True)
    with pytest.raises(SimulatedCrash):
        make_publisher(db, music, seam=RecordingSeam(crash))(journal(db, commit))
    if work_copy == "gone":
        commit["work"].unlink()
    root = library_root(db, music, db.owner_id)
    outside = tmp_path / "outside"
    root.rename(outside)
    root.symlink_to(outside, target_is_directory=True)

    reconcile_upload_commits(
        db,
        publisher=make_publisher(db, music),
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=FakeCoverArt(),
        compute_exact=FakeExact(),
    )

    assert journal(db, commit)["state"] == "failed"
    assert journal(db, commit)["final_path"] == str(final)

    root.unlink()
    outside.rename(root)
    assert final.exists() == (crash == "after_link")
    assert clean_finished_journal(
        db,
        journal(db, commit),
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=FakeCoverArt(),
    )
    assert not final.exists()


def test_publishing_answers_a_broken_library_folder_as_importing_does(
    db: OwnedTestDatabase, music: Path, caplog: pytest.LogCaptureFixture
) -> None:
    root = library_root(db, music, db.owner_id)
    publisher = make_publisher(db, music)

    def publish(prepared: dict) -> str:
        root.symlink_to(music / "gone", target_is_directory=True)
        return publisher(prepared)

    published = _accepted(db, music)
    worker = make_commit_worker(
        db, music, after_prepared=publish, unusable_named=publisher.unusable_named
    )

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        assert worker.process_one() == "failed"
        imported = _accepted(db, music)
        assert worker.process_one() == "failed"

    answer = ("review_ready", "library_folder_unusable", UNUSABLE, 0)
    assert (_refusal(db, published), _refusal(db, imported)) == (answer, answer)
    assert len(_lines(caplog, "leads nowhere")) == 1


def test_a_record_that_waited_for_a_full_disk_is_written_without_a_slot(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit = _accepted_with_tags(db, music)
    writer = FakeTagWriter()
    writer.raises = TagWriteError("tag write failed")
    full = [True]
    slots = []
    real = db.fail_upload_commit

    # Reason: the real write's keywords are passed through untyped
    def record(**kwargs: Any) -> bool:  # noqa: ANN401
        if full[0]:
            raise sqlite_error("database or disk is full")
        slots.append(worker.slot)
        return real(**kwargs)

    monkeypatch.setattr(db, "fail_upload_commit", record)
    now = [0.0]
    waiting = WaitingWork(clock=lambda: now[0], reader=no_room_question)
    setup = CommitPool(db, query=lambda: WorkLevel.BULK)
    worker = setup.worker(db, music, tag_writer=writer, waiting_work=waiting)
    try:
        assert worker.process_one() == "error"
        full[0] = False
        now[0] = LOOK_INTERVAL_S
        waiting.pass_due(now[0])

        assert worker.held_work_level() is None
        worker.run_step()
    finally:
        setup.close()

    assert slots == [None]
    assert _refusal(db, commit)[:2] == ("review_ready", "tag_write_failed")
    assert waiting._entries == {}


COVER_LINE = "could not be read. If the song is imported"


def test_a_cover_that_cannot_be_read_is_told_and_is_there_after_the_next_start(
    db: OwnedTestDatabase,
    music: Path,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    meta = detected()
    meta["has_album_art"] = True
    commit = _accepted(db, music)
    worker = make_commit_worker(
        db,
        music,
        probe=FakeProbe(meta),
        art=FakeArt(None),
        after_prepared=make_publisher(db, music),
    )

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        assert worker.process_one() == "imported"

    assert len(_lines(caplog, COVER_LINE)) == 1
    monkeypatch.setattr(cover_art_manager, "extract_cover_art_bytes", lambda path: png())
    create_manager(tmp_path, db).backfill_cover_art()
    [row] = sql(db, "SELECT cover_art_id FROM trackmetadata WHERE uuid_id = ?", (commit["track"],))
    assert row["cover_art_id"] is not None


def test_a_cover_lost_between_import_and_publish_and_then_unreadable_is_told(
    db: OwnedTestDatabase, music: Path, caplog: pytest.LogCaptureFixture
) -> None:
    commit = _accepted(db, music)
    publisher = make_publisher(db, music)

    def publish(prepared: dict) -> str:
        meta = json.loads(prepared["final_metadata"])
        meta.update(has_album_art=True, cover_art_id=999)  # an image that is gone
        return publisher({**prepared, "final_metadata": json.dumps(meta)})

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        assert make_commit_worker(db, music, after_prepared=publish).process_one() == "imported"

    assert track_row(db, commit["track"]) is not None
    assert len(_lines(caplog, COVER_LINE)) == 1


@pytest.fixture
def import_rig(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Callable[[], ImportRig]:
    return lambda: ImportRig(tmp_path, monkeypatch)


def test_a_dropped_song_whose_cover_cannot_be_read_is_told(
    import_rig: Callable[[], ImportRig], caplog: pytest.LogCaptureFixture
) -> None:
    rig = import_rig()
    meta = META.model_copy(update={"has_album_art": True})

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        rig.organize(rig.source("a", "song.flac", b"one|t"), meta)

    [line] = _lines(caplog, COVER_LINE)
    assert '"song.flac"' in line


def test_a_dropped_song_that_is_not_imported_is_not_told_as_imported(
    import_rig: Callable[[], ImportRig], caplog: pytest.LogCaptureFixture
) -> None:
    rig = import_rig()
    meta = META.model_copy(update={"has_album_art": True})
    rig.organize(rig.source("a", "song.flac", b"one|t"), meta)
    caplog.clear()

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        outcome = rig.organize(rig.source("b", "song.flac", b"one|t"), meta)

    assert outcome is ImportOutcome.ALREADY_IN
    [line] = _lines(caplog, "could not be read")
    assert "If the song is imported" in line
    assert "it is imported without it" not in line

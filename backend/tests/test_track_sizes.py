"""A track's stored size (``tracks.file_size``) is the size of its file at the
moment the row is written, or NULL when the file cannot be read; never 0 for an
unknown. This file covers the insert paths (``add_track`` and the upload
publish), the tag edits and the conversions."""

import os
import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn
from unittest.mock import Mock, patch

import pytest

from app.database.track_writes import AudioColumns, ConversionResult, ConversionUndo
from app.database.tracks import SIZE_UNCHANGED
from app.models import Track
from app.models.track_meta_data import TrackMetaData
from app.services import audio_identity, journal_settle
from app.services import conversion as conversion_module
from app.services import track_editor as track_editor_module
from app.services.settle_check import Refresh, make_settle_refresh
from app.services.track_edit import WriteMode
from app.services.track_editor import MasterSwapPending, TrackEditor
from app.services.track_locks import TrackLocks
from tests import conversion_fixtures as conv
from tests.crash import Crash
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import add_journal, sql
from tests.identity_worker_fixtures import add_track as add_identity_track
from tests.lossy_conversion_fixtures import install_lossy_conversion_tools
from tests.replace_matrix_rig import master
from tests.rows import must, track_of
from tests.test_journal_settle import World as SettleWorld
from tests.test_journal_settle import _sql as settle_sql
from tests.test_journal_settle import run as settle_run
from tests.test_journal_settle import world as settle_world
from tests.track_editor_fixtures import _add_track, _db, _lib
from tests.upload_commit_fixtures import (
    FakeTagWriter,
    accept,
    journal,
    make_commit_worker,
    ready_item,
)
from tests.upload_publish_fixtures import make_publisher, track_row

# The tiny stand-in of an AAC master, and what the tag writer stand-in adds to a copy.
_TINY_M4A = b"tiny m4a master"
_LONGER_TAG_BLOCK = b"+a much longer tag block"
# A source file whose size differs from its converted copy's (the stand-in
# encoder's output is a few bytes).
_PADDING = b"#" * 40


def _track(path: Path) -> Track:
    return track_of(path, duration=287.5, track_number=None, disc_number=None)


def _plant_m4a(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(_TINY_M4A)


def _plant_source(path: Path, audio: str) -> None:
    path.write_bytes(master(audio, "T", "Art") + _PADDING)


def _size_of(db: OwnedTestDatabase, uuid_id: str) -> int | None:
    [row] = sql(db, "SELECT file_size FROM tracks WHERE uuid_id = ?", (uuid_id,))
    return row["file_size"]


def test_add_track_records_the_size_of_the_file(db: OwnedTestDatabase, tmp_path: Path) -> None:
    path = tmp_path / "lib" / "a.flac"
    path.parent.mkdir()
    path.write_bytes(b"x" * 1234)
    track = _track(path)

    assert db.add_track(track, owner_id=db.owner_id) is True

    assert _size_of(db, track.uuid_id) == 1234


def test_add_track_records_unknown_not_zero_for_a_file_that_cannot_be_read(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    track = _track(tmp_path / "lib" / "missing.flac")

    assert db.add_track(track, owner_id=db.owner_id) is True

    assert _size_of(db, track.uuid_id) is None


def test_an_upload_publish_records_the_size_of_the_final_file(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, ready_item(db, music / ".uploads"))
    publisher = make_publisher(db, music)

    outcome = make_commit_worker(db, music, after_prepared=publisher).process_one()

    assert outcome == "imported"
    final = journal(db, commit)["final_path"]
    size = os.stat(final).st_size
    assert size > 0
    assert _size_of(db, commit["track"]) == size


def test_an_upload_publish_whose_file_cannot_be_read_records_unknown(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit = accept(db, ready_item(db, music / ".uploads"))
    publisher = make_publisher(db, music)
    monkeypatch.setattr(audio_identity, "stat_snapshot", lambda path: None)

    outcome = make_commit_worker(db, music, after_prepared=publisher).process_one()

    assert outcome == "imported"
    assert must(track_row(db, commit["track"]))["file_size"] is None


# A tag edit: the size follows the file the edit leaves as the master.


def _row(db: OwnedTestDatabase, uuid_id: str) -> dict:
    [row] = sql(
        db, "SELECT file_path, file_size, revision FROM tracks WHERE uuid_id = ?", (uuid_id,)
    )
    return row


def _editor(library: Path) -> TrackEditor:
    return TrackEditor(library, library / ".staging")


def test_a_relocating_tag_edit_records_the_size_of_the_new_file(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(
        track_editor_module, "write_metadata_tags", FakeTagWriter(extra=_LONGER_TAG_BLOCK)
    )
    library = tmp_path / "music"
    audio = library / "owner" / "Old" / "song.m4a"
    _plant_m4a(audio)
    db = _db(tmp_path)
    track = _add_track(db, audio, "T", "Old")
    assert _row(db, track.uuid_id)["file_size"] == os.stat(audio).st_size

    _editor(library).apply_edit(
        _lib(db),
        track.uuid_id,
        {"artist": "A much longer artist name"},
        track.revision,
        WriteMode.db_and_master,
    )

    row = _row(db, track.uuid_id)
    assert row["file_path"] != str(audio)
    assert row["file_size"] == os.stat(row["file_path"]).st_size
    assert row["file_size"] != os.stat(audio).st_size if audio.exists() else True


def test_a_database_only_edit_leaves_a_known_size_as_it_was(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    path = tmp_path / "lib" / "a.flac"
    path.parent.mkdir()
    path.write_bytes(b"x" * 500)
    track = _track(path)
    assert db.add_track(track, owner_id=db.owner_id)

    _editor(tmp_path / "lib").apply_edit(
        _lib(db), track.uuid_id, {"title": "Another"}, track.revision, WriteMode.db_only
    )

    assert _row(db, track.uuid_id)["file_size"] == 500


def test_a_wav_edit_leaves_a_known_size_as_it_was(db: OwnedTestDatabase, tmp_path: Path) -> None:
    path = tmp_path / "lib" / "a.wav"
    path.parent.mkdir()
    path.write_bytes(b"x" * 500)
    track = _track(path)
    assert db.add_track(track, owner_id=db.owner_id)

    _, written = _editor(tmp_path / "lib").apply_edit(
        _lib(db), track.uuid_id, {"title": "Another"}, track.revision, WriteMode.db_and_master
    )

    assert written is False
    assert _row(db, track.uuid_id)["file_size"] == 500


def test_the_edit_writes_a_size_or_unknown_when_it_is_given_one(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    path = tmp_path / "lib" / "a.flac"
    path.parent.mkdir()
    path.write_bytes(b"x" * 500)
    track = _track(path)
    assert db.add_track(track, owner_id=db.owner_id)

    revision = db.apply_track_metadata_edit(
        track.uuid_id, {"title": "One"}, track.revision, owner_id=db.owner_id, file_size=777
    ).revision
    assert _row(db, track.uuid_id)["file_size"] == 777

    db.apply_track_metadata_edit(
        track.uuid_id, {"title": "Two"}, revision, owner_id=db.owner_id, file_size=None
    )
    assert _row(db, track.uuid_id)["file_size"] is None


def test_an_unchanged_size_with_a_new_path_is_refused_and_nothing_is_written(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    path = tmp_path / "lib" / "a.flac"
    path.parent.mkdir()
    path.write_bytes(b"x" * 500)
    track = _track(path)
    assert db.add_track(track, owner_id=db.owner_id)
    before = _row(db, track.uuid_id)

    with pytest.raises(ValueError):
        db.apply_track_metadata_edit(
            track.uuid_id,
            {"title": "Another"},
            track.revision,
            owner_id=db.owner_id,
            new_file_path=str(tmp_path / "lib" / "b.flac"),
            file_size=SIZE_UNCHANGED,
        )

    assert _row(db, track.uuid_id) == before
    assert [t.metadata.title for t in db.get_tracks()] == ["Airbag"]


def test_an_in_place_tag_edit_commits_the_size_of_the_staged_copy(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The commit comes before the swap: when the swap fails, the row already
    names the staged copy's size, the file that becomes the master."""
    monkeypatch.setattr(
        track_editor_module, "write_metadata_tags", FakeTagWriter(extra=_LONGER_TAG_BLOCK)
    )
    library = tmp_path / "music"
    audio = library / "owner" / "Art" / "song.m4a"
    _plant_m4a(audio)
    db = _db(tmp_path)
    track = _add_track(db, audio, "Old", "Art")
    old_size = os.stat(audio).st_size

    def refused(src: object, dst: object) -> NoReturn:
        raise OSError("simulated replace failure")

    monkeypatch.setattr(os, "replace", refused)
    with pytest.raises(MasterSwapPending):
        _editor(library).apply_edit(
            _lib(db),
            track.uuid_id,
            {"title": "A title that is a good deal longer than the old one"},
            track.revision,
            WriteMode.db_and_master,
        )

    [entry] = db.list_journal_entries()
    staged_size = os.stat(entry["temp_path"]).st_size
    assert staged_size != old_size
    assert os.stat(audio).st_size == old_size
    assert _row(db, track.uuid_id)["file_size"] == staged_size


def test_after_an_in_place_tag_edit_the_row_holds_the_size_of_the_file_on_disk(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(
        track_editor_module, "write_metadata_tags", FakeTagWriter(extra=_LONGER_TAG_BLOCK)
    )
    library = tmp_path / "music"
    audio = library / "owner" / "Art" / "song.m4a"
    _plant_m4a(audio)
    db = _db(tmp_path)
    track = _add_track(db, audio, "Old", "Art")
    old_size = os.stat(audio).st_size

    _editor(library).apply_edit(
        _lib(db),
        track.uuid_id,
        {"title": "A title that is a good deal longer than the old one"},
        track.revision,
        WriteMode.db_and_master,
    )

    row = _row(db, track.uuid_id)
    assert row["file_path"] == str(audio)
    assert os.stat(audio).st_size != old_size
    assert row["file_size"] == os.stat(audio).st_size


# A conversion: the size follows the file that becomes the master.


def _spy(
    db: OwnedTestDatabase, name: str, seen: list[dict], before: Callable[[], object] | None = None
) -> None:
    real = getattr(db, name)

    def spy(*args: object, **kwargs: object) -> object:
        if before is not None:
            before()
        seen.append(kwargs)
        return real(*args, **kwargs)

    setattr(db, name, spy)


def test_a_conversion_that_moves_the_file_records_the_size_of_the_moved_file(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    install_lossy_conversion_tools(monkeypatch, orch)
    source = conv._root(tmp_path) / "song.flac"
    _plant_source(source, "F")
    track = conv._add_track(db, source, codec="flac")
    old_size = _size_of(db, track.uuid_id)
    seen = []
    _spy(db, "complete_conversion_job", seen)

    orch.enqueue(conv._lib(orch), track.uuid_id, "aac", 192, track.revision)
    conv._run_submitted(coordinator)

    row = _row(db, track.uuid_id)
    assert row["file_path"] != str(source)
    size = os.stat(row["file_path"]).st_size
    assert size != old_size
    [commit] = seen
    assert commit["file_size"] == commit["result"].stat[0] == size
    assert row["file_size"] == size


def test_an_in_place_conversion_commits_the_size_of_the_staged_copy(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The commit comes before the swap: when the process dies at the swap, the
    row already names the staged copy's size, the file that becomes the master."""
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    install_lossy_conversion_tools(monkeypatch, orch)
    source = conv._root(tmp_path) / "song.mp3"
    _plant_source(source, "M3")
    track = conv._add_track(db, source, codec="mp3", bitrate_kbps=192.0)
    old_size = os.stat(source).st_size
    real_replace = os.replace

    def crash_at_the_swap(
        src: str | os.PathLike[str], dst: str | os.PathLike[str], *args: object, **kwargs: object
    ) -> None:
        if ".tagged." in str(src):
            raise Crash()
        return real_replace(src, dst, *args, **kwargs)

    monkeypatch.setattr(conversion_module.os, "replace", crash_at_the_swap)
    orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 128, track.revision)
    with pytest.raises(Crash):
        conv._run_submitted(coordinator)

    [entry] = db.list_journal_entries()
    staged_size = os.stat(entry["temp_path"]).st_size
    assert staged_size != old_size
    assert os.stat(source).st_size == old_size
    assert _size_of(db, track.uuid_id) == staged_size


def test_an_in_place_conversion_has_no_moment_with_a_stale_size(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Between the commit and the identity write the row holds the size of the
    file now at the path; the identity write stores it again from that file."""
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    install_lossy_conversion_tools(monkeypatch, orch)
    source = conv._root(tmp_path) / "song.mp3"
    _plant_source(source, "M3")
    track = conv._add_track(db, source, codec="mp3", bitrate_kbps=192.0)
    old_size = os.stat(source).st_size
    at_identity_write = []
    seen = []
    _spy(
        db,
        "write_conversion_identity",
        seen,
        before=lambda: at_identity_write.append(
            (_size_of(db, track.uuid_id), os.stat(source).st_size)
        ),
    )

    orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 128, track.revision)
    conv._run_submitted(coordinator)

    new_size = os.stat(source).st_size
    assert new_size != old_size
    assert at_identity_write == [(new_size, new_size)]
    [write] = seen
    assert write["stat"][0] == new_size
    assert _size_of(db, track.uuid_id) == new_size


def test_the_conversion_identity_write_stores_the_size_of_its_stat(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    path = tmp_path / "lib" / "a.flac"
    path.parent.mkdir()
    path.write_bytes(b"x" * 500)
    track = _track(path)
    assert db.add_track(track, owner_id=db.owner_id)
    identity = None  # no identity computed: the size is written all the same

    db.write_conversion_identity(track.uuid_id, identity, owner_id=db.owner_id, stat=(321, 1, 2))
    assert _size_of(db, track.uuid_id) == 321

    db.write_conversion_identity(track.uuid_id, identity, owner_id=db.owner_id, stat=None)
    assert _size_of(db, track.uuid_id) is None


# The undo of a refused same-format swap: the original is the master again.


def _refuse_the_swap(monkeypatch: pytest.MonkeyPatch) -> list[int]:
    real_replace = os.replace
    refused = []

    def replace(
        src: str | os.PathLike[str], dst: str | os.PathLike[str], *args: object, **kwargs: object
    ) -> None:
        if ".tagged." in str(src) and not refused:
            refused.append(os.stat(src).st_size)
            raise OSError("simulated rename failure")
        return real_replace(src, dst, *args, **kwargs)

    monkeypatch.setattr(conversion_module.os, "replace", replace)
    return refused


def _same_format_job(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> tuple[OwnedTestDatabase, conv._FakeCoordinator, Track, Path, int]:
    db, orch, coordinator = conv._make_orchestrator(tmp_path)
    install_lossy_conversion_tools(monkeypatch, orch)
    source = conv._root(tmp_path) / "song.mp3"
    _plant_source(source, "M3")
    track = conv._add_track(db, source, codec="mp3", bitrate_kbps=192.0)
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 128, track.revision)
    return db, coordinator, track, source, job_id


def test_a_refused_same_format_swap_ends_with_the_size_of_the_original(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, coordinator, track, source, _job_id = _same_format_job(tmp_path, monkeypatch)
    original_size = os.stat(source).st_size
    seen = []
    _spy(db, "undo_inplace_conversion", seen)
    refused = _refuse_the_swap(monkeypatch)

    conv._run_submitted(coordinator)

    [staged_size] = refused
    assert staged_size != original_size
    assert os.stat(source).st_size == original_size
    [undo] = seen
    assert undo["file_size"] == original_size
    assert _size_of(db, track.uuid_id) == original_size


def test_a_refused_swap_whose_undo_fails_keeps_the_staged_size_until_the_next_start(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, coordinator, track, source, job_id = _same_format_job(tmp_path, monkeypatch)
    original_size = os.stat(source).st_size

    def busy(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite3.OperationalError("database is locked")

    monkeypatch.setattr(db, "undo_inplace_conversion", busy)
    refused = _refuse_the_swap(monkeypatch)

    conv._run_submitted(coordinator)

    [staged_size] = refused
    assert staged_size != original_size
    job = must(db.get_conversion_job(job_id))
    assert job["error_text"] == conversion_module.SWAP_PENDING_ERROR
    assert _size_of(db, track.uuid_id) == staged_size


def _committed_in_place(
    tmp_path: Path, staged_size: int
) -> tuple[OwnedTestDatabase, Track, int, int | None]:
    db, orch, _ = conv._make_orchestrator(tmp_path)
    source = conv._root(tmp_path) / "song.mp3"
    source.write_bytes(b"x" * 700)
    track = conv._add_track(db, source, codec="mp3", bitrate_kbps=320.0)
    job_id = orch.enqueue(conv._lib(orch), track.uuid_id, "mp3", 128, track.revision)
    assert db.mark_conversion_job_running(job_id)
    journal = (str(source), str(tmp_path / ".staging" / "x.tagged.mp3"))
    result = ConversionResult(AudioColumns("mp3", 128.0, 22050, 1), inplace_journal=journal)
    _, journal_id = db.complete_conversion_job(
        job_id, track.uuid_id, result=result, file_size=staged_size
    )
    assert _size_of(db, track.uuid_id) == staged_size
    return db, track, job_id, journal_id


@pytest.mark.parametrize("original_size", [700, None])
def test_the_undo_writes_the_size_it_is_given_or_unknown(
    tmp_path: Path, original_size: int | None
) -> None:
    db, track, job_id, journal_id = _committed_in_place(tmp_path, 333)

    assert (
        db.undo_inplace_conversion(
            job_id,
            track.uuid_id,
            undo=ConversionUndo(
                must(journal_id), "the reason", AudioColumns("mp3", 320.0, 44100, 2)
            ),
            file_size=original_size,
        )
        is not None
    )

    assert _size_of(db, track.uuid_id) == original_size


# The settle refresh and start-up recovery: the size of the file read, NULL when
# it cannot be read.


def _settle_refresh(db: OwnedTestDatabase) -> Callable[[str, int, Path], Refresh]:
    return make_settle_refresh(
        database=db,
        track_locks=TrackLocks(),
        cache=Mock(),
        default_cache=Mock(),
        encoder_coordinator=Mock(),
    )


def test_the_settle_refresh_records_the_size_of_the_changed_file(tmp_path: Path) -> None:
    db = _db(tmp_path)
    path = tmp_path / "music" / "owner" / "Radiohead" / "lucky.flac"
    path.parent.mkdir(parents=True)
    path.write_bytes(b"partial")
    track = _add_track(db, path, "Lucky", "Radiohead")
    assert _size_of(db, track.uuid_id) == 7
    path.write_bytes(b"partial, then the whole file")
    whole = TrackMetaData(
        codec="flac", bitrate_kbps=900.0, sample_rate_hz=44100, channels=2, duration=4.0
    )

    with patch("app.services.settle_check.get_track_metadata", return_value=whole):
        assert _settle_refresh(db)(track.uuid_id, db.owner_id, path) is Refresh.KEEP_CHECKING

    assert _size_of(db, track.uuid_id) == os.stat(path).st_size == 28


def _world_db(w: SettleWorld) -> OwnedTestDatabase:
    assert isinstance(w.db, OwnedTestDatabase)
    return w.db


def _stale_size(w: SettleWorld, size: int = 999_999) -> None:
    with _world_db(w)._connection(commit=True) as conn:
        conn.execute("UPDATE tracks SET file_size = ? WHERE uuid_id = ?", (size, w.uuid))


def test_recovery_that_adopts_a_copy_records_its_size(tmp_path: Path) -> None:
    w = settle_world(tmp_path, intent="convert", db_at="O", o=0, n=1, t=0)
    _stale_size(w)

    settle_run(w)

    [(path, size)] = settle_sql(
        w, "SELECT file_path, file_size FROM tracks WHERE uuid_id = ?", (w.uuid,)
    )
    assert path == str(w.paths["N"])
    assert size == os.stat(w.paths["N"]).st_size


def test_recovery_that_reads_the_old_file_again_records_its_size(tmp_path: Path) -> None:
    w = settle_world(tmp_path, intent="convert-inplace", db_at="O", o=1, t="dangling")
    _stale_size(w)

    settle_run(w)

    assert _size_of(_world_db(w), w.uuid) == os.stat(w.paths["O"]).st_size


def test_recovery_that_cannot_read_the_size_records_unknown(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    w = settle_world(tmp_path, intent="convert-inplace", db_at="O", o=1, t="dangling")
    _stale_size(w)
    monkeypatch.setattr(journal_settle, "stat_snapshot", lambda path: None)

    settle_run(w)

    assert _size_of(_world_db(w), w.uuid) is None


def test_a_leftover_registered_at_start_up_records_its_size(tmp_path: Path) -> None:
    w = settle_world(
        tmp_path, intent="relocate", db_at="O", o=1, n=1, t=1, contents={"N": b"B|foreign"}
    )

    settle_run(w)

    [(uuid_id,)] = settle_sql(
        w, "SELECT uuid_id FROM tracks WHERE file_path = ?", (str(w.paths["N"]),)
    )
    assert uuid_id != w.uuid
    assert _size_of(_world_db(w), uuid_id) == len(b"B|foreign")


# The identity heal: an exact step carries a fresh stat and writes its size; a
# fingerprint step carries none and heals nothing; a track with a kept journal
# row is never written from a stat of the file at its path.

_EXACT_STEP = {
    "exact_state": "current",
    "exact_kind": "pcm_sha256",
    "exact_digest": "aa" * 32,
    "sample_rate_hz": 44100,
    "channels": 2,
    "bits_per_sample": 16,
    "stat_size": 4321,
    "stat_mtime_ns": 20,
    "stat_inode": 30,
    "computed_at": 1,
    "tool_versions": "ffmpeg 9.0.2",
    "attempts": 0,
    "next_attempt_at": None,
    "failure_reason": None,
}


def _stale_identity_track(db: OwnedTestDatabase, size: int = 999) -> str:
    uuid_id = add_identity_track(db, "/m/1.flac", identity={"generation": 3})
    sql(db, "UPDATE tracks SET file_size = ? WHERE uuid_id = ?", (size, uuid_id))
    return uuid_id


def test_an_exact_identity_step_writes_the_size_of_its_fresh_stat(db: OwnedTestDatabase) -> None:
    uuid_id = _stale_identity_track(db)

    assert (
        db.update_identity_if_unchanged(
            uuid_id,
            generation=3,
            file_path="/m/1.flac",
            values=_EXACT_STEP,
            owner_id=db.owner_id,
        )
        is True
    )

    assert _size_of(db, uuid_id) == 4321


def test_a_fingerprint_identity_step_writes_no_size(db: OwnedTestDatabase) -> None:
    uuid_id = _stale_identity_track(db)

    assert (
        db.update_identity_if_unchanged(
            uuid_id,
            generation=3,
            file_path="/m/1.flac",
            values={"attempts": 0, "next_attempt_at": None, "failure_reason": None},
            owner_id=db.owner_id,
            fingerprint={"fp_state": "failed", "fp_algorithm": "chromaprint"},
        )
        is True
    )

    assert _size_of(db, uuid_id) == 999


def test_an_identity_step_without_a_stat_writes_no_size(db: OwnedTestDatabase) -> None:
    uuid_id = _stale_identity_track(db)
    values = {k: v for k, v in _EXACT_STEP.items() if not k.startswith("stat_")}

    assert (
        db.update_identity_if_unchanged(
            uuid_id,
            generation=3,
            file_path="/m/1.flac",
            values=values,
            owner_id=db.owner_id,
        )
        is True
    )

    assert _size_of(db, uuid_id) == 999


def test_an_identity_step_for_a_track_with_a_kept_journal_row_writes_no_size(
    db: OwnedTestDatabase,
) -> None:
    uuid_id = _stale_identity_track(db)
    add_journal(db, uuid_id)

    assert (
        db.update_identity_if_unchanged(
            uuid_id,
            generation=3,
            file_path="/m/1.flac",
            values=_EXACT_STEP,
            owner_id=db.owner_id,
        )
        is False
    )

    assert _size_of(db, uuid_id) == 999

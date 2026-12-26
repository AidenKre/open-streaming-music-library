"""A tag edit that rewrites the file on a full disk.

The edit reserves room for its staged copy (the source's size + 16 MiB) under
the free-disk-floor-only purpose ``tag_write``, before any tool starts. When
the disk lacks it the edit is refused with 507 and the ledger's message, and no
process starts. The reservation is released whenever the edit returns or
raises; one left by a crash is released by the next start's reconcile.
"""

import errno
import os
import shutil
import sqlite3
from collections.abc import Callable
from pathlib import Path
from types import SimpleNamespace
from typing import Any, NoReturn

import httpx
import pytest

from app.core.byte_sizes import format_bytes
from app.core.disk_full import DISK_FULL_CATEGORY
from app.database.edit_journal import EditJournalPart
from app.database.tracks import TracksPart
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.models.write_mode import WriteMode
from app.services import metadata as metadata_mod
from app.services import track_editor as editor_mod
from app.services.ffmpeg_runner import FfmpegError
from app.services.metadata import TagWriteError
from app.services.storage_ledger import TAG_WRITE, StorageLedger
from app.services.track_edit_errors import TagEditDiskFull
from app.services.track_editor import (
    TAG_WRITE_HEADROOM_BYTES,
    MasterSwapPending,
    MasterWriteError,
    TrackEditor,
    reconcile_journal,
)
from tests.conftest import AppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.track_editor_fixtures import _add_track, _db, _lib

PLENTY = 10 * 1024**3


def _tag_write_rows(db: OwnedTestDatabase) -> list[Any]:
    conn = sqlite3.connect(db.context.database_path)
    try:
        return conn.execute(
            "SELECT purpose, subject_ref, bytes, lease_boot_id FROM storage_reservations "
            "WHERE purpose = ?",
            (TAG_WRITE,),
        ).fetchall()
    finally:
        conn.close()


def _ledger(
    db: OwnedTestDatabase,
    tmp_path: Path,
    *,
    free: int = PLENTY,
    floor: int = 0,
    boot_id: str = "boot-now",
) -> StorageLedger:
    return StorageLedger(
        db,
        path=tmp_path,
        floor_bytes=floor,
        boot_id=boot_id,
        default_limit_bytes=None,
        disk_usage=lambda _p: SimpleNamespace(free=free),
    )


class _Recorder:
    """Stands in for ``run_ffmpeg``: records every start, writes nothing."""

    def __init__(self) -> None:
        self.starts: list[object] = []

    def __call__(self, cmd: object, *args: object, **kwargs: object) -> NoReturn:
        self.starts.append(cmd)
        raise AssertionError("no tool may start")


# --- over HTTP: refused before any tool starts ------------------------------------


def _add_http_track(client: AppClient, tmp_path: Path) -> Track:
    folder = tmp_path / "music" / "admin" / "Art"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / "song.flac"
    path.write_bytes(b"fake-audio-bytes")
    metadata = TrackMetaData(
        codec="flac",
        duration=1.0,
        bitrate_kbps=1000.0,
        sample_rate_hz=44100,
        channels=2,
        title="T",
        artist="Art",
    )
    track = Track(file_path=path, metadata=metadata)
    owner = client.app.state.admin_library.owner_id
    db = client.app.state.database
    assert db.add_track(track, owner_id=owner)
    return must(db.get_track_by_uuid(track.uuid_id, owner_id=owner))


def _below_the_floor(client: AppClient, monkeypatch: pytest.MonkeyPatch) -> None:
    ledger = client.app.state.storage_ledger
    floor = client.app.state.storage_ledger._floor
    monkeypatch.setattr(ledger, "_disk_usage", lambda _p: SimpleNamespace(free=0))
    monkeypatch.setattr(ledger, "_floor", max(floor, 1))


def test_a_master_edit_on_a_disk_below_the_floor_answers_507_and_starts_no_tool(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    track = _add_http_track(app_client, tmp_path)
    recorder = _Recorder()
    monkeypatch.setattr(metadata_mod, "run_ffmpeg", recorder)
    _below_the_floor(app_client, monkeypatch)
    before = Path(track.file_path).read_bytes()

    response = app_client.patch(
        f"/tracks/{track.uuid_id}",
        json={"base_revision": track.revision, "write_mode": "db_and_master", "title": "New"},
    )

    assert response.status_code == 507, response.text
    detail = response.json()["detail"]
    needed = len(before) + TAG_WRITE_HEADROOM_BYTES
    assert detail == {
        "error": "insufficient_storage",
        "message": f"Not enough free disk space on the server: {format_bytes(needed)} needed.",
        "retryable": True,
        "needed": needed,
    }
    assert recorder.starts == []
    db = app_client.app.state.database
    owner = app_client.app.state.admin_library.owner_id
    row = db.get_track_by_uuid(track.uuid_id, owner_id=owner)
    assert (row.revision, row.metadata.title) == (track.revision, "T")
    assert Path(track.file_path).read_bytes() == before
    assert db.list_journal_entries(owner_id=owner) == []
    assert _tag_write_rows(db) == []


def test_a_database_only_edit_is_not_checked_against_the_disk(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    track = _add_http_track(app_client, tmp_path)
    _below_the_floor(app_client, monkeypatch)

    response = app_client.patch(
        f"/tracks/{track.uuid_id}",
        json={"base_revision": track.revision, "write_mode": "db_only", "title": "New"},
    )

    assert response.status_code == 200, response.text
    assert _tag_write_rows(app_client.app.state.database) == []


# --- the editor: the reservation is released on every way out ---------------------


class _Seen:
    """Records the ``tag_write`` rows present while the staged copy is written."""

    def __init__(self, db: OwnedTestDatabase) -> None:
        self.db = db
        self.rows: list[list[Any]] = []


def _fake_stage(seen: _Seen, *, fail: bool = False) -> Callable[..., None]:
    def stage(source: Path, dest: Path, tags: object, **_kwargs: object) -> None:
        seen.rows.append(_tag_write_rows(seen.db))
        if fail:
            raise TagWriteError("tag write failed")
        shutil.copyfile(source, dest)

    return stage


def _world(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, *, fail_stage: bool = False
) -> tuple[OwnedTestDatabase, Track, TrackEditor, _Seen]:
    library = tmp_path / "music"
    audio = library / "owner" / "Art" / "song.m4a"
    audio.parent.mkdir(parents=True, exist_ok=True)
    audio.write_bytes(b"x" * 1000)
    db = _db(tmp_path)
    track = _add_track(db, audio, "Old", "Art")
    seen = _Seen(db)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _fake_stage(seen, fail=fail_stage))
    editor = TrackEditor(library, library / ".staging", storage_ledger=_ledger(db, tmp_path))
    return db, track, editor, seen


def _edit(
    db: OwnedTestDatabase, editor: TrackEditor, track: Track, **fields: object
) -> tuple[int, bool]:
    return editor.apply_edit(
        _lib(db),
        track.uuid_id,
        fields or {"title": "New"},
        track.revision,
        WriteMode.db_and_master,
    )


def _held(seen: _Seen, track: Track) -> None:
    assert seen.rows == [[(TAG_WRITE, track.uuid_id, 1000 + TAG_WRITE_HEADROOM_BYTES, "boot-now")]]


def test_the_reservation_is_held_while_staging_and_released_on_success(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, track, editor, seen = _world(tmp_path, monkeypatch)

    _rev, written = _edit(db, editor, track)

    assert written is True
    _held(seen, track)
    assert _tag_write_rows(db) == []


def test_a_relocating_edit_releases_its_reservation(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, track, editor, seen = _world(tmp_path, monkeypatch)

    _edit(db, editor, track, artist="Elsewhere")

    _held(seen, track)
    assert _tag_write_rows(db) == []


def test_a_failed_staged_write_releases_the_reservation(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, track, editor, seen = _world(tmp_path, monkeypatch, fail_stage=True)

    with pytest.raises(TagWriteError):
        _edit(db, editor, track)

    _held(seen, track)
    assert _tag_write_rows(db) == []


def test_a_failed_flush_releases_the_reservation(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, track, editor, seen = _world(tmp_path, monkeypatch)

    def no_flush(_path: object) -> NoReturn:
        raise OSError("simulated flush failure")

    monkeypatch.setattr(editor_mod, "fsync_file", no_flush)
    with pytest.raises(MasterWriteError):
        _edit(db, editor, track)

    _held(seen, track)
    assert _tag_write_rows(db) == []


def test_a_failed_commit_releases_the_reservation(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, track, editor, seen = _world(tmp_path, monkeypatch)
    library = _lib(db)

    def full(*_args: object, **_kwargs: object) -> NoReturn:
        raise sqlite_error("database or disk is full")

    monkeypatch.setattr(library, "apply_track_metadata_edit", full)
    with pytest.raises(TagEditDiskFull):
        editor.apply_edit(
            library, track.uuid_id, {"title": "New"}, track.revision, WriteMode.db_and_master
        )

    _held(seen, track)
    assert _tag_write_rows(db) == []


def test_a_pending_swap_releases_the_reservation(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, track, editor, seen = _world(tmp_path, monkeypatch)
    real_replace = os.replace

    def refuse_onto_master(src: str | os.PathLike[str], dst: str | os.PathLike[str]) -> None:
        if Path(dst) == Path(track.file_path):
            raise OSError("simulated replace failure")
        return real_replace(src, dst)

    monkeypatch.setattr(editor_mod.os, "replace", refuse_onto_master)
    with pytest.raises(MasterSwapPending):
        _edit(db, editor, track)

    _held(seen, track)
    assert _tag_write_rows(db) == []
    # The staged copy is on disk and owned by the kept journal row.
    assert len(db.list_journal_entries()) == 1


def test_a_reservation_left_by_a_crash_is_released_by_the_next_starts_reconcile(
    tmp_path: Path,
) -> None:
    db = _db(tmp_path)
    _ledger(db, tmp_path, boot_id="boot-dead").reserve(
        owner_id=db.owner_id, purpose=TAG_WRITE, nbytes=1000, subject_ref="some-track"
    )
    assert len(_tag_write_rows(db)) == 1

    assert _ledger(db, tmp_path, boot_id="boot-now").reconcile() == 1

    assert _tag_write_rows(db) == []


# --- the in-place edit and its journal row are saved in one transaction ------------


def _file_size(db: OwnedTestDatabase, track: Track) -> int:
    conn = sqlite3.connect(db.context.database_path)
    try:
        return conn.execute(
            "SELECT file_size FROM tracks WHERE uuid_id = ?", (track.uuid_id,)
        ).fetchone()[0]
    finally:
        conn.close()


def _staged(tmp_path: Path) -> list[str]:
    staging = tmp_path / "music" / ".staging"
    return sorted(p.name for p in staging.iterdir()) if staging.exists() else []


def test_a_full_disk_at_the_commit_leaves_the_tags_the_revision_and_the_size_unchanged(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, track, editor, _seen = _world(tmp_path, monkeypatch)
    before = must(db.get_track_by_uuid(track.uuid_id, owner_id=db.owner_id))
    size_before = _file_size(db, track)
    master_bytes = Path(track.file_path).read_bytes()

    def full(*_args: object, **_kwargs: object) -> NoReturn:
        raise sqlite_error("database or disk is full")

    # The journal row is the last write of the edit's transaction.
    monkeypatch.setattr(TracksPart, "_insert_journal_row_in", staticmethod(full))
    with pytest.raises(TagEditDiskFull):
        _edit(db, editor, track, title="New")

    after = must(db.get_track_by_uuid(track.uuid_id, owner_id=db.owner_id))
    assert (after.metadata.title, after.revision) == (before.metadata.title, before.revision)
    assert _file_size(db, track) == size_before
    assert after.metadata.title == "Old"
    assert db.list_journal_entries(owner_id=db.owner_id) == []
    assert _staged(tmp_path) == []
    assert Path(track.file_path).read_bytes() == master_bytes
    assert _tag_write_rows(db) == []


class _Crash(BaseException):
    """The process dies here: nothing of the edit unwinds past it."""


def test_a_crash_between_the_commit_and_the_swap_leaves_a_row_start_up_finishes(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, track, editor, _seen = _world(tmp_path, monkeypatch)
    real_replace = os.replace

    def die_onto_master(src: str | os.PathLike[str], dst: str | os.PathLike[str]) -> None:
        if Path(dst) == Path(track.file_path):
            raise _Crash()
        return real_replace(src, dst)

    monkeypatch.setattr(editor_mod.os, "replace", die_onto_master)
    with pytest.raises(_Crash):
        _edit(db, editor, track, title="New")
    monkeypatch.setattr(editor_mod.os, "replace", real_replace)

    rows = db.list_journal_entries(owner_id=db.owner_id)
    assert [(r["intent"], r["old_path"], r["new_path"]) for r in rows] == [
        ("inplace", str(track.file_path), None)
    ]
    staged = Path(rows[0]["temp_path"])
    assert staged.exists()
    row = must(db.get_track_by_uuid(track.uuid_id, owner_id=db.owner_id))
    assert (row.metadata.title, row.revision) == ("New", track.revision + 1)

    reconcile_journal(db, tmp_path / "music")

    assert db.list_journal_entries(owner_id=db.owner_id) == []
    assert not staged.exists()
    assert Path(track.file_path).read_bytes() == b"x" * 1000


# --- a full disk met anyway answers 507 with its fixed text  ---------------------

DISK_FULL_TEXT = "The server's disk is full. The tags were not changed."


def _stage_by_copy(source: Path, dest: Path, tags: object, **_kwargs: object) -> None:
    shutil.copyfile(source, dest)


def _stage_fails(error: FfmpegError) -> Callable[..., NoReturn]:
    def stage(source: object, dest: object, tags: object, **_kwargs: object) -> NoReturn:
        raise TagWriteError("tag write failed", category=error.category) from error

    return stage


def _flush_fails(error: OSError) -> Callable[[object], NoReturn]:
    def flush(_path: object) -> NoReturn:
        raise error

    return flush


def _commit_fails(error: BaseException) -> Callable[..., NoReturn]:
    def commit(*_args: object, **_kwargs: object) -> NoReturn:
        raise error

    return commit


FULL_POINTS = {
    "the staged write": (
        "write_metadata_tags",
        _stage_fails(
            FfmpegError("ffmpeg failed", "No space left on device", category=DISK_FULL_CATEGORY)
        ),
    ),
    "the flush": ("fsync_file", _flush_fails(OSError(errno.ENOSPC, "No space left on device"))),
    "the commit": ("commit", _commit_fails(sqlite_error("database or disk is full"))),
}
OTHER_POINTS = {
    "the staged write": (
        "write_metadata_tags",
        _stage_fails(FfmpegError("ffmpeg failed", "", category="exit 1")),
    ),
    "the flush": ("fsync_file", _flush_fails(OSError(errno.EIO, "Input/output error"))),
}
EDITS = {"in place": {"title": "New"}, "relocating": {"artist": "Elsewhere"}}


def _fail_at(monkeypatch: pytest.MonkeyPatch, point: tuple[str, Callable[..., object]]) -> None:
    name, fake = point
    if name == "commit":
        monkeypatch.setattr(TracksPart, "apply_track_metadata_edit", fake)
        return
    monkeypatch.setattr(editor_mod, name, fake)


def _state(client: AppClient, track: Track, tmp_path: Path) -> dict[str, object]:
    db = client.app.state.database
    owner = client.app.state.admin_library.owner_id
    row = db.get_track_by_uuid(track.uuid_id, owner_id=owner)
    return {
        "row": (row.metadata.title, row.metadata.artist, row.revision, str(row.file_path)),
        "bytes": Path(track.file_path).read_bytes(),
        "journal": db.list_journal_entries(owner_id=owner),
        "staged": sorted(p.name for p in (tmp_path / "music").rglob("*.edit*")),
        "files": sorted(str(p) for p in (tmp_path / "music" / "admin").rglob("*") if p.is_file()),
        "tag_write": _tag_write_rows(db),
    }


def _master_patch(client: AppClient, track: Track, fields: dict[str, str]) -> httpx.Response:
    body = {"base_revision": track.revision, "write_mode": "db_and_master", **fields}
    return client.patch(f"/tracks/{track.uuid_id}", json=body)


@pytest.mark.parametrize("edit", EDITS, ids=list(EDITS))
@pytest.mark.parametrize("point", FULL_POINTS, ids=list(FULL_POINTS))
def test_a_full_disk_at_each_failure_point_answers_507_and_changes_nothing(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, point: str, edit: str
) -> None:
    track = _add_http_track(app_client, tmp_path)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _stage_by_copy)
    _fail_at(monkeypatch, FULL_POINTS[point])
    before = _state(app_client, track, tmp_path)

    response = _master_patch(app_client, track, EDITS[edit])

    assert response.status_code == 507, response.text
    assert response.json()["detail"] == {
        "error": "insufficient_storage",
        "message": DISK_FULL_TEXT,
        "retryable": True,
    }
    assert _state(app_client, track, tmp_path) == before
    assert before["journal"] == [] and before["staged"] == []


@pytest.mark.parametrize("edit", EDITS, ids=list(EDITS))
@pytest.mark.parametrize("point", OTHER_POINTS, ids=list(OTHER_POINTS))
def test_another_failure_at_the_same_points_still_answers_500(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, point: str, edit: str
) -> None:
    track = _add_http_track(app_client, tmp_path)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _stage_by_copy)
    _fail_at(monkeypatch, OTHER_POINTS[point])
    before = _state(app_client, track, tmp_path)

    response = _master_patch(app_client, track, EDITS[edit])

    assert response.status_code == 500, response.text
    assert response.json()["detail"].startswith("Master file write failed: ")
    assert _state(app_client, track, tmp_path) == before


@pytest.mark.parametrize("edit", EDITS, ids=list(EDITS))
def test_another_database_fault_at_the_commit_is_not_read_as_a_full_disk(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, edit: str
) -> None:
    track = _add_http_track(app_client, tmp_path)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _stage_by_copy)
    _fail_at(monkeypatch, ("commit", _commit_fails(sqlite3.OperationalError("disk I/O error"))))
    before = _state(app_client, track, tmp_path)

    with pytest.raises(sqlite3.OperationalError, match="disk I/O error"):
        _master_patch(app_client, track, EDITS[edit])

    assert _state(app_client, track, tmp_path) == before


def test_a_full_disk_at_the_relocating_commit_moves_the_copy_back_after_its_row(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    track = _add_http_track(app_client, tmp_path)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _stage_by_copy)
    db = app_client.app.state.database
    owner = app_client.app.state.admin_library.owner_id
    seen = {}

    def full(*_args: object, **_kwargs: object) -> NoReturn:
        # The row was written before the move, and the copy is at the new path.
        seen["journal"] = [
            (r["intent"], r["old_path"]) for r in db.list_journal_entries(owner_id=owner)
        ]
        seen["moved"] = (tmp_path / "music" / "admin" / "Elsewhere" / "song.flac").exists()
        raise sqlite_error("database or disk is full")

    monkeypatch.setattr(TracksPart, "apply_track_metadata_edit", full)

    response = _master_patch(app_client, track, {"artist": "Elsewhere"})

    assert response.status_code == 507, response.text
    assert response.json()["detail"]["message"] == DISK_FULL_TEXT
    assert seen == {"journal": [("relocate", str(track.file_path))], "moved": True}
    assert not (tmp_path / "music" / "admin" / "Elsewhere").exists()
    assert db.list_journal_entries(owner_id=owner) == []
    assert sorted(p.name for p in (tmp_path / "music").rglob("*.edit*")) == []
    assert Path(track.file_path).read_bytes() == b"fake-audio-bytes"


# --- a full disk after the commit: the edit is complete ---------------------------


def _journal_delete_fails(monkeypatch: pytest.MonkeyPatch, error: BaseException) -> dict[str, bool]:
    """The commit that ends the edit's journal row raises ``error`` until
    ``failing["on"]`` is cleared."""
    failing = {"on": True}

    def failed(real: Callable[..., None]) -> Callable[..., None]:
        def end(*args: object, **kwargs: object) -> None:
            if failing["on"]:
                raise error
            real(*args, **kwargs)

        return end

    for name in ("delete_journal_entries", "finish_swaps"):
        monkeypatch.setattr(EditJournalPart, name, failed(getattr(EditJournalPart, name)))
    return failing


@pytest.mark.parametrize("edit", EDITS, ids=list(EDITS))
def test_a_full_disk_at_the_journal_delete_after_the_commit_answers_success(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, edit: str
) -> None:
    track = _add_http_track(app_client, tmp_path)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _stage_by_copy)
    db = app_client.app.state.database
    owner = app_client.app.state.admin_library.owner_id
    failing = _journal_delete_fails(monkeypatch, sqlite_error("database or disk is full"))

    response = _master_patch(app_client, track, EDITS[edit])

    assert response.status_code == 200, response.text
    assert "were not changed" not in response.text
    assert response.json()["revision"] == track.revision + 1
    assert response.json()["master_written"] is True
    row = db.get_track_by_uuid(track.uuid_id, owner_id=owner)
    assert row.revision == track.revision + 1
    old = Path(track.file_path)
    if edit == "in place":
        assert row.metadata.title == "New"
        assert Path(row.file_path) == old
    else:
        new = tmp_path / "music" / "admin" / "Elsewhere" / "song.flac"
        assert row.metadata.artist == "Elsewhere"
        assert Path(row.file_path) == new
        assert not old.exists()
    assert Path(row.file_path).read_bytes() == b"fake-audio-bytes"
    assert len(db.list_journal_entries(owner_id=owner)) == 1
    assert _tag_write_rows(db) == []

    failing["on"] = False
    reconcile_journal(db, tmp_path / "music")

    assert db.list_journal_entries(owner_id=owner) == []
    assert Path(row.file_path).read_bytes() == b"fake-audio-bytes"
    assert sorted(p.name for p in (tmp_path / "music").rglob("*.edit*")) == []


@pytest.mark.parametrize("edit", EDITS, ids=list(EDITS))
def test_a_busy_database_at_the_journal_delete_after_the_commit_answers_success(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, edit: str
) -> None:
    track = _add_http_track(app_client, tmp_path)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _stage_by_copy)
    _journal_delete_fails(monkeypatch, sqlite_error("database is locked"))

    response = _master_patch(app_client, track, EDITS[edit])

    assert response.status_code == 200, response.text
    assert response.json()["revision"] == track.revision + 1
    assert "were not changed" not in response.text


# --- only the editor says the tags were not changed --------------------------------


def _stage_new_bytes(source: Path, dest: Path, tags: object, **_kwargs: object) -> None:
    Path(dest).write_bytes(Path(source).read_bytes() + b"+new-tags")


def _release_fails(client: AppClient, monkeypatch: pytest.MonkeyPatch) -> None:
    """Every release of a reservation raises a full disk."""

    def release(_reservation_id: object) -> NoReturn:
        raise sqlite_error("database or disk is full")

    monkeypatch.setattr(client.app.state.storage_ledger, "release", release)


@pytest.mark.parametrize("edit", EDITS, ids=list(EDITS))
def test_a_release_that_fails_after_a_complete_edit_answers_success(
    app_client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    edit: str,
    caplog: pytest.LogCaptureFixture,
) -> None:
    track = _add_http_track(app_client, tmp_path)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _stage_new_bytes)
    _release_fails(app_client, monkeypatch)
    db = app_client.app.state.database
    owner = app_client.app.state.admin_library.owner_id

    with caplog.at_level("WARNING", logger=editor_mod.__name__):
        response = _master_patch(app_client, track, EDITS[edit])

    assert response.status_code == 200, response.text
    assert "were not changed" not in response.text
    assert response.json()["revision"] == track.revision + 1
    row = db.get_track_by_uuid(track.uuid_id, owner_id=owner)
    assert row.revision == track.revision + 1
    if edit == "in place":
        assert row.metadata.title == "New"
    else:
        assert row.metadata.artist == "Elsewhere"
        assert not Path(track.file_path).exists()
    assert Path(row.file_path).read_bytes() == b"fake-audio-bytes+new-tags"
    warnings = [r.getMessage() for r in caplog.records if r.name == editor_mod.__name__]
    assert any("OperationalError" in m for m in warnings), warnings
    assert not any(str(tmp_path) in m for m in warnings), warnings


def _refuse_the_swap(
    monkeypatch: pytest.MonkeyPatch, track: Track, error: OSError | PermissionError
) -> None:
    real_replace = os.replace

    def refuse_onto_master(src: str | os.PathLike[str], dst: str | os.PathLike[str]) -> None:
        if Path(dst) == Path(track.file_path):
            raise error
        return real_replace(src, dst)

    monkeypatch.setattr(editor_mod.os, "replace", refuse_onto_master)


def test_an_edit_whose_swap_is_pending_answers_200_with_the_master_not_written(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    track = _add_http_track(app_client, tmp_path)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _stage_new_bytes)
    _release_fails(app_client, monkeypatch)
    _refuse_the_swap(monkeypatch, track, OSError("simulated replace failure"))

    response = _master_patch(app_client, track, {"title": "New"})

    assert response.status_code == 200, response.text
    assert response.json() == {
        "uuid_id": track.uuid_id,
        "revision": track.revision + 1,
        "master_written": False,
        "master_pending": True,
    }
    db = app_client.app.state.database
    owner = app_client.app.state.admin_library.owner_id
    assert db.get_track_by_uuid(track.uuid_id, owner_id=owner).revision == track.revision + 1
    assert len(db.list_journal_entries(owner_id=owner)) == 1  # the kept row finishes the file
    # The app's next edit rests on the revision it was given: no conflict for its own save.
    again = app_client.patch(
        f"/tracks/{track.uuid_id}",
        json={
            "base_revision": response.json()["revision"],
            "write_mode": "db_only",
            "title": "Newer",
        },
    )
    assert again.status_code == 200, again.text


def test_a_swap_refused_by_permission_is_named_to_the_operator(
    app_client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    track = _add_http_track(app_client, tmp_path)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _stage_new_bytes)
    _refuse_the_swap(monkeypatch, track, PermissionError(errno.EACCES, "Permission denied"))

    with caplog.at_level("WARNING", logger="uvicorn.error"):
        response = _master_patch(app_client, track, {"title": "New"})

    assert response.status_code == 200, response.text
    lines = [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "Permission refused for user" in r.getMessage()
    ]
    assert len(lines) == 1, lines
    assert Path(track.file_path).relative_to(tmp_path / "music").as_posix() in lines[0]
    assert str(tmp_path) not in lines[0]


@pytest.mark.parametrize("edit", EDITS, ids=list(EDITS))
@pytest.mark.parametrize("point", FULL_POINTS, ids=list(FULL_POINTS))
def test_a_release_that_fails_after_a_full_disk_before_the_commit_keeps_the_507(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, point: str, edit: str
) -> None:
    track = _add_http_track(app_client, tmp_path)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _stage_by_copy)
    _fail_at(monkeypatch, FULL_POINTS[point])
    _release_fails(app_client, monkeypatch)
    before = _state(app_client, track, tmp_path)

    response = _master_patch(app_client, track, EDITS[edit])

    assert response.status_code == 507, response.text
    assert response.json()["detail"]["message"] == DISK_FULL_TEXT
    after = _state(app_client, track, tmp_path)
    assert {k: v for k, v in after.items() if k != "tag_write"} == {
        k: v for k, v in before.items() if k != "tag_write"
    }


def _read_row_fails_once(monkeypatch: pytest.MonkeyPatch) -> None:
    real = TracksPart.get_track_by_uuid

    def read(self: TracksPart, *args: object, **kwargs: object) -> NoReturn:
        monkeypatch.setattr(TracksPart, "get_track_by_uuid", real)
        raise sqlite_error("database or disk is full")

    monkeypatch.setattr(TracksPart, "get_track_by_uuid", read)


def _notify_fails(monkeypatch: pytest.MonkeyPatch) -> None:
    def notify(_self: object) -> NoReturn:
        raise sqlite_error("database or disk is full")

    monkeypatch.setattr(editor_mod.TrackEditor, "_notify_identity", notify)


ELSEWHERE = {"the read of the row": _read_row_fails_once, "the identity wake-up": _notify_fails}


@pytest.mark.parametrize("edit", EDITS, ids=list(EDITS))
@pytest.mark.parametrize("point", ELSEWHERE, ids=list(ELSEWHERE))
def test_a_full_disk_met_elsewhere_is_not_answered_with_the_sentence(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, point: str, edit: str
) -> None:
    track = _add_http_track(app_client, tmp_path)
    monkeypatch.setattr(editor_mod, "write_metadata_tags", _stage_by_copy)
    ELSEWHERE[point](monkeypatch)

    with pytest.raises(sqlite3.OperationalError, match="database or disk is full"):
        _master_patch(app_client, track, EDITS[edit])

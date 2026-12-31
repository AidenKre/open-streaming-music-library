"""Failures in the placing and insert steps that are not duplicate conflicts.
An unrelated existing file is never replaced; a collision is a recoverable
error (``track_path_in_use(final, owner_id=ANY_OWNER)`` under the directory
lock, case/NFD variants included); the insert re-registers art whose row
vanished. The rule is the preparation step's: journal ``failed`` /
``upload_commit_failed``, ``final_path`` NULL when nothing was placed, the
item back at ``review_ready`` (version + 1, retryable), this operation's own
file removed, created art released, outcome ``"failed"``; crash seam
``after_failure_journal``."""

import contextlib
import errno
import json
import os
import threading
import uuid
from collections.abc import Callable, Iterator
from os import stat_result
from pathlib import Path
from typing import NoReturn

import pytest

from app.core.upload_states import HoldReason
from app.services import audio_identity, file_ops
from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from app.services.upload_publish import SimulatedCrash
from app.services.upload_receipt import ReceiptFiles
from tests.chmod_denial import without_access
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import add_track, sql
from tests.owned_database import add_test_user
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.track_paths import PATH_COLUMNS, PATH_MARKS, path_values
from tests.upload_commit_fixtures import (
    FakeArt,
    FakeCoverArt,
    FakeProbe,
    accept,
    journal,
    make_commit_worker,
    ready_item,
)
from tests.upload_publish_fixtures import RecordingSeam, make_publisher, track_row, upload_rows
from tests.upload_recovery_fixtures import png
from tests.upload_validation_fixtures import detected, item_row


def run(
    db: OwnedTestDatabase,
    music: Path,
    before: Callable[[dict], object] | None = None,
    *,
    art: bytes | None = None,
    cover_art: CoverArtManager | FakeCoverArt | None = None,
    extract_art: Callable[..., object] | None = None,
    seam: Callable[[str], None] | None = None,
) -> object:
    """The real commit worker; ``before(prepared)`` runs between preparation and the publisher."""
    cover_art = cover_art or FakeCoverArt()
    publisher = make_publisher(
        db,
        music,
        cover_art=cover_art,
        seam=seam,
        **({"extract_art": extract_art} if extract_art else {}),
    )

    def after_prepared(prepared: dict) -> str:
        if before is not None:
            before(prepared)
        return publisher(prepared)

    extra = {}
    if art:
        meta = detected()
        meta["has_album_art"] = True
        extra = {"probe": FakeProbe(meta), "art": FakeArt(art)}
    return make_commit_worker(
        db, music, cover_art=cover_art, after_prepared=after_prepared, **extra
    ).process_one()


def other_users_track_at(db: OwnedTestDatabase, path: str) -> None:
    other = add_test_user(db, "bob")
    sql(
        db,
        f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, owner_id) VALUES (?, {PATH_MARKS}, ?)",
        (str(uuid.uuid4()), *path_values(path), other),
    )


def assert_failed(
    db: OwnedTestDatabase, commit: dict, version_before: int, *, final_none: bool = True
) -> None:
    row = journal(db, commit)
    assert row["state"] == "failed"
    assert row["error_code"] == "upload_commit_failed"
    assert (row["final_path"] is None) == final_none
    item = item_row(db, commit)
    assert item["state"] == "review_ready"
    assert item["review_version"] == version_before + 1
    assert item["error_code"] == "upload_commit_failed"
    assert item["error_retryable"] == 1
    assert item["error_message"]
    assert commit["source"].exists()
    assert len(upload_rows(db, commit, "upload_source")) == 1
    assert track_row(db, commit["track"]) is None
    assert sql(db, "SELECT 1 FROM trackmetadata WHERE uuid_id = ?", (commit["track"],)) == []
    assert sql(db, "SELECT 1 FROM track_audio_identity WHERE uuid_id = ?", (commit["track"],)) == []
    assert not commit["work"].exists()
    assert upload_rows(db, commit, "upload_work") == []
    assert sql(db, "SELECT item_uuid FROM upload_items WHERE state = 'duplicate'") == []


def setup(db: OwnedTestDatabase, music: Path) -> tuple[dict, int]:
    commit = accept(db, ready_item(db, music / ".uploads"))
    return commit, item_row(db, commit)["review_version"]


def test_another_users_master_at_the_final_path_is_a_collision(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit, version = setup(db, music)
    seen = {}

    def before(prepared: dict) -> None:
        seen["final"] = prepared["final_path"]
        other_users_track_at(db, prepared["final_path"])

    assert run(db, music, before) == "failed"

    assert_failed(db, commit, version)
    assert not os.path.lexists(seen["final"])


def test_a_case_variant_of_another_tracks_path_is_a_collision(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit, version = setup(db, music)
    seen = {}

    def before(prepared: dict) -> None:
        head, name = os.path.split(prepared["final_path"])
        seen["final"] = prepared["final_path"]
        other_users_track_at(db, os.path.join(head, name.upper()))

    assert run(db, music, before) == "failed"

    assert_failed(db, commit, version)
    assert not os.path.lexists(seen["final"])


def test_an_unrelated_existing_file_is_never_replaced(db: OwnedTestDatabase, music: Path) -> None:
    commit, version = setup(db, music)
    seen = {}

    def before(prepared: dict) -> None:
        seen["final"] = prepared["final_path"]
        os.makedirs(os.path.dirname(prepared["final_path"]), exist_ok=True)
        with open(prepared["final_path"], "wb") as f:
            f.write(b"someone else's file")

    assert run(db, music, before) == "failed"

    assert_failed(db, commit, version)
    assert Path(seen["final"]).read_bytes() == b"someone else's file"


def test_a_work_file_that_vanished_before_the_move_fails_cleanly(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit, version = setup(db, music)
    seen = {}

    def before(prepared: dict) -> None:
        seen["final"] = prepared["final_path"]
        os.unlink(prepared["work_path"])

    assert run(db, music, before) == "failed"

    assert_failed(db, commit, version)
    assert not os.path.lexists(seen["final"])


def test_an_unexpected_insert_error_after_the_move_removes_the_placed_file(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit, version = setup(db, music)
    covers = FakeCoverArt(first_id=500)

    def boom(*args: object, **kwargs: object) -> NoReturn:
        raise RuntimeError("insert exploded")

    monkeypatch.setattr(db, "_insert_track_in", boom)

    assert run(db, music, art=b"img", cover_art=covers) == "failed"

    assert_failed(db, commit, version, final_none=False)
    assert not os.path.lexists(journal(db, commit)["final_path"])
    assert covers.released == [500]


@pytest.mark.parametrize("spelling", ["the same spelling", "another letter case"])
def test_a_row_that_takes_the_path_after_the_file_was_placed_fails_the_commit(
    db: OwnedTestDatabase, music: Path, spelling: str
) -> None:
    """The path was free under the folder lock and the
    file was placed; before the insert another track's row comes to name the
    path. The database refuses the insert (the unique index on the folded
    path) and the commit ends as for any collision: journal and item
    ``upload_commit_failed``, retryable, the work copy and its reservation
    gone, created art released, no track. The placed file stays: a file a
    track's row names is never removed."""
    commit, version = setup(db, music)
    covers = FakeCoverArt(first_id=500)
    seen = {}

    def seam(name: object) -> None:
        if name == "before_insert_commit" and not seen:
            seen["final"] = final = journal(db, commit)["final_path"]
            head, tail = os.path.split(final)
            other_users_track_at(
                db, final if spelling == "the same spelling" else os.path.join(head, tail.upper())
            )

    assert run(db, music, art=b"img", cover_art=covers, seam=seam) == "failed"

    assert_failed(db, commit, version, final_none=False)
    assert os.path.isfile(seen["final"])
    assert covers.released == [500]
    assert sql(db, "SELECT COUNT(*) AS n FROM tracks")[0]["n"] == 1  # the other user's


@pytest.mark.parametrize("created, released", [(True, [500]), (False, [])])
def test_created_art_is_released_and_reused_art_is_not_on_a_collision(
    db: OwnedTestDatabase, music: Path, created: bool, released: list[int]
) -> None:
    commit, version = setup(db, music)
    covers = FakeCoverArt(first_id=500)
    if not created:
        covers.add_album_art_with_status(b"img", owner_id=db.owner_id)  # another track's cover

    assert (
        run(
            db,
            music,
            lambda p: other_users_track_at(db, p["final_path"]),
            art=b"img",
            cover_art=covers,
        )
        == "failed"
    )

    assert_failed(db, commit, version)
    assert covers.released == released


def _art_gone_run(
    db: OwnedTestDatabase, music: Path, tmp_path: Path, extract_art: Callable[..., bytes | None]
) -> tuple[dict, object, object]:
    manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
    commit, _ = setup(db, music)
    gone = {}

    def before(prepared: object) -> None:
        gone["id"] = journal(db, commit)["cover_art_id"]
        sql(db, "DELETE FROM cover_arts WHERE id = ?", (gone["id"],))

    outcome = run(db, music, before, art=png(), cover_art=manager, extract_art=extract_art)
    return commit, outcome, gone["id"]


def test_art_that_vanished_is_registered_again_from_the_file(
    db: OwnedTestDatabase, music: Path, tmp_path: Path
) -> None:
    image = png()
    commit, outcome, old = _art_gone_run(db, music, tmp_path, lambda path, **kw: image)

    assert outcome == "imported"
    art_id = sql(
        db, "SELECT cover_art_id FROM trackmetadata WHERE uuid_id = ?", (commit["track"],)
    )[0]["cover_art_id"]
    assert art_id is not None
    assert sql(db, "SELECT id FROM cover_arts WHERE id = ?", (art_id,)) != []
    row = journal(db, commit)
    assert (row["cover_art_id"], row["cover_art_created"]) == (art_id, 1)
    assert json.loads(row["final_metadata"])["cover_art_id"] in (old, art_id)


def test_art_that_vanished_and_is_gone_from_the_file_publishes_without_art(
    db: OwnedTestDatabase, music: Path, tmp_path: Path
) -> None:
    commit, outcome, _ = _art_gone_run(db, music, tmp_path, lambda path, **kw: None)

    assert outcome == "imported"
    assert sql(
        db, "SELECT cover_art_id FROM trackmetadata WHERE uuid_id = ?", (commit["track"],)
    ) == [{"cover_art_id": None}]
    assert track_row(db, commit["track"]) is not None


def test_art_that_vanished_and_is_over_the_size_cap_publishes_without_art(
    db: OwnedTestDatabase, music: Path, tmp_path: Path
) -> None:
    from app.services.metadata import CoverArtTooLarge

    def too_large(path: object, **kwargs: object) -> NoReturn:
        raise CoverArtTooLarge()

    commit, outcome, _ = _art_gone_run(db, music, tmp_path, too_large)

    assert outcome == "imported"
    assert sql(
        db, "SELECT cover_art_id FROM trackmetadata WHERE uuid_id = ?", (commit["track"],)
    ) == [{"cover_art_id": None}]
    assert sql(db, "SELECT id FROM cover_arts") == []


def test_art_registered_again_is_read_with_the_probed_demuxer_forced(
    db: OwnedTestDatabase, music: Path, tmp_path: Path
) -> None:
    """The final file is staged upload bytes too; the art
    extraction opens only that file (the demuxer the probe detected)."""
    calls = []

    def extract(path: object, **kwargs: object) -> bytes:
        calls.append(kwargs)
        return png()

    _commit, outcome, _ = _art_gone_run(db, music, tmp_path, extract)

    assert outcome == "imported"
    assert calls and all(c.get("input_format") == "flac" for c in calls)


def test_a_crash_after_the_failure_journal_leaves_the_work_file(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit, _ = setup(db, music)
    seam = RecordingSeam(crash_at="after_failure_journal")

    with pytest.raises(SimulatedCrash):
        run(db, music, lambda p: other_users_track_at(db, p["final_path"]), seam=seam)

    row = journal(db, commit)
    assert row["state"] == "failed"
    assert row["final_path"] is None
    assert commit["work"].exists()
    assert len(upload_rows(db, commit, "upload_work")) == 1


# ── the reason a failed automatic import is held for review ──────────────────


def _import_without_review(db: OwnedTestDatabase, staged: dict) -> dict:
    """Mark the item's upload as Import without review (batch and item)."""
    sql(
        db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )
    sql(
        db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return staged


def _automatic(db: OwnedTestDatabase, music: Path, who: str) -> tuple[dict, int]:
    commit = accept(db, _import_without_review(db, ready_item(db, music / ".uploads")))
    sql(
        db,
        "UPDATE upload_commit_journal SET decided_by = ? WHERE owner_id = ? AND operation_uuid = ?",
        (who, commit["owner_id"], commit["op"]),
    )
    return commit, item_row(db, commit)["review_version"]


@pytest.mark.parametrize("who", ["server", "user"])
def test_a_failed_publish_of_an_import_without_review_upload_is_held_as_import_failed(
    db: OwnedTestDatabase, music: Path, who: str
) -> None:
    # "user" is a person's Try again of an item held after a failed import.
    commit, version = _automatic(db, music, who)

    assert run(db, music, lambda p: other_users_track_at(db, p["final_path"])) == "failed"

    assert_failed(db, commit, version)
    assert item_row(db, commit)["hold_reason"] == HoldReason.IMPORT_FAILED


def test_a_failed_publish_of_a_reviewed_upload_has_no_hold_reason(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit, version = setup(db, music)

    assert run(db, music, lambda p: other_users_track_at(db, p["final_path"])) == "failed"

    assert_failed(db, commit, version)
    assert item_row(db, commit)["hold_reason"] is None


def test_a_server_made_commit_that_ends_in_a_conflict_has_no_hold_reason(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit, _ = _automatic(db, music, "server")
    other = add_track(db, f"/m/{uuid.uuid4()}.flac")
    sql(db, "UPDATE trackmetadata SET title = 'Another song' WHERE uuid_id = ?", (other,))
    sql(
        db,
        "UPDATE upload_commit_journal SET state = 'prepared' WHERE owner_id = ? AND "
        "operation_uuid = ?",
        (commit["owner_id"], commit["op"]),
    )

    assert db.record_upload_commit_conflict(
        owner_id=commit["owner_id"], operation_uuid=commit["op"], track_uuids=[other], now=2000
    )

    item = item_row(db, commit)
    assert (item["state"], item["hold_reason"]) == ("duplicate_conflict", None)
    assert journal(db, commit)["state"] == "duplicate_conflict"


# ── a full disk, a final file gone, the copy fallback's descriptor and lock, the folder syncs ──


def test_a_full_database_while_publishing_is_recorded_as_a_full_disk(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """SQLite's "database or disk is full" is a full disk, as everywhere else,
    never the plain "Try again." failure."""
    commit, _ = setup(db, music)

    def full(**kwargs: object) -> NoReturn:
        raise sqlite_error("database or disk is full")

    monkeypatch.setattr(db, "publish_upload_commit", full)

    assert run(db, music) == "failed"

    assert journal(db, commit)["error_code"] == "insufficient_storage"
    assert item_row(db, commit)["error_code"] == "insufficient_storage"
    assert track_row(db, commit["track"]) is None


def _moved_journal(db: OwnedTestDatabase, music: Path) -> tuple[dict, int]:
    """A commit whose journal says ``moved`` (the process died right after)."""
    commit, version = setup(db, music)
    with pytest.raises(SimulatedCrash):
        run(db, music, seam=RecordingSeam(crash_at="after_work_unlink"))
    assert journal(db, commit)["state"] == "moved"
    return commit, version


def test_a_moved_journal_whose_final_file_is_gone_fails_and_keeps_the_source(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit, _ = _moved_journal(db, music)
    os.unlink(journal(db, commit)["final_path"])

    assert make_publisher(db, music)(journal(db, commit)) == "failed"

    assert track_row(db, commit["track"]) is None
    assert journal(db, commit)["state"] == "failed"
    assert item_row(db, commit)["state"] == "review_ready"
    assert commit["source"].exists()
    assert len(upload_rows(db, commit, "upload_source")) == 1


def test_a_moved_journal_whose_final_file_is_there_but_unreadable_publishes_with_an_unknown_size(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Unknown is not gone: a final file that is there is published, its size
    unknown (the size pass fills it in later), and the source is given back."""
    commit, _ = _moved_journal(db, music)
    final = journal(db, commit)["final_path"]
    monkeypatch.setattr(audio_identity, "stat_snapshot", lambda path: None)

    assert make_publisher(db, music)(journal(db, commit)) == "imported"

    assert must(track_row(db, commit["track"]))["file_size"] is None
    assert os.path.isfile(final)
    assert not commit["source"].exists()


def _cross_filesystem(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> tuple[Path, Path]:
    """A work file whose own links are refused across filesystems (EXDEV); the
    temp -> final link really happens."""
    source = tmp_path / "uploads" / "work.flac"
    source.parent.mkdir()
    source.write_bytes(b"prepared-bytes" * 100)
    final = tmp_path / "library" / "Artist" / "Album" / "song.flac"
    real_link = os.link

    def link(
        src: str | os.PathLike[str], dst: str | os.PathLike[str], *args: object, **kwargs: object
    ) -> None:
        if Path(src) == source:
            raise OSError(errno.EXDEV, os.strerror(errno.EXDEV))
        return real_link(src, dst, *args, **kwargs)

    monkeypatch.setattr(file_ops.os, "link", link)
    return source, final


def test_the_copy_fallback_closes_its_temp_descriptor_when_the_record_fails(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    source, final = _cross_filesystem(tmp_path, monkeypatch)
    temp = file_ops.temp_name_for(final)
    real_open: Callable[..., int] = os.open
    opened = []

    def recording_open(
        path: str | os.PathLike[str], flags: int, *args: object, **kwargs: object
    ) -> int:
        fd = real_open(path, flags, *args, **kwargs)
        if Path(path) == temp:
            opened.append(fd)
        return fd

    def refuse_record(mode: str) -> NoReturn:
        raise OSError(errno.ENOSPC, os.strerror(errno.ENOSPC))

    monkeypatch.setattr(file_ops.os, "open", recording_open)

    with pytest.raises(OSError) as e:
        file_ops.place_no_replace(
            source, final, in_use=lambda p: False, before_fallback=refuse_record
        )

    monkeypatch.undo()
    assert e.value.errno == errno.ENOSPC
    assert len(opened) == 1
    with pytest.raises(OSError) as closed:
        os.fstat(opened[0])
    assert closed.value.errno == errno.EBADF
    assert not os.path.lexists(temp)


@pytest.mark.parametrize("point", ["before_temp", "mid_copy"])
def test_the_cross_filesystem_copy_leaves_the_folder_free_for_other_moves(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, point: str
) -> None:
    """The work file's measure and its copy run outside the folder's lock: a
    move into the same album folder does not wait for them."""
    source, final = _cross_filesystem(tmp_path, monkeypatch)
    final.parent.mkdir(parents=True)
    other = tmp_path / "inbox" / "other.flac"
    other.parent.mkdir()
    other.write_bytes(b"other")
    moved, free = [], []
    mover = threading.Thread(
        target=lambda: moved.append(file_ops.move_file(other, final.parent / "other.flac"))
    )

    def meanwhile(name: str = "before_temp") -> None:
        if name == point:
            mover.start()
            mover.join(timeout=10)
            free.append(not mover.is_alive())

    assert (
        file_ops.place_no_replace(
            source, final, in_use=lambda p: False, seam=meanwhile, before_temp=meanwhile
        )
        == "copied"
    )

    mover.join()
    assert free == [True]
    assert moved == [file_ops.MoveResult(moved=True)]
    assert final.read_bytes() == source.read_bytes()


@pytest.mark.parametrize("album_exists", [True, False])
def test_a_publish_syncs_only_the_folders_it_made(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch, album_exists: bool
) -> None:
    """The final name's folder, and for each folder the placement made the
    folder that holds it; all of them before the journal says moved."""
    _commit, _ = setup(db, music)
    events, expected = [], set()
    real_sync = ReceiptFiles.sync_dir
    real_moved: Callable[..., bool] = db.mark_upload_commit_moved

    def sync_dir(self: ReceiptFiles, path: Path) -> None:
        events.append(("sync", Path(path).resolve()))
        return real_sync(self, path)

    def moved(**kwargs: object) -> bool:
        events.append(("moved",))
        return real_moved(**kwargs)

    def seam(name: str) -> None:
        events.append(("seam", name))

    def before(prepared: dict) -> None:
        folder = Path(prepared["final_path"]).parent
        if album_exists:
            folder.mkdir(parents=True)
        expected.add(folder.resolve())
        while not folder.exists():
            expected.add(folder.parent.resolve())
            folder = folder.parent

    monkeypatch.setattr(ReceiptFiles, "sync_dir", sync_dir)
    monkeypatch.setattr(db, "mark_upload_commit_moved", moved)

    assert run(db, music, before, seam=seam) == "imported"

    window = events[events.index(("seam", "before_link")) : events.index(("moved",))]
    assert {e[1] for e in window if e[0] == "sync"} == expected


REFUSED = (
    "The server doesn't have permission to read this music. The server's admin needs to fix it."
)


@pytest.fixture
def fresh_names(monkeypatch: pytest.MonkeyPatch) -> None:
    """A fresh record of the paths already named, so a test counts its own lines."""
    from app.core import permission_refusal

    monkeypatch.setattr(permission_refusal, "_named", permission_refusal.NamedPaths(limit=1000))


def _permission_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "Permission refused" in r.getMessage()
    ]


def _placing_refused(
    monkeypatch: pytest.MonkeyPatch, name: str, code: int = errno.EACCES
) -> Callable[[dict], None]:
    """The placing raises the system's error ``code`` naming ``prepared[name]``."""
    from app.services import upload_publish

    def before(prepared: dict) -> None:
        def refused(*args: object, **kwargs: object) -> NoReturn:
            raise OSError(code, os.strerror(code), prepared[name])

        monkeypatch.setattr(upload_publish.organizer, "place_no_replace", refused)

    return before


def test_an_import_onto_a_read_only_music_disk_logs_the_fault_and_no_path(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    commit, version = setup(db, music)

    assert run(db, music, _placing_refused(monkeypatch, "final_path", errno.EROFS)) == "failed"

    assert_failed(db, commit, version)
    assert [r.getMessage() for r in caplog.records] == ["upload publish failed: EROFS"]


def test_a_placing_the_system_refuses_by_permission_gives_the_sentence(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    commit, _version = setup(db, music)
    seen = {}
    refuse = _placing_refused(monkeypatch, "final_path")

    def before(prepared: dict) -> None:
        seen["final"] = prepared["final_path"]
        refuse(prepared)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert run(db, music, before) == "failed"

    assert journal(db, commit)["error_code"] == "permission_refused"
    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_message"], item["error_retryable"]) == (
        "review_ready",
        "permission_refused",
        REFUSED,
        0,
    )
    assert commit["source"].exists()
    assert not commit["work"].exists()
    assert upload_rows(db, commit, "upload_work") == []
    [line] = _permission_lines(caplog)
    assert "the server tried to open the file for writing" in line
    assert f'"{os.path.relpath(seen["final"], music)}"' in line
    assert str(music) not in line


def test_a_refused_album_folder_make_is_named_as_that_step(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    from app.services import upload_publish

    commit, _version = setup(db, music)
    seen = {}

    def before(prepared: dict) -> None:
        seen["final"] = prepared["final_path"]
        album = str(Path(prepared["final_path"]).parent)

        def refused(*args: object, **kwargs: object) -> NoReturn:
            raise PermissionError(errno.EACCES, "Permission denied", album)

        monkeypatch.setattr(upload_publish.organizer, "place_no_replace", refused)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert run(db, music, before) == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_message"], item["error_retryable"]) == (
        "review_ready",
        "permission_refused",
        REFUSED,
        0,
    )
    [line] = _permission_lines(caplog)
    artist = Path(seen["final"]).parent.parent
    assert "the server tried to make a folder in it" in line
    assert f'"{os.path.relpath(artist, music)}"' in line
    assert "open the file for writing" not in line
    assert str(music) not in line


def test_a_refusal_on_the_work_copy_is_not_blamed_on_the_library(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    commit, version = setup(db, music)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert run(db, music, _placing_refused(monkeypatch, "work_path")) == "failed"

    assert_failed(db, commit, version)
    assert _permission_lines(caplog) == []


@pytest.fixture
def album_folder_closed_after_prepare() -> Iterator[tuple[Callable[[dict], None], dict[str, Path]]]:
    """A ``before`` hook that sets the import's album folder to mode 000 once
    the prepared journal is written, under a library folder the server may
    enter; its mode is given back before the test ends."""
    seen = {}

    def before(prepared: dict) -> None:
        folder = Path(prepared["final_path"]).parent
        folder.mkdir(parents=True, exist_ok=True)
        closed.enter_context(without_access(folder))
        seen["final"] = Path(prepared["final_path"])

    with contextlib.ExitStack() as closed:
        yield before, seen


def test_an_album_folder_closed_after_preparing_gives_the_sentence(
    db: OwnedTestDatabase,
    music: Path,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
    album_folder_closed_after_prepare: tuple[Callable[[dict], None], dict[str, Path]],
) -> None:
    commit, _version = setup(db, music)
    before, seen = album_folder_closed_after_prepare

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert run(db, music, before) == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_message"], item["error_retryable"]) == (
        "review_ready",
        "permission_refused",
        REFUSED,
        0,
    )
    assert commit["source"].exists()
    [line] = _permission_lines(caplog)
    assert f'"{os.path.relpath(seen["final"], music)}"' in line
    assert "the server tried to read the file's details" in line
    assert str(music) not in line


def _link_refused_then_rename_fails(
    monkeypatch: pytest.MonkeyPatch, rename_error: Callable[[str, str], OSError]
) -> Callable[[dict], None]:
    """Hard links to the final name are refused with EPERM (a library that
    takes none), and the move that stands in for the link fails with
    ``rename_error(source, destination)``."""
    real_link, real_rename = os.link, os.rename

    def before(prepared: dict) -> None:
        final = os.fspath(prepared["final_path"])

        def no_link(
            src: str | os.PathLike[str],
            dst: str | os.PathLike[str],
            *args: object,
            **kwargs: object,
        ) -> None:
            if os.fspath(dst) == final:
                raise PermissionError(
                    errno.EPERM, "Operation not permitted", os.fspath(src), None, final
                )
            return real_link(src, dst, *args, **kwargs)

        def failing_rename(
            src: str | os.PathLike[str],
            dst: str | os.PathLike[str],
            *args: object,
            **kwargs: object,
        ) -> None:
            if os.fspath(dst) == final:
                raise rename_error(os.fspath(src), final)
            return real_rename(src, dst, *args, **kwargs)

        monkeypatch.setattr(file_ops.os, "link", no_link)
        monkeypatch.setattr(file_ops.os, "rename", failing_rename)

    return before


def test_a_move_that_fails_after_a_refused_link_is_not_a_permission_refusal(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    commit, version = setup(db, music)
    before = _link_refused_then_rename_fails(
        monkeypatch, lambda src, dst: OSError(errno.EIO, "Input/output error", src, None, dst)
    )

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert run(db, music, before) == "failed"

    assert_failed(db, commit, version)
    assert _permission_lines(caplog) == []


def test_a_move_refused_by_permission_after_a_refused_link_gives_the_sentence(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    commit, _version = setup(db, music)
    before = _link_refused_then_rename_fails(
        monkeypatch,
        lambda src, dst: PermissionError(errno.EACCES, "Permission denied", src, None, dst),
    )

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert run(db, music, before) == "failed"

    item = item_row(db, commit)
    assert (item["error_code"], item["error_message"], item["error_retryable"]) == (
        "permission_refused",
        REFUSED,
        0,
    )
    assert commit["source"].exists()
    [line] = _permission_lines(caplog)
    assert "the server tried to open the file for writing" in line


def _album_folder_looks(
    monkeypatch: pytest.MonkeyPatch, folder: Path | str, answers: list[int | None]
) -> list[int | None]:
    """Every ``os.lstat`` of ``folder`` from now on answers the next of
    ``answers`` (the last one repeats): an errno to raise, or None to look
    at the real folder. Returns the list of looks taken."""
    real_lstat = os.lstat
    folder = os.fspath(folder)
    looks = []

    def lstat(path: str | os.PathLike[str], *args: object, **kwargs: object) -> stat_result:
        if os.fspath(path) != folder:
            return real_lstat(path, *args, **kwargs)
        answer = answers[min(len(looks), len(answers) - 1)]
        looks.append(answer)
        if answer is None:
            return real_lstat(path, *args, **kwargs)
        raise OSError(answer, os.strerror(answer), os.fspath(path))

    monkeypatch.setattr(os, "lstat", lstat)
    return looks


def test_a_moved_journal_resumed_with_its_album_folder_refused_gives_the_sentence(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    commit, _ = _moved_journal(db, music)
    final = Path(journal(db, commit)["final_path"])
    _album_folder_looks(monkeypatch, final.parent, [errno.EACCES])

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert make_publisher(db, music)(journal(db, commit)) == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_message"], item["error_retryable"]) == (
        "review_ready",
        "permission_refused",
        REFUSED,
        0,
    )
    assert commit["source"].exists()
    [line] = _permission_lines(caplog)
    assert f'"{os.path.relpath(final.parent, music)}"' in line
    assert str(music) not in line


@pytest.mark.parametrize(
    "answers, error_code",
    [
        ([errno.EIO, errno.EACCES], "upload_commit_failed"),
        ([errno.EACCES, None], "permission_refused"),
    ],
)
def test_the_first_look_at_the_album_folder_decides_whether_it_was_a_refusal(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    fresh_names: None,
    answers: list[int | None],
    error_code: str,
) -> None:
    commit, _version = setup(db, music)

    def before(prepared: dict) -> None:
        folder = Path(prepared["final_path"]).parent
        folder.mkdir(parents=True, exist_ok=True)
        _album_folder_looks(monkeypatch, folder, answers)

    assert run(db, music, before) == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"]) == ("review_ready", error_code)
    assert commit["source"].exists()

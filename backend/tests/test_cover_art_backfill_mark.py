"""The start-up backfill marks a track whose embedded art cannot be used (not an
image, over the size cap, or a clean run that found no picture) and does not
read it again. A tool that failed or timed out (an answer of None: nobody
looked) marks nothing, and neither does a missing file: both may come right.
One track's disk or database error does not stop the backfill for the others."""

from __future__ import annotations

import hashlib
import sqlite3
from collections.abc import Callable, Collection, Iterable
from concurrent.futures import Future
from io import BytesIO
from pathlib import Path
from types import SimpleNamespace
from typing import IO, Any, NoReturn, Self

import pytest
from PIL import Image

from app.database.database import DatabaseContext
from app.database.tracks import SIZE_UNCHANGED
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services import metadata
from app.services.cover_art_manager import CoverArtAddResult, CoverArtContext, CoverArtManager
from app.services.ffmpeg_runner import (
    CaptureOverflow,
    CaptureResult,
    CaptureTimeout,
    FfmpegError,
)
from app.services.work_pool import Slot, WorkLevel
from tests.conftest import ConfigureApp
from tests.cover_art_manager_fixtures import files_under, stored_paths
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.rows import must, stored_tracks
from tests.sqlite_helpers import sql_exec, sql_rows, sqlite_error

EXTRACT = "app.services.cover_art_manager.extract_cover_art_bytes"


def _png() -> bytes:
    buffer = BytesIO()
    Image.new("RGB", (32, 32), (200, 10, 10)).save(buffer, format="PNG")
    return buffer.getvalue()


def _setup(tmp_path: Path, name: str = "a.mp3") -> tuple[OwnedTestDatabase, CoverArtManager, Track]:
    db = OwnedTestDatabase(
        context=DatabaseContext(
            database_path=tmp_path / "database.db",
            init_sql_path=Path(__file__).parent.parent / "app" / "database" / "init.sql",
        )
    )
    db.initialize()
    manager = CoverArtManager(
        ctx=CoverArtContext(cover_art_dir=tmp_path / "cover_art", database=db)
    )
    track = Track(
        file_path=tmp_path / name,
        metadata=TrackMetaData(
            title="A", artist="Artist", codec="mp3", duration=1.0, has_album_art=True
        ),
    )
    track.file_path.write_bytes(b"audio")
    assert db.add_track(track)
    return db, manager, track


def _unusable(db: OwnedTestDatabase, uuid_id: str) -> int:
    [(mark,)] = sql_rows(
        db, "SELECT cover_art_unusable FROM trackmetadata WHERE uuid_id = ?", (uuid_id,)
    )
    return mark


def _counting(monkeypatch: pytest.MonkeyPatch, answer: bytes | Exception | None) -> list[Path]:
    calls = []

    def fake(path: Path) -> bytes | None:
        calls.append(path)
        if isinstance(answer, Exception):
            raise answer
        return answer

    monkeypatch.setattr(EXTRACT, fake)
    return calls


def test_art_that_is_not_an_image_is_marked_and_not_read_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, manager, track = _setup(tmp_path)
    calls = _counting(monkeypatch, b"this is not an image")

    manager.backfill_cover_art()
    assert _unusable(db, track.uuid_id) == 1
    assert len(calls) == 1

    manager.backfill_cover_art()
    assert len(calls) == 1


def test_art_over_the_size_cap_is_marked_and_not_read_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, manager, track = _setup(tmp_path)
    calls = _counting(monkeypatch, metadata.CoverArtTooLarge("too large"))

    manager.backfill_cover_art()
    assert _unusable(db, track.uuid_id) == 1

    manager.backfill_cover_art()
    assert len(calls) == 1


def test_a_clean_run_that_finds_no_picture_is_marked_and_not_read_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, manager, track = _setup(tmp_path)
    calls = _counting(monkeypatch, b"")

    manager.backfill_cover_art()
    assert _unusable(db, track.uuid_id) == 1
    assert len(calls) == 1

    manager.backfill_cover_art()
    assert len(calls) == 1


def _mark_answering(stored: bool | None) -> Callable[..., bool]:
    """A ``mark_cover_art_unusable`` that answers ``stored``; None: the
    database refuses the write."""

    def mark(*args: object, **kwargs: object) -> bool:
        if stored is None:
            raise sqlite_error("database or disk is full")
        return stored

    return mark


@pytest.mark.parametrize(
    "answer",
    [
        metadata.CoverArtTooLarge("too large"),
        b"",
    ],
    ids=["over the size cap", "no picture"],
)
@pytest.mark.parametrize("stored", [True, None], ids=["mark stored", "mark refused"])
def test_the_line_says_not_read_again_only_when_the_mark_was_stored(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    answer: bytes | Exception,
    stored: bool | None,
) -> None:
    db, manager, _track = _setup(tmp_path)
    _counting(monkeypatch, answer)
    monkeypatch.setattr(db, "mark_cover_art_unusable", _mark_answering(stored))

    with caplog.at_level("INFO", logger="uvicorn.error"):
        manager.backfill_cover_art()

    lines = [
        r.getMessage()
        for r in caplog.records
        if '"a.mp3" of user' in r.getMessage() and "[1/1]" in r.getMessage()
    ]
    assert len(lines) == 1
    if stored:
        assert lines[0].endswith("; not read again")
    else:
        assert "not read again" not in lines[0]
        assert lines[0].endswith("; read again at the next start")


def test_a_failed_or_timed_out_extraction_marks_nothing_and_is_read_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, manager, track = _setup(tmp_path)
    calls = _counting(monkeypatch, None)

    manager.backfill_cover_art()
    assert _unusable(db, track.uuid_id) == 0

    manager.backfill_cover_art()
    assert len(calls) == 2


def test_an_oserror_for_one_track_does_not_stop_the_backfill(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, manager, _first = _setup(tmp_path)
    second = Track(
        file_path=tmp_path / "b.mp3",
        metadata=TrackMetaData(
            title="B", artist="Artist", codec="mp3", duration=1.0, has_album_art=True
        ),
    )
    second.file_path.write_bytes(b"audio")
    assert db.add_track(second)
    _counting(monkeypatch, _png())
    real = manager.add_album_art_with_status
    seen = []

    def fail_for_the_first(image_bytes: bytes, *, owner_id: int) -> CoverArtAddResult:
        seen.append(image_bytes)
        if len(seen) == 1:
            raise OSError("disk full")
        return real(image_bytes, owner_id=owner_id)

    monkeypatch.setattr(manager, "add_album_art_with_status", fail_for_the_first)

    manager.backfill_cover_art()

    assert len(seen) == 2
    assigned = [t for t in stored_tracks(db) if t.metadata.cover_art_id is not None]
    assert len(assigned) == 1


def test_the_first_unexpected_error_of_a_pass_logs_a_traceback_and_later_ones_a_line(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, manager, _first = _setup(tmp_path)
    second = Track(
        file_path=tmp_path / "b.mp3",
        metadata=TrackMetaData(
            title="B", artist="Artist", codec="mp3", duration=1.0, has_album_art=True
        ),
    )
    second.file_path.write_bytes(b"audio")
    assert db.add_track(second)
    _counting(monkeypatch, _png())

    def boom(image_bytes: bytes, *, owner_id: int) -> NoReturn:
        raise TypeError("boom")

    monkeypatch.setattr(manager, "add_album_art_with_status", boom)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        manager.backfill_cover_art()

    records = [r for r in caplog.records if "met an unexpected error" in r.getMessage()]
    assert len(records) == 2
    assert records[0].exc_info
    assert records[0].exc_info[0] is TypeError
    assert not records[1].exc_info
    named = {r.getMessage() for r in records}
    assert any("a.mp3" in m for m in named) and any("b.mp3" in m for m in named)
    for record in records:
        assert str(tmp_path) not in record.getMessage()
        assert '" of user ' in record.getMessage()
    summary = [r.getMessage() for r in caplog.records if "failed unexpectedly" in r.getMessage()]
    assert len(summary) == 1
    assert summary[0].startswith("Cover art for 2 tracks failed unexpectedly (TypeError); ")


def test_a_failed_read_of_the_waiting_tracks_starts_with_nothing_and_says_so(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, manager, _track = _setup(tmp_path)
    calls = _counting(monkeypatch, _png())

    def refused(*, owner_id: int) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "get_tracks_missing_cover_art", refused)
    with caplog.at_level("INFO", logger="uvicorn.error"):
        manager.backfill_cover_art()

    assert calls == []
    assert [r.getMessage() for r in caplog.records if r.levelname == "ERROR"] == [
        "Failed to get tracks missing cover art: database is locked"
    ]
    assert [t.metadata.cover_art_id for t in stored_tracks(db)] == [None]


def test_a_missing_file_marks_nothing(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    db, manager, track = _setup(tmp_path)
    track.file_path.unlink()
    calls = _counting(monkeypatch, b"not an image")

    manager.backfill_cover_art()

    assert calls == []
    assert _unusable(db, track.uuid_id) == 0


def test_a_usable_picture_is_assigned_and_not_marked(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, manager, track = _setup(tmp_path)
    _counting(monkeypatch, _png())

    manager.backfill_cover_art()

    assert _unusable(db, track.uuid_id) == 0
    assert next(t.metadata.cover_art_id for t in stored_tracks(db)) is not None


def test_the_mark_changes_only_the_owners_track(tmp_path: Path) -> None:
    db, _manager, track = _setup(tmp_path)
    other = add_test_user(db, "other")

    assert db.mark_cover_art_unusable(track.uuid_id, owner_id=other) is False
    assert _unusable(db, track.uuid_id) == 0
    assert db.mark_cover_art_unusable(track.uuid_id, owner_id=db.owner_id) is True
    assert _unusable(db, track.uuid_id) == 1


def test_a_refresh_for_a_changed_file_makes_its_unusable_art_readable_again(tmp_path: Path) -> None:
    db, _manager, track = _setup(tmp_path)
    owner = db.owner_id
    assert db.mark_cover_art_unusable(track.uuid_id, owner_id=owner) is True
    assert db.get_tracks_missing_cover_art(owner_id=owner) == []

    assert (
        db.refresh_track_audio_properties(
            track.uuid_id,
            codec="mp3",
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
            duration=1.0,
            owner_id=owner,
            file_size=5,
        )
        is not None
    )

    assert _unusable(db, track.uuid_id) == 0
    assert [t.uuid_id for t in db.get_tracks_missing_cover_art(owner_id=owner)] == [track.uuid_id]


class TestExtractionAnswers:
    @staticmethod
    def _runner(
        monkeypatch: pytest.MonkeyPatch,
        result: CaptureResult | None = None,
        raises: BaseException | None = None,
    ) -> None:
        def fake(cmd: list[str], **kwargs: object) -> CaptureResult | None:
            if raises is not None:
                raise raises
            return result

        monkeypatch.setattr(metadata, "run_capture", fake)

    def test_a_capture_overflow_raises_cover_art_too_large(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        self._runner(monkeypatch, raises=CaptureOverflow("ffmpeg stdout exceeded"))
        try:
            metadata.extract_cover_art_bytes(Path("/fake/file.mp3"))
        except metadata.CoverArtTooLarge:
            return
        raise AssertionError("CoverArtTooLarge was not raised")

    def test_a_tool_failure_is_still_none(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._runner(monkeypatch, raises=FfmpegError("ffmpeg not found", category="not found"))
        assert metadata.extract_cover_art_bytes(Path("/fake/file.mp3")) is None

    def test_an_os_error_is_still_none(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._runner(monkeypatch, raises=OSError("disk"))
        assert metadata.extract_cover_art_bytes(Path("/fake/file.mp3")) is None

    def test_a_time_out_is_still_none(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._runner(monkeypatch, raises=CaptureTimeout("ffmpeg timed out after 30s"))
        assert metadata.extract_cover_art_bytes(Path("/fake/file.mp3")) is None

    def test_a_non_zero_exit_is_still_none(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._runner(monkeypatch, result=CaptureResult(1, b"", ""))
        assert metadata.extract_cover_art_bytes(Path("/fake/file.mp3")) is None

    def test_a_clean_run_with_no_picture_is_empty_bytes_not_none(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        self._runner(monkeypatch, result=CaptureResult(0, b"", ""))
        assert metadata.extract_cover_art_bytes(Path("/fake/file.mp3")) == b""


class TestTheMarkIsClearedWithTheArt:
    def _marked_track(self, tmp_path: Path) -> tuple[OwnedTestDatabase, CoverArtManager, Track]:
        db, manager, track = _setup(tmp_path)
        assert db.mark_cover_art_unusable(track.uuid_id, owner_id=db.owner_id)
        assert _unusable(db, track.uuid_id) == 1
        return db, manager, track

    @staticmethod
    def _cover_art_id(db: OwnedTestDatabase, uuid_id: str) -> int | None:
        conn = sqlite3.connect(db.context.database_path)
        try:
            return conn.execute(
                "SELECT cover_art_id FROM trackmetadata WHERE uuid_id = ?", (uuid_id,)
            ).fetchone()[0]
        finally:
            conn.close()

    def test_new_art_for_a_marked_track_clears_the_mark(self, tmp_path: Path) -> None:
        db, manager, track = self._marked_track(tmp_path)
        art_id = manager.add_album_art(_png(), owner_id=db.owner_id)

        assert db.update_track_cover_art_id(track.uuid_id, art_id, owner_id=db.owner_id)

        assert _unusable(db, track.uuid_id) == 0
        assert self._cover_art_id(db, track.uuid_id) == art_id

    def test_a_failure_after_the_update_rolls_the_art_and_the_clear_back(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, manager, track = self._marked_track(tmp_path)
        art_id = manager.add_album_art(_png(), owner_id=db.owner_id)

        seen_inside = []

        def fail(
            conn: sqlite3.Connection, uuid_id: str, *args: object, **kwargs: object
        ) -> NoReturn:
            seen_inside.append(
                conn.execute(
                    "SELECT cover_art_unusable FROM trackmetadata WHERE uuid_id = ?", (uuid_id,)
                ).fetchone()[0]
            )
            raise RuntimeError("injected after the UPDATE")

        monkeypatch.setattr(db, "_bump_track_revision", fail)

        with pytest.raises(RuntimeError, match="injected after the UPDATE"):
            db.update_track_cover_art_id(track.uuid_id, art_id, owner_id=db.owner_id)

        assert seen_inside == [0]
        assert _unusable(db, track.uuid_id) == 1
        assert self._cover_art_id(db, track.uuid_id) is None

    def test_a_tag_edit_that_changes_no_art_leaves_the_mark_set(self, tmp_path: Path) -> None:
        db, _manager, track = self._marked_track(tmp_path)

        db.apply_track_metadata_edit(
            track.uuid_id,
            {"title": "Another title"},
            1,
            owner_id=db.owner_id,
            file_size=SIZE_UNCHANGED,
        )

        assert [t.metadata.title for t in stored_tracks(db)] == ["Another title"]
        assert _unusable(db, track.uuid_id) == 1


class TestAFailedWriteForLackOfRoom:
    """A write that finds no room, or an assignment the database refuses, is
    neither a picture-less file nor a content problem: no partial image is
    left, the track is not marked and is read again at the next start, the
    pass goes on, and the operator reads one line for the whole pass."""

    LINE = (
        "could not be stored (no room on the disk, or the database refused "
        "the write); it is tried again by itself"
    )

    @staticmethod
    def _image(seed: object) -> bytes:
        """A picture of its own: noise from a fixed seed, so that no two are
        alike to the perceptual hash either."""
        import random

        rng = random.Random(repr(seed))
        image = Image.new("RGB", (32, 32))
        image.putdata([tuple(rng.randrange(256) for _ in range(3)) for _ in range(32 * 32)])
        buffer = BytesIO()
        image.save(buffer, format="PNG")
        return buffer.getvalue()

    @staticmethod
    def _tracks(tmp_path: Path, db: OwnedTestDatabase, names: Iterable[str]) -> list[Track]:
        tracks = []
        for name in names:
            track = Track(
                file_path=tmp_path / f"{name}.mp3",
                metadata=TrackMetaData(
                    title=name.upper(),
                    artist="Artist",
                    codec="mp3",
                    duration=1.0,
                    has_album_art=True,
                ),
            )
            track.file_path.write_bytes(b"audio")
            assert db.add_track(track)
            tracks.append(track)
        return tracks

    @staticmethod
    def _art_by_track(monkeypatch: pytest.MonkeyPatch, art: dict[Path, bytes]) -> list[Path]:
        calls = []

        def fake(path: Path) -> bytes:
            calls.append(Path(path))
            return art[Path(path)]

        monkeypatch.setattr(EXTRACT, fake)
        return calls

    @staticmethod
    def _full_disk_on(
        monkeypatch: pytest.MonkeyPatch, failing_writes: Collection[int]
    ) -> list[Path]:
        """The n-th exclusive create of an image succeeds, then its write runs
        out of room half-way (the numbers in ``failing_writes``, from 1)."""
        import errno

        real_open = Path.open
        creates = []

        class _NoRoom:
            def __init__(self, f: IO[bytes]) -> None:
                self._f = f

            def write(self, data: bytes) -> NoReturn:
                self._f.write(data[: len(data) // 2])
                raise OSError(errno.ENOSPC, "No space left on device")

            def __enter__(self) -> Self:
                return self

            def __exit__(self, *exc: object) -> bool:
                self._f.close()
                return False

        def fake_open(
            self: Path,
            mode: str = "r",
            # Reason: forwards the caller's arguments into Path.open's own overloads
            *args,  # noqa: ANN002
            # Reason: forwards the caller's arguments into Path.open's own overloads
            **kwargs,  # noqa: ANN003
        ) -> IO[Any] | _NoRoom:
            f = real_open(self, mode, *args, **kwargs)
            if mode != "xb":
                return f
            # Written in the folder of partial files, then renamed into the one above.
            creates.append(self.parent.parent / self.name)
            if len(creates) in failing_writes:
                return _NoRoom(f)
            return f

        monkeypatch.setattr(Path, "open", fake_open)
        return creates

    @staticmethod
    def _cover_art_ids(db: OwnedTestDatabase) -> dict[str | None, int | None]:
        return {t.metadata.title: t.metadata.cover_art_id for t in stored_tracks(db)}

    def _lines(self, caplog: pytest.LogCaptureFixture) -> list[str]:
        return [r.getMessage() for r in caplog.records if self.LINE in r.getMessage()]

    def test_a_write_without_room_leaves_no_image_and_marks_nothing(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, manager, track = _setup(tmp_path)
        calls = _counting(monkeypatch, _png())
        creates = self._full_disk_on(monkeypatch, {1})

        manager.backfill_cover_art()

        assert len(creates) == 1
        assert not creates[0].exists()
        assert files_under(tmp_path / "cover_art") == []
        assert self._cover_art_ids(db) == {"A": None}
        assert _unusable(db, track.uuid_id) == 0

        monkeypatch.undo()
        _counting(monkeypatch, _png())
        manager.backfill_cover_art()

        assert len(calls) == 1
        art_id = self._cover_art_ids(db)["A"]
        assert art_id is not None
        assert must(manager.get_album_art(art_id)).read_bytes() == _png()

    def test_an_assignment_the_database_refuses_marks_nothing_and_is_read_again(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        db, manager, track = _setup(tmp_path)
        calls = _counting(monkeypatch, _png())

        def refused(
            conn: sqlite3.Connection, uuid_id: str, *args: object, **kwargs: object
        ) -> NoReturn:
            raise sqlite_error("database or disk is full")

        monkeypatch.setattr(db, "_bump_track_revision", refused)
        with caplog.at_level("INFO", logger="uvicorn.error"):
            manager.backfill_cover_art()

        assert self._cover_art_ids(db) == {"A": None}
        assert _unusable(db, track.uuid_id) == 0
        assert len(self._lines(caplog)) == 1

        monkeypatch.undo()
        calls = _counting(monkeypatch, _png())
        manager.backfill_cover_art()

        assert len(calls) == 1
        assert self._cover_art_ids(db)["A"] is not None

    def test_one_track_whose_assignment_and_release_are_both_refused_is_counted_once(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        db, manager, track = _setup(tmp_path)
        _counting(monkeypatch, _png())

        def refused(*args: object, **kwargs: object) -> NoReturn:
            raise sqlite_error("database or disk is full")

        monkeypatch.setattr(db, "_bump_track_revision", refused)
        monkeypatch.setattr(db, "delete_cover_art", refused)
        with caplog.at_level("INFO", logger="uvicorn.error"):
            manager.backfill_cover_art()

        assert self._lines(caplog) == [
            "Cover art for 1 track could not be stored (no room on the disk, or the "
            "database refused the write); it is tried again by itself."
        ]
        assert self._cover_art_ids(db) == {"A": None}
        assert _unusable(db, track.uuid_id) == 0

    def test_the_second_of_three_fails_and_the_third_is_still_handled(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        db, manager, first = _setup(tmp_path)
        tracks = [first, *self._tracks(tmp_path, db, ("b", "c"))]
        calls = self._art_by_track(
            monkeypatch,
            {
                t.file_path: self._image(color)
                for t, color in zip(
                    tracks, [(10, 200, 10), (10, 10, 200), (200, 200, 10)], strict=False
                )
            },
        )
        creates = self._full_disk_on(monkeypatch, {2})

        with caplog.at_level("INFO", logger="uvicorn.error"):
            manager.backfill_cover_art()

        ids = self._cover_art_ids(db)
        missing = [t for t in tracks if ids[t.metadata.title] is None]
        assert len(calls) == 3
        assert [t.file_path for t in missing] == [calls[1]]
        assert _unusable(db, missing[0].uuid_id) == 0
        # The failed second image left no file; the first and the third are
        # stored with theirs, and the pass says so once.
        assert not creates[1].exists()
        assert sorted(p.name for p in files_under(tmp_path / "cover_art")) == sorted(
            [creates[0].name, creates[2].name]
        )
        assert len(self._lines(caplog)) == 1
        # The third track is handled after the failure: its image is its own
        # file with its own picture, and the pass's one line counts one track.
        third = next(t for t in tracks if t.file_path == calls[2])
        third_file = must(manager.get_album_art(must(ids[third.metadata.title])))
        assert third_file.name == creates[2].name
        assert third_file.read_bytes() == self._image((200, 200, 10))
        assert self._lines(caplog) == [
            "Cover art for 1 track could not be stored (no room on the disk, or the "
            "database refused the write); it is tried again by itself when there is room."
        ]

    def test_one_line_for_the_pass_with_the_count(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        db, manager, _track = _setup(tmp_path)
        tracks = self._tracks(tmp_path, db, ("b", "c", "d"))
        self._art_by_track(
            monkeypatch,
            {
                _track.file_path: _png(),
                **{
                    t.file_path: self._image(color)
                    for t, color in zip(
                        tracks, [(10, 200, 10), (10, 10, 200), (200, 200, 10)], strict=False
                    )
                },
            },
        )
        self._full_disk_on(monkeypatch, {1, 3})

        with caplog.at_level("INFO", logger="uvicorn.error"):
            manager.backfill_cover_art()

        assert self._lines(caplog) == [
            "Cover art for 2 tracks could not be stored (no room on the disk, or the "
            "database refused the write); it is tried again by itself when there is room."
        ]
        for record in caplog.records:
            for t in (_track, *tracks):
                assert t.uuid_id not in record.getMessage()

    def test_the_singular_form_for_one_track(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        _db, manager, _track = _setup(tmp_path)
        _counting(monkeypatch, _png())
        self._full_disk_on(monkeypatch, {1})

        with caplog.at_level("INFO", logger="uvicorn.error"):
            manager.backfill_cover_art()

        assert self._lines(caplog) == [
            "Cover art for 1 track could not be stored (no room on the disk, or the "
            "database refused the write); it is tried again by itself when there is room."
        ]


class TestTheBackfillWaitsAndIsRunAgain:
    """Art a pass could not store waits in the list of waiting work as one entry
    for the whole backfill; handed back, one job on the pool runs the pass again
    while the server runs, with a cover-art slot at maintenance level around
    each track's work, and the stop checked between tracks."""

    FLOOR = 1000
    ROOM_LINE = (
        " could not be stored (no room on the disk, or the database refused "
        "the write); it is tried again by itself when there is room."
    )
    REFUSED_LINE = (
        " could not be stored (no room on the disk, or the database refused "
        "the write); it is tried again by itself."
    )
    PASS_FAILED_LINE = (
        "A pass of cover art for the tracks that were owed failed unexpectedly (RuntimeError); "
        "those still without art are read again at the next start."
    )

    def _world(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, *, attach: bool = True
    ) -> SimpleNamespace:
        import errno
        import threading
        from types import SimpleNamespace

        from app.services.waiting_work import WaitingWork
        from app.services.work_pool import WorkPool

        db, manager, first = _setup(tmp_path)
        tracks = [first, *TestAFailedWriteForLackOfRoom._tracks(tmp_path, db, ("b",))]
        art = {t.file_path: TestAFailedWriteForLackOfRoom._image(t.metadata.title) for t in tracks}
        w = SimpleNamespace(
            db=db,
            manager=manager,
            tracks=tracks,
            art=art,
            now=[0.0],
            free=[0],
            full=[False],
            extracted=[],
            asked=[],
            stop=threading.Event(),
            on_extract=lambda: None,
        )
        w.waiting = WaitingWork(
            clock=lambda: w.now[0], reader=lambda d: SimpleNamespace(free=w.free[0])
        )
        w.pool = WorkPool(hard_maximum=1, base_budget=1)
        real_acquire: Callable[..., Slot | None] = w.pool.acquire

        def acquire(
            level: WorkLevel | Callable[[], WorkLevel | None], **kwargs: object
        ) -> Slot | None:
            w.asked.append((level, kwargs["source"]))
            return real_acquire(level, **kwargs)

        w.pool.acquire = acquire
        real_submit: Callable[..., Future[object]] = w.pool.submit
        w.jobs = []

        def submit(*args: object, **kwargs: object) -> Future[object]:
            w.jobs.append(real_submit(*args, **kwargs))
            return w.jobs[-1]

        w.pool.submit = submit

        def extract(path: Path) -> bytes:
            held = metadata._tool_options.get().held
            w.extracted.append((Path(path), held, getattr(held, "released", None)))
            w.on_extract()
            return art[Path(path)]

        monkeypatch.setattr(EXTRACT, extract)
        real_open = Path.open

        def fake_open(
            self: Path,
            mode: str = "r",
            # Reason: forwards the caller's arguments into Path.open's own overloads
            *args,  # noqa: ANN002
            # Reason: forwards the caller's arguments into Path.open's own overloads
            **kwargs,  # noqa: ANN003
        ) -> IO[Any]:
            if mode == "xb" and w.full[0]:
                raise OSError(errno.ENOSPC, "No space left on device")
            return real_open(self, mode, *args, **kwargs)

        monkeypatch.setattr(Path, "open", fake_open)
        w.attach = lambda: manager.wait_when_owed(
            waiting_work=w.waiting, pool=w.pool, should_stop=w.stop.is_set, floor=self.FLOOR
        )
        if attach:
            w.attach()
        return w

    @staticmethod
    def _close(w: SimpleNamespace) -> None:
        w.waiting.close()
        w.pool.close()

    @staticmethod
    def _lines(caplog: pytest.LogCaptureFixture, text: str) -> list[str]:
        return [r.getMessage() for r in caplog.records if text in r.getMessage()]

    def _owed_at_start_up(
        self,
        tmp_path: Path,
        monkeypatch: pytest.MonkeyPatch,
        caplog: pytest.LogCaptureFixture,
        before: Callable[[SimpleNamespace], None] = lambda w: None,
    ) -> SimpleNamespace:
        w = self._world(tmp_path, monkeypatch, attach=False)
        w.full[0] = True
        before(w)
        with caplog.at_level("INFO", logger="uvicorn.error"):
            w.manager.backfill_cover_art()
            w.attach()
        return w

    def _look(self, w: SimpleNamespace) -> None:
        w.now[0] += 600
        w.waiting.pass_due(w.now[0])
        for job in w.jobs:
            job.result(timeout=5)

    def test_a_start_up_pass_whose_write_finds_no_room_registers_one_entry(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.cover_art_manager import BACKFILL_WAIT_KEY

        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            assert list(w.waiting._entries) == [BACKFILL_WAIT_KEY]
            assert w.waiting._entries[BACKFILL_WAIT_KEY].room == (
                tmp_path / "cover_art",
                max(len(b) for b in w.art.values()),
                self.FLOOR,
            )
            assert self._lines(caplog, self.ROOM_LINE) == [
                "Cover art for 2 tracks" + self.ROOM_LINE
            ]
            # The start-up pass took no slot and ran on the start-up lane.
            assert w.asked == []
            assert all(held is None for _, held, _ in w.extracted)
        finally:
            self._close(w)

    def test_with_room_back_the_pass_runs_again_with_a_maintenance_slot_per_track(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.work_pool import WorkLevel

        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.extracted.clear()
            w.full[0] = False
            self._look(w)  # no room yet: nothing is handed back
            assert w.asked == [] and w.extracted == []

            w.free[0] = 10**9
            self._look(w)

            assert w.asked == [(WorkLevel.MAINTENANCE, "cover_art")] * 2
            helds = [held for _, held, _ in w.extracted]
            assert [p for p, _, _ in w.extracted] == [t.file_path for t in w.tracks]
            assert all(h.source == "cover_art" and h.level is WorkLevel.MAINTENANCE for h in helds)
            assert [released for _, _, released in w.extracted] == [False, False]
            assert helds[0] is not helds[1]
            assert all(t.metadata.cover_art_id is not None for t in stored_tracks(w.db))
            assert w.waiting._entries == {}

            self._look(w)  # handed back once
            assert len(w.asked) == 2
        finally:
            self._close(w)

    def test_tracks_still_failing_wait_again_with_no_second_line(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.cover_art_manager import BACKFILL_WAIT_KEY

        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.free[0] = 10**9
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look(w)

            assert len(w.asked) == 2
            entry = w.waiting._entries[BACKFILL_WAIT_KEY]
            assert list(w.waiting._entries) == [BACKFILL_WAIT_KEY] and not entry.in_flight
            assert len(self._lines(caplog, self.ROOM_LINE)) == 1
            assert all(t.metadata.cover_art_id is None for t in stored_tracks(w.db))
        finally:
            self._close(w)

    def test_a_stop_between_tracks_ends_the_live_pass_and_takes_no_further_slot(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.extracted.clear()
            w.full[0] = False
            w.free[0] = 10**9
            w.on_extract = w.stop.set
            self._look(w)

            assert len(w.asked) == 1
            assert len(w.extracted) == 1
        finally:
            self._close(w)

    def test_a_pass_whose_thread_could_not_start_waits_again_and_is_handed_back_later(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        from concurrent.futures import Future

        from app.services.cover_art_manager import BACKFILL_WAIT_KEY

        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.free[0] = 10**9
            submitted = []

            def could_not_start(*args: object, **kwargs: object) -> Future[object]:
                future = Future()
                future.set_exception(RuntimeError("can't start new thread"))
                submitted.append(future)
                return future

            w.pool.submit = could_not_start
            w.now[0] += 600
            w.waiting.pass_due(w.now[0])

            assert len(submitted) == 1
            assert not w.waiting._entries[BACKFILL_WAIT_KEY].in_flight

            w.now[0] += 600
            w.waiting.pass_due(w.now[0])
            assert len(submitted) == 2
        finally:
            self._close(w)

    def test_a_refused_write_waits_on_time_only_and_says_so(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.cover_art_manager import BACKFILL_WAIT_KEY

        w = self._world(tmp_path, monkeypatch)
        try:

            def refused(
                conn: sqlite3.Connection, uuid_id: str, *args: object, **kwargs: object
            ) -> NoReturn:
                raise sqlite_error("database or disk is full")

            monkeypatch.setattr(w.db, "_bump_track_revision", refused)
            with caplog.at_level("INFO", logger="uvicorn.error"):
                w.manager.backfill_cover_art()

            assert w.waiting._entries[BACKFILL_WAIT_KEY].room is None
            assert self._lines(caplog, self.REFUSED_LINE) == [
                "Cover art for 2 tracks" + self.REFUSED_LINE
            ]
            assert self._lines(caplog, self.ROOM_LINE) == []
        finally:
            self._close(w)

    def test_a_write_without_room_says_it_is_tried_again_when_there_is_room(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        w = self._world(tmp_path, monkeypatch)
        try:
            w.full[0] = True
            with caplog.at_level("INFO", logger="uvicorn.error"):
                w.manager.backfill_cover_art()

            assert self._lines(caplog, "could not be stored") == [
                "Cover art for 2 tracks" + self.ROOM_LINE
            ]
        finally:
            self._close(w)

    def _look_and_settle(self, w: SimpleNamespace) -> None:
        """A look whose jobs may have raised: waits for them, reads no result."""
        from concurrent.futures import wait

        w.now[0] += 600
        w.waiting.pass_due(w.now[0])
        wait(w.jobs, timeout=5)

    def test_a_failed_read_of_the_owed_tracks_keeps_the_art_waiting(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        import app.database.cover_art as cover_art_part
        from app.services.cover_art_manager import BACKFILL_WAIT_KEY

        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.extracted.clear()
            w.full[0] = False
            w.free[0] = 10**9

            def refused(row: object) -> NoReturn:
                raise sqlite_error("database is locked")

            monkeypatch.setattr(cover_art_part, "_row_to_track", refused)
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look(w)
                entry = w.waiting._entries.get(BACKFILL_WAIT_KEY)
                assert entry is not None and not entry.in_flight
                assert entry.room is None
                self._look(w)  # refused again: it waits on, with no second line

            assert list(w.waiting._entries) == [BACKFILL_WAIT_KEY]
            assert self._lines(caplog, self.REFUSED_LINE) == [
                "Cover art for 2 tracks" + self.REFUSED_LINE
            ]
            assert self._lines(caplog, "Failed to get tracks missing cover art") == []
            assert w.extracted == []
        finally:
            self._close(w)

    def test_an_unexpected_error_on_one_track_does_not_end_the_live_pass(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.extracted.clear()
            w.full[0] = False
            w.free[0] = 10**9

            def odd_first() -> None:
                if len(w.extracted) == 1:
                    raise RuntimeError("an odd picture")

            w.on_extract = odd_first
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look_and_settle(w)

            assert [p for p, _, _ in w.extracted] == [t.file_path for t in w.tracks]
            ids = {t.uuid_id: t.metadata.cover_art_id for t in stored_tracks(w.db)}
            assert ids[w.tracks[0].uuid_id] is None and ids[w.tracks[1].uuid_id] is not None
            # The track that failed unexpectedly is not owed: the wait ends.
            assert w.waiting._entries == {}
            assert w.pool.running == 0
            assert self._lines(caplog, "failed unexpectedly") == [
                (
                    "Cover art for 1 track failed unexpectedly (RuntimeError); it is tried again "
                    "at the next start."
                )
            ]
            for record in caplog.records:
                for t in w.tracks:
                    assert t.uuid_id not in record.getMessage()
                    assert str(t.file_path) not in record.getMessage()
        finally:
            self._close(w)

    def test_a_live_pass_works_only_on_the_tracks_that_were_owed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        def no_picture_read_for_the_second(w: SimpleNamespace) -> None:
            w.art[w.tracks[1].file_path] = None  # nobody could look: not owed

        w = self._owed_at_start_up(
            tmp_path, monkeypatch, caplog, before=no_picture_read_for_the_second
        )
        try:
            w.extracted.clear()
            w.full[0] = False
            w.free[0] = 10**9
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look(w)

            assert [p for p, _, _ in w.extracted] == [w.tracks[0].file_path]
            assert len(self._lines(caplog, "No art extracted for")) == 1
            assert w.waiting._entries == {}
        finally:
            self._close(w)

    def test_a_stop_before_the_write_ends_the_live_pass_quietly(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.extracted.clear()
            w.full[0] = False
            w.free[0] = 10**9
            w.on_extract = w.stop.set
            caplog.clear()
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look(w)

            assert len(w.extracted) == 1
            assert all(t.metadata.cover_art_id is None for t in stored_tracks(w.db))
            assert files_under(tmp_path / "cover_art") == []
            assert [r.getMessage() for r in caplog.records if r.levelname != "INFO"] == []
            assert w.pool.running == 0
        finally:
            self._close(w)

    def test_a_reason_changing_from_no_room_to_a_refused_write_gives_one_new_line(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.cover_art_manager import BACKFILL_WAIT_KEY

        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.full[0] = False
            w.free[0] = 10**9

            def refused(
                conn: sqlite3.Connection, uuid_id: str, *args: object, **kwargs: object
            ) -> NoReturn:
                raise sqlite_error("database or disk is full")

            monkeypatch.setattr(w.db, "_bump_track_revision", refused)
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look(w)
                self._look(w)

            assert w.waiting._entries[BACKFILL_WAIT_KEY].room is None
            assert self._lines(caplog, self.ROOM_LINE) == [
                "Cover art for 2 tracks" + self.ROOM_LINE
            ]
            assert self._lines(caplog, self.REFUSED_LINE) == [
                "Cover art for 2 tracks" + self.REFUSED_LINE
            ]
        finally:
            self._close(w)

    def test_a_refused_write_is_handed_back_with_no_room_question(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        w = self._world(tmp_path, monkeypatch)
        try:

            def refused(
                conn: sqlite3.Connection, uuid_id: str, *args: object, **kwargs: object
            ) -> NoReturn:
                raise sqlite_error("database or disk is full")

            monkeypatch.setattr(w.db, "_bump_track_revision", refused)
            w.manager.backfill_cover_art()
            asked_for_room = []
            w.waiting._reader = asked_for_room.append
            self._look(w)

            assert asked_for_room == []
            assert len(w.asked) == 2
        finally:
            self._close(w)

    def test_a_track_owed_and_then_failing_unexpectedly_does_not_keep_the_wait(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.full[0] = False
            w.free[0] = 10**9

            def refused(
                conn: sqlite3.Connection, uuid_id: str, *args: object, **kwargs: object
            ) -> NoReturn:
                raise sqlite_error("database or disk is full")

            def broken_release(cover_art_id: int, **kwargs: bool) -> NoReturn:
                raise RuntimeError("a broken release")

            monkeypatch.setattr(w.db, "_bump_track_revision", refused)
            monkeypatch.setattr(w.manager, "release_if_unreferenced", broken_release)
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look_and_settle(w)

            assert w.waiting._entries == {}
            assert self._lines(caplog, "failed unexpectedly") == [
                (
                    "Cover art for 2 tracks failed unexpectedly (RuntimeError); it is tried again "
                    "at the next start."
                )
            ]
            assert self._lines(caplog, self.REFUSED_LINE) == []
        finally:
            self._close(w)

    def test_a_stop_after_the_image_is_stored_releases_it_and_ends_quietly(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.extracted.clear()
            w.full[0] = False
            w.free[0] = 10**9
            real_add = w.manager.add_album_art_with_status

            def add_then_stop(image_bytes: bytes, *, owner_id: int) -> CoverArtAddResult:
                result = real_add(image_bytes, owner_id=owner_id)
                w.stop.set()
                return result

            monkeypatch.setattr(w.manager, "add_album_art_with_status", add_then_stop)
            caplog.clear()
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look(w)

            assert len(w.extracted) == 1
            assert all(t.metadata.cover_art_id is None for t in stored_tracks(w.db))
            assert stored_paths(w.db) == set()
            assert files_under(tmp_path / "cover_art") == []
            assert [r.getMessage() for r in caplog.records if r.levelname != "INFO"] == []
            assert w.pool.running == 0
        finally:
            self._close(w)

    def test_a_release_that_fails_after_the_stop_still_ends_quietly(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        import errno

        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.extracted.clear()
            w.full[0] = False
            w.free[0] = 10**9
            real_add = w.manager.add_album_art_with_status

            def add_then_stop(image_bytes: bytes, *, owner_id: int) -> CoverArtAddResult:
                result = real_add(image_bytes, owner_id=owner_id)
                w.stop.set()
                return result

            def broken_release(cover_art_id: int, **kwargs: bool) -> NoReturn:
                raise OSError(errno.EIO, "Input/output error")

            monkeypatch.setattr(w.manager, "add_album_art_with_status", add_then_stop)
            monkeypatch.setattr(w.manager, "release_if_unreferenced", broken_release)
            caplog.clear()
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look(w)

            assert len(w.extracted) == 1
            assert all(t.metadata.cover_art_id is None for t in stored_tracks(w.db))
            assert [r.getMessage() for r in caplog.records if r.levelname != "INFO"] == []
            assert w.pool.running == 0
        finally:
            self._close(w)

    def test_a_live_pass_writes_its_progress_only_at_debug(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.full[0] = False
            w.free[0] = 10**9
            caplog.clear()
            with caplog.at_level("DEBUG", logger="uvicorn.error"):
                self._look(w)

            progress = [
                r.levelname
                for r in caplog.records
                if "Backfilling cover art" in r.getMessage()
                or "backfill complete" in r.getMessage()
            ]
            assert progress == ["DEBUG", "DEBUG"]
            assert w.waiting._entries == {}
        finally:
            self._close(w)

    def test_a_read_that_fails_for_a_reason_other_than_the_database_ends_the_wait_with_one_line(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.extracted.clear()
            w.full[0] = False
            w.free[0] = 10**9

            def broken() -> NoReturn:
                raise RuntimeError("a broken read")

            monkeypatch.setattr(w.db, "get_deleting_user_ids", broken)
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look(w)
                jobs = len(w.jobs)
                self._look(w)

            assert w.waiting._entries == {}
            assert len(w.jobs) == jobs == 1
            assert w.extracted == []
            assert self._lines(caplog, "failed unexpectedly") == [self.PASS_FAILED_LINE]
            assert self._lines(caplog, self.REFUSED_LINE) == []
        finally:
            self._close(w)

    def test_a_pass_that_fails_when_every_owed_track_got_art_meanwhile_claims_none_remain(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.extracted.clear()
            w.full[0] = False
            w.free[0] = 10**9

            def broken() -> NoReturn:
                # The first read showed the tracks owed; before this one, each got art.
                for track in w.tracks:
                    art_id = w.manager.add_album_art(w.art[track.file_path], owner_id=w.db.owner_id)
                    assert w.db.update_track_cover_art_id(
                        track.uuid_id, art_id, owner_id=w.db.owner_id
                    )
                raise RuntimeError("a broken read")

            monkeypatch.setattr(w.db, "get_deleting_user_ids", broken)
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look(w)

            assert all(t.metadata.cover_art_id is not None for t in stored_tracks(w.db))
            lines = self._lines(caplog, "failed unexpectedly")
            assert lines == [self.PASS_FAILED_LINE]
            assert "still owed" not in lines[0]
        finally:
            self._close(w)

    def test_a_pass_that_fails_after_some_tracks_were_done_gives_no_count(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.extracted.clear()
            w.full[0] = False
            w.free[0] = 10**9
            counting = w.pool.acquire

            def broken_after_the_first(level: WorkLevel, **kwargs: object) -> Slot | None:
                if len(w.extracted) == 1:
                    raise RuntimeError("a broken pool")
                return counting(level, **kwargs)

            w.pool.acquire = broken_after_the_first
            with caplog.at_level("INFO", logger="uvicorn.error"):
                self._look(w)

            # Which of the two was done first is the database's order: exactly one has art.
            ids = [t.metadata.cover_art_id for t in stored_tracks(w.db)]
            assert sum(1 for art_id in ids if art_id is not None) == 1
            assert w.waiting._entries == {}
            assert self._lines(caplog, "failed unexpectedly") == [self.PASS_FAILED_LINE]
        finally:
            self._close(w)

    def test_a_closed_pool_leaves_the_art_waiting_and_writes_nothing(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.cover_art_manager import BACKFILL_WAIT_KEY

        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.free[0] = 10**9
            w.pool.close()
            caplog.clear()
            with caplog.at_level("INFO", logger="uvicorn.error"):
                w.now[0] += 600
                w.waiting.pass_due(w.now[0])

            assert len(w.jobs) == 1 and w.jobs[0].cancelled()
            entry = w.waiting._entries[BACKFILL_WAIT_KEY]
            assert not entry.in_flight
            assert caplog.records == []
        finally:
            w.waiting.close()

    def test_a_submission_that_raises_leaves_no_pass_running(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.cover_art_manager import BACKFILL_WAIT_KEY

        w = self._owed_at_start_up(tmp_path, monkeypatch, caplog)
        try:
            w.free[0] = 10**9

            def raises(*args: object, **kwargs: object) -> NoReturn:
                raise RuntimeError("the pool refused the job")

            w.pool.submit = raises
            w.now[0] += 600
            w.waiting.pass_due(w.now[0])

            assert not w.waiting._entries[BACKFILL_WAIT_KEY].in_flight
        finally:
            self._close(w)


def test_the_assignment_leaves_a_track_that_got_art_meanwhile_alone(tmp_path: Path) -> None:
    db, manager, track = _setup(tmp_path)
    first = manager.add_album_art(_png(), owner_id=db.owner_id)
    other = manager.add_album_art(
        TestAFailedWriteForLackOfRoom._image("other"), owner_id=db.owner_id
    )
    assert db.update_track_cover_art_id(track.uuid_id, first, owner_id=db.owner_id)

    assert db.update_track_cover_art_id(track.uuid_id, other, owner_id=db.owner_id) is False

    assert TestTheMarkIsClearedWithTheArt._cover_art_id(db, track.uuid_id) == first


def test_the_assignment_of_an_image_released_meanwhile_writes_nothing(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    db, manager, track = _setup(tmp_path)
    art = manager.add_album_art(_png(), owner_id=db.owner_id)
    assert manager.release_if_unreferenced(art)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert db.update_track_cover_art_id(track.uuid_id, art, owner_id=db.owner_id) is False

    assert TestTheMarkIsClearedWithTheArt._cover_art_id(db, track.uuid_id) is None
    assert caplog.records == []


def test_the_start_up_registers_the_art_its_pass_left_owed(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    from fastapi.testclient import TestClient

    from app.services.cover_art_manager import BACKFILL_WAIT_KEY, _Owed

    def leaves_one_owed(self: CoverArtManager) -> None:
        self._settle(_Owed(uuids={"owed"}))

    monkeypatch.setattr(CoverArtManager, "backfill_cover_art", leaves_one_owed)
    with TestClient(configure_app(encoders=("aac",)).app) as client:
        assert list(client.app.state.waiting_work._entries) == [BACKFILL_WAIT_KEY]


def test_a_mark_the_database_could_not_store_raises(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _manager, track = _setup(tmp_path)

    def refused(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database or disk is full")

    monkeypatch.setattr(db, "_connection", refused)

    with pytest.raises(sqlite3.OperationalError):
        db.mark_cover_art_unusable(track.uuid_id, owner_id=db.owner_id)


@pytest.mark.parametrize(
    "answer",
    [
        metadata.CoverArtTooLarge("too large"),
        b"",
    ],
    ids=["over the size cap", "no picture"],
)
def test_a_track_that_got_art_meanwhile_gets_no_line_about_a_later_read(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    answer: bytes | Exception,
) -> None:
    db, manager, track = _setup(tmp_path)
    art = manager.add_album_art(TestAFailedWriteForLackOfRoom._image("other"), owner_id=db.owner_id)

    def art_given_meanwhile(path: Path) -> bytes:
        assert db.update_track_cover_art_id(track.uuid_id, art, owner_id=db.owner_id)
        if isinstance(answer, Exception):
            raise answer
        return answer

    monkeypatch.setattr(EXTRACT, art_given_meanwhile)
    with caplog.at_level("INFO", logger="uvicorn.error"):
        manager.backfill_cover_art()

    assert [r.getMessage() for r in caplog.records if '"a.mp3"' in r.getMessage()] == []
    assert TestTheMarkIsClearedWithTheArt._cover_art_id(db, track.uuid_id) == art
    assert _unusable(db, track.uuid_id) == 0


@pytest.mark.parametrize("meanwhile", ["the track got art", "the image is gone"])
def test_an_assignment_declined_by_its_guard_is_no_fault_and_leaves_no_image(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    meanwhile: str,
) -> None:
    db, manager, track = _setup(tmp_path)
    _counting(monkeypatch, _png())
    other = manager.add_album_art(
        TestAFailedWriteForLackOfRoom._image("other"), owner_id=db.owner_id
    )
    # The track that has art already keeps the other image referenced; the
    # second is the one the pass works on.
    assert db.update_track_cover_art_id(track.uuid_id, other, owner_id=db.owner_id)
    second = Track(
        file_path=tmp_path / "b.mp3",
        metadata=TrackMetaData(
            title="B", artist="Artist", codec="mp3", duration=1.0, has_album_art=True
        ),
    )
    second.file_path.write_bytes(b"audio")
    assert db.add_track(second)
    real_update = db.update_track_cover_art_id
    kept = {other}

    def declined(uuid_id: str, cover_art_id: int, *, owner_id: int) -> bool:
        if meanwhile == "the track got art":
            assert real_update(uuid_id, other, owner_id=owner_id)
        else:
            assert manager.release_if_unreferenced(cover_art_id)
        return real_update(uuid_id, cover_art_id, owner_id=owner_id)

    monkeypatch.setattr(db, "update_track_cover_art_id", declined)
    with caplog.at_level("INFO", logger="uvicorn.error"):
        manager.backfill_cover_art()

    assert [r.getMessage() for r in caplog.records if r.levelno >= 30] == []
    assert manager._owed is None
    assert stored_paths(db) == {str(manager.get_album_art(i)) for i in kept}
    assert sorted(p.name for p in files_under(tmp_path / "cover_art")) == [
        must(manager.get_album_art(i)).name for i in kept
    ]


def _journal_naming(
    db: OwnedTestDatabase, tmp_path: Path, owner_id: int, cover_art_id: int
) -> None:
    """An upload commit journal row of this owner that names the image (no track does)."""
    from tests.identity_worker_fixtures import sql
    from tests.upload_commit_fixtures import accept, ready_item

    uploads = tmp_path / f"uploads-{owner_id}" / ".uploads"
    uploads.mkdir(parents=True)
    commit = accept(db, ready_item(db, uploads, owner_id=owner_id))
    sql(
        db,
        "UPDATE upload_commit_journal SET cover_art_id = ? WHERE owner_id = ? AND "
        "operation_uuid = ?",
        (cover_art_id, owner_id, commit["op"]),
    )


@pytest.mark.parametrize("journaled", [True, False])
def test_a_declined_assignment_keeps_an_image_an_upload_journal_names(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, journaled: bool
) -> None:
    db, manager, _track = _setup(tmp_path)
    image = _png()
    _counting(monkeypatch, image)
    alex = add_test_user(db, "alex")

    def declined(uuid_id: str, cover_art_id: int, *, owner_id: int) -> bool:
        # Another owner's upload found the same bytes meanwhile and journaled them.
        if journaled:
            _journal_naming(db, tmp_path, alex, cover_art_id)
        return False

    monkeypatch.setattr(db, "update_track_cover_art_id", declined)
    manager.backfill_cover_art()

    row = db.get_cover_art_by_sha256(hashlib.sha256(image).hexdigest())
    if journaled:
        assert row is not None
        assert (tmp_path / "cover_art" / row.file_name).read_bytes() == image
    else:
        assert row is None
        assert files_under(tmp_path / "cover_art") == []


_ASSIGNMENT_FAILS = (
    "CREATE TRIGGER assignment_fails BEFORE UPDATE OF revision ON tracks"
    " BEGIN SELECT RAISE(ABORT, 'forced failure'); END"
)


def test_a_failed_assignment_raises_and_a_track_with_art_keeps_it(tmp_path: Path) -> None:
    db, manager, track = _setup(tmp_path)
    first = manager.add_album_art(_png(), owner_id=db.owner_id)
    other = manager.add_album_art(
        TestAFailedWriteForLackOfRoom._image("other"), owner_id=db.owner_id
    )
    sql_exec(db, _ASSIGNMENT_FAILS)

    with pytest.raises(sqlite3.IntegrityError, match="forced failure"):
        db.update_track_cover_art_id(track.uuid_id, first, owner_id=db.owner_id)
    assert TestTheMarkIsClearedWithTheArt._cover_art_id(db, track.uuid_id) is None

    sql_exec(db, "DROP TRIGGER assignment_fails")
    assert db.update_track_cover_art_id(track.uuid_id, first, owner_id=db.owner_id) is True
    assert db.update_track_cover_art_id(track.uuid_id, other, owner_id=db.owner_id) is False
    assert TestTheMarkIsClearedWithTheArt._cover_art_id(db, track.uuid_id) == first


@pytest.mark.parametrize("in_use", ["by nobody", "stored before", "by an import"])
def test_a_failed_assignment_releases_only_a_new_unused_image_and_the_next_pass_assigns_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture, in_use: str
) -> None:
    db, manager, track = _setup(tmp_path)
    _counting(monkeypatch, _png())
    alex = add_test_user(db, "alex")
    if in_use == "stored before":
        manager.add_album_art(_png(), owner_id=alex)
    sql_exec(db, _ASSIGNMENT_FAILS)
    real_update = db.update_track_cover_art_id

    def fails(uuid_id: str, cover_art_id: int, *, owner_id: int) -> bool:
        if in_use == "by an import":
            _journal_naming(db, tmp_path, alex, cover_art_id)
        return real_update(uuid_id, cover_art_id, owner_id=owner_id)

    with monkeypatch.context() as failing, caplog.at_level("WARNING", logger="uvicorn.error"):
        failing.setattr(db, "update_track_cover_art_id", fails)
        manager.backfill_cover_art()

    assert [r.getMessage() for r in caplog.records] == [
        f'  [1/1] Cover art of "a.mp3" of user {db.owner_id} was not stored (IntegrityError); '
        "it is tried again at the next start"
    ]
    left = [] if in_use == "by nobody" else [_png()]
    assert len(stored_paths(db)) == len(left)
    assert [p.read_bytes() for p in files_under(tmp_path / "cover_art")] == left

    sql_exec(db, "DROP TRIGGER assignment_fails")
    manager.backfill_cover_art()

    art_id = must(TestTheMarkIsClearedWithTheArt._cover_art_id(db, track.uuid_id))
    assert must(manager.get_album_art(art_id)).read_bytes() == _png()


def test_a_release_that_fails_after_a_failed_assignment_hides_neither_failure(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, manager, _track = _setup(tmp_path)
    _counting(monkeypatch, _png())
    sql_exec(db, _ASSIGNMENT_FAILS)

    def broken(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite3.DatabaseError("database disk image is malformed")

    monkeypatch.setattr(db, "delete_cover_art", broken)
    with caplog.at_level("WARNING", logger="uvicorn.error"):
        manager.backfill_cover_art()

    assert [r.getMessage().split("(")[-1].split(")")[0] for r in caplog.records] == [
        "DatabaseError",
        "IntegrityError",
    ]


def test_a_release_outside_the_backfill_still_removes_an_image_a_journal_names(
    tmp_path: Path,
) -> None:
    db, manager, _track = _setup(tmp_path)
    image = _png()
    cover_art_id = manager.add_album_art(image, owner_id=db.owner_id)
    path = must(manager.get_album_art(cover_art_id))
    _journal_naming(db, tmp_path, add_test_user(db, "alex"), cover_art_id)

    assert manager.release_if_unreferenced(cover_art_id)

    assert db.get_cover_art_by_sha256(hashlib.sha256(image).hexdigest()) is None
    assert not path.exists()


class TestTheStartUpPassGoesOnAfterAnUnexpectedError:
    """A track whose work raises unexpectedly at start-up does not end the
    pass (nor the start): the tracks after it are still handled, and the pass
    writes one line with the count and the kinds of error."""

    @staticmethod
    def _three(
        tmp_path: Path, monkeypatch: pytest.MonkeyPatch, errors: list[Exception | bytes]
    ) -> tuple[OwnedTestDatabase, CoverArtManager, list[Track]]:
        db, manager, first = _setup(tmp_path)
        tracks = [first, *TestAFailedWriteForLackOfRoom._tracks(tmp_path, db, ("b", "c"))]
        answers = {t.file_path: e for t, e in zip(tracks, errors, strict=False)}
        answers[tracks[2].file_path] = _png()

        def extract(path: Path) -> bytes:
            answer = answers[Path(path)]
            if isinstance(answer, Exception):
                raise answer
            return answer

        monkeypatch.setattr(EXTRACT, extract)
        return db, manager, tracks

    def test_two_failures_are_counted_with_their_kinds_and_the_third_is_assigned(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        db, manager, tracks = self._three(
            tmp_path, monkeypatch, [RuntimeError("odd"), KeyError("odd")]
        )

        with caplog.at_level("INFO", logger="uvicorn.error"):
            manager.backfill_cover_art()

        ids = {t.uuid_id: t.metadata.cover_art_id for t in stored_tracks(db)}
        assert [ids[t.uuid_id] is None for t in tracks] == [True, True, False]
        assert [
            r.getMessage() for r in caplog.records if "failed unexpectedly" in r.getMessage()
        ] == [
            "Cover art for 2 tracks failed unexpectedly (KeyError, RuntimeError); "
            "they have no cover art and are read again at the next start."
        ]
        assert manager._owed is None
        for record in caplog.records:
            for t in tracks:
                assert t.uuid_id not in record.getMessage()

    def test_the_singular_form_for_one_track(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        _db, manager, _tracks = self._three(tmp_path, monkeypatch, [RuntimeError("odd"), _png()])

        with caplog.at_level("INFO", logger="uvicorn.error"):
            manager.backfill_cover_art()

        assert [
            r.getMessage() for r in caplog.records if "failed unexpectedly" in r.getMessage()
        ] == [
            "Cover art for 1 track failed unexpectedly (RuntimeError); "
            "it has no cover art and is read again at the next start."
        ]


def test_a_backfill_line_names_the_file_inside_the_music_folder_and_its_owner(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    library = tmp_path / "music"
    (library / "someone" / "Artist" / "Album").mkdir(parents=True)
    db = OwnedTestDatabase(
        context=DatabaseContext(
            database_path=tmp_path / "database.db",
            init_sql_path=Path(__file__).parent.parent / "app" / "database" / "init.sql",
        )
    )
    db.initialize()
    manager = CoverArtManager(
        ctx=CoverArtContext(
            cover_art_dir=tmp_path / "cover_art",
            database=db,
            music_library_dir=library,
        )
    )
    track = Track(
        file_path=library / "someone" / "Artist" / "Album" / "01 Song.mp3",
        metadata=TrackMetaData(
            title="A", artist="Artist", codec="mp3", duration=1.0, has_album_art=True
        ),
    )
    track.file_path.write_bytes(b"audio")
    assert db.add_track(track)
    _counting(monkeypatch, metadata.CoverArtTooLarge("too large"))

    with caplog.at_level("INFO", logger="uvicorn.error"):
        manager.backfill_cover_art()

    lines = [
        r.getMessage()
        for r in caplog.records
        if r.levelname == "WARNING" and "too large" in r.getMessage()
    ]
    assert len(lines) == 1
    owner = stored_tracks(db)[0].owner_id
    assert f'"Artist/Album/01 Song.mp3" of user {owner}' in lines[0]
    assert "someone/" not in lines[0]
    assert str(tmp_path) not in lines[0]
    assert track.uuid_id not in lines[0]


def test_a_picture_over_the_pixel_limit_is_called_too_large_not_unreadable(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    _db, manager, _track = _setup(tmp_path)
    monkeypatch.setattr("app.services.cover_art_manager.COVER_ART_MAX_PIXELS", 10_000)
    buffer = BytesIO()
    Image.new("RGB", (200, 200), (200, 10, 10)).save(buffer, format="PNG")
    _counting(monkeypatch, buffer.getvalue())

    with caplog.at_level("INFO", logger="uvicorn.error"):
        manager.backfill_cover_art()

    warnings = [r.getMessage() for r in caplog.records if r.levelname == "WARNING"]
    assert len([m for m in warnings if m.endswith("is too large; not read again")]) == 1
    assert not any("is not an image this server can read" in m for m in warnings)


def test_the_name_in_a_line_is_made_even_when_a_path_cannot_be_resolved(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, manager, track = _setup(tmp_path)
    owner = stored_tracks(db)[0].owner_id
    manager = CoverArtManager(
        ctx=CoverArtContext(
            cover_art_dir=tmp_path / "cover_art",
            database=db,
            music_library_dir=tmp_path / "elsewhere",
        )
    )
    (tmp_path / "elsewhere").mkdir()
    track.file_path.unlink()
    real_resolve = type(track.file_path).resolve

    def resolve(self: Path, *args: bool, **kwargs: bool) -> Path:
        if self == track.file_path:
            raise RuntimeError("Symlink loop")
        return real_resolve(self, *args, **kwargs)

    monkeypatch.setattr(type(track.file_path), "resolve", resolve)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        manager.backfill_cover_art()

    messages = [r.getMessage() for r in caplog.records if r.levelname == "WARNING"]
    assert f'  [1/1] Skipping "a.mp3" of user {owner} (file not found)' in messages
    assert not any("met an unexpected error" in m for m in messages)


def test_a_file_name_with_a_newline_cannot_forge_a_line(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    _db, manager, track = _setup(tmp_path, "a\nInjected line.mp3")
    track.file_path.unlink()

    with caplog.at_level("INFO", logger="uvicorn.error"):
        manager.backfill_cover_art()

    lines = [r.getMessage() for r in caplog.records if "(file not found)" in r.getMessage()]
    assert len(lines) == 1
    assert "\\n" in lines[0]
    assert "\n" not in lines[0]


def test_a_release_that_fails_names_the_track_and_no_image_id(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    db, manager, _track = _setup(tmp_path)
    owner = stored_tracks(db)[0].owner_id
    _counting(monkeypatch, _png())
    monkeypatch.setattr(db, "update_track_cover_art_id", lambda *a, **k: False)

    def locked(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(manager, "release_if_unreferenced", locked)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        manager.backfill_cover_art()

    lines = [
        r.getMessage()
        for r in caplog.records
        if r.levelname == "WARNING" and "could not be removed" in r.getMessage()
    ]
    assert lines == [
        f'  [1/1] Cover art stored for "a.mp3" of user {owner} could not be removed after it was '
        "not assigned (OperationalError)"
    ]
    assert "cover_art_id" not in lines[0]


@pytest.mark.parametrize(
    "stored, ending",
    [
        (True, "; not read again"),
        (None, "; read again at the next start"),
        (False, None),
    ],
    ids=["mark stored", "mark refused", "track got art meanwhile"],
)
def test_the_line_for_art_that_is_not_an_image_says_so_without_a_python_object(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    stored: bool | None,
    ending: str | None,
) -> None:
    db, manager, _track = _setup(tmp_path)
    _counting(monkeypatch, b"this is not an image")
    monkeypatch.setattr(db, "mark_cover_art_unusable", _mark_answering(stored))

    with caplog.at_level("INFO", logger="uvicorn.error"):
        manager.backfill_cover_art()

    lines = [
        r.getMessage()
        for r in caplog.records
        if '"a.mp3" of user' in r.getMessage() and "[1/1]" in r.getMessage()
    ]
    if ending is None:
        assert lines == []
        return
    assert len(lines) == 1
    assert "is not an image this server can read" in lines[0]
    assert "0x" not in lines[0]
    assert lines[0].endswith(ending)

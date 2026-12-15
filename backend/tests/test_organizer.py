from __future__ import annotations

import dataclasses
import logging
import os
import sqlite3
import stat
import threading
from collections.abc import Callable
from pathlib import Path
from typing import Any, ClassVar, NoReturn, Self, TypedDict, Unpack
from unittest.mock import Mock, patch

import pytest

import app.services.organizer as organizer
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services import file_ops
from app.services.audio_identity import AudioIdentity
from app.services.cover_art_manager import CoverArtAddResult, CoverArtTooManyPixels
from app.services.ffmpeg_runner import CaptureResult
from app.services.file_ops import MoveResult, OpenedSource
from app.services.import_outcome import ImportOutcome
from app.services.keyed_locks import KeyedLocks
from app.services.organizer import Organizer
from app.services.path_sanitize import PathEscapesRoot
from tests.name_clash_rig import Rig
from tests.owned_database import OwnedTestDatabase
from tests.rows import must


class _MetaFields(TypedDict, total=False):
    duration: float
    artist: str
    album: str
    album_artist: str


class _CtxOptions(TypedDict, total=False):
    folder_tracks: Callable[[Path], list[dict]]


class _WatchedLocks(KeyedLocks[Path]):
    """``file_ops``' folder locks, watched. ``lock_for`` hands out the real
    per-key lock in a wrapper that records each entry as (thread, lock). On the
    ``contender`` thread the entry first tries the shared lock without blocking:
    ``contended`` records whether that try was refused (False: the lock was
    free, which a test reports), ``tried`` is set after the try, and then the
    lock is waited for as the product waits for it."""

    def __init__(self) -> None:
        super().__init__()
        self.entered: list[tuple[threading.Thread, threading.Lock]] = []
        self.contender: threading.Thread | None = None
        self.contended: bool | None = None
        self.tried = threading.Event()

    def raw(self, key: Path) -> threading.Lock:
        return super().lock_for(key)

    def lock_for(self, key: Path) -> _WatchedLock:
        return _WatchedLock(self, super().lock_for(key))


class _WatchedLock:
    def __init__(self, locks: _WatchedLocks, lock: threading.Lock) -> None:
        self.locks, self.lock = locks, lock

    def __enter__(self) -> Self:
        me = threading.current_thread()
        self.locks.entered.append((me, self.lock))
        if me is self.locks.contender and self.locks.contended is None:
            free = self.lock.acquire(blocking=False)
            self.locks.contended = not free
            self.locks.tried.set()
            if free:
                return self
        self.lock.acquire()
        return self

    def __exit__(self, *exc: object) -> None:
        self.lock.release()


@pytest.fixture
def watched_locks(monkeypatch: pytest.MonkeyPatch) -> _WatchedLocks:
    locks = _WatchedLocks()
    monkeypatch.setattr(file_ops, "_directory_locks", locks)
    return locks


def _contender(locks: _WatchedLocks, target: Callable[[], object]) -> threading.Thread:
    """A thread whose folder-lock entry is watched; ``tried`` is also set when it
    ends, so a move that never asks for the lock is seen at once."""

    def run() -> None:
        try:
            target()
        finally:
            locks.tried.set()

    thread = threading.Thread(target=run)
    locks.contender = thread
    return thread


class TestMoveFile:
    def test_move_file__source_does_not_exist__does_not_move_file(self, tmp_path: Path) -> None:
        file_path = tmp_path / "does_not_exist.mp3"

        destination_dir = tmp_path / "destination"
        file_destination_path = tmp_path / destination_dir / "does_not_exist.mp3"

        result = organizer.move_file(file_path, file_destination_path)

        assert result == file_ops.MoveResult(moved=False)
        assert not file_destination_path.is_file()
        assert not destination_dir.is_dir()

    def test_move_file__source_does_exist__moves_files(self, tmp_path: Path) -> None:
        file_path = tmp_path / "file.mp3"
        file_path.touch()
        file_path.write_bytes(b"fake")

        destination_dir = Path(tmp_path / "music")
        destination_path = Path(destination_dir / "file.mp3")
        result = organizer.move_file(file_path, destination_path)

        assert result == file_ops.MoveResult(moved=True)
        assert destination_dir.is_dir()
        assert destination_path.is_file()

    def test_move_file__blocked_while_directory_lock_is_held__then_succeeds(
        self, tmp_path: Path, watched_locks: _WatchedLocks
    ) -> None:
        dest_parent = tmp_path / "music"
        src = tmp_path / "b.mp3"
        src.write_bytes(b"B")
        dest = dest_parent / "b.mp3"

        lock = watched_locks.raw(file_ops.directory_lock_key(dest_parent))
        lock.acquire()
        results = {}
        t = _contender(watched_locks, lambda: results.update(ok=organizer.move_file(src, dest)))
        try:
            t.start()
            assert watched_locks.tried.wait(5)
            assert watched_locks.contended is True, (
                "move_file proceeded without acquiring the directory lock"
            )
        finally:
            lock.release()
            t.join(timeout=5)

        assert results["ok"] == file_ops.MoveResult(moved=True)
        assert dest.read_bytes() == b"B"

    def test_move_file__concurrent_calls_to_same_destination__second_call_refuses(
        self, tmp_path: Path, watched_locks: _WatchedLocks
    ) -> None:
        src_a = tmp_path / "a.mp3"
        src_a.write_bytes(b"AAAA")
        dest = tmp_path / "music" / "song.mp3"

        # Simulates a concurrent move_file already in its critical section.
        lock = watched_locks.raw(file_ops.directory_lock_key(dest.parent))
        lock.acquire()
        results = {}
        t = _contender(watched_locks, lambda: results.update(a=organizer.move_file(src_a, dest)))
        try:
            t.start()
            assert watched_locks.tried.wait(5)
            assert watched_locks.contended is True

            # The "other" concurrent call places a file at dest while holding the lock.
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(b"WINNER")
        finally:
            lock.release()
            t.join(timeout=5)

        assert results["a"] == file_ops.MoveResult(
            moved=False
        )  # correctly refuses -- dest now exists
        assert dest.read_bytes() == b"WINNER"  # untouched by the losing call
        assert src_a.exists()  # loser's source file preserved, not consumed


class TestPruneEmptyDirs:
    def test_removes_a_single_empty_directory(self, tmp_path: Path) -> None:
        empty = tmp_path / "root" / "Artist"
        empty.mkdir(parents=True)

        organizer.prune_empty_dirs(empty, tmp_path / "root")

        assert not empty.exists()

    def test_walks_up_removing_multiple_empty_ancestors(self, tmp_path: Path) -> None:
        root = tmp_path / "root"
        leaf = root / "Artist" / "Album"
        leaf.mkdir(parents=True)

        organizer.prune_empty_dirs(leaf, root)

        assert not leaf.exists()
        assert not (root / "Artist").exists()
        assert root.exists()

    def test_stops_at_the_first_non_empty_ancestor(self, tmp_path: Path) -> None:
        root = tmp_path / "root"
        leaf = root / "Artist" / "Album"
        leaf.mkdir(parents=True)
        (root / "Artist" / "other_album.txt").write_bytes(b"x")

        organizer.prune_empty_dirs(leaf, root)

        assert not leaf.exists()  # the empty leaf itself is still removed
        assert (root / "Artist").exists()  # but its non-empty parent survives

    def test_never_removes_root_even_when_passed_directly(self, tmp_path: Path) -> None:
        root = tmp_path / "root"
        root.mkdir()

        organizer.prune_empty_dirs(root, root)

        assert root.exists()

    def test_tolerates_a_directory_that_is_already_gone(self, tmp_path: Path) -> None:
        root = tmp_path / "root"
        root.mkdir()
        gone = root / "Artist"  # never created

        organizer.prune_empty_dirs(gone, root)  # must not raise

        assert root.exists()


class TestSanitizedDestinationPath:
    def test_sanitized_destination_path__unsafe_album_artist__does_not_fall_back_to_artist(
        self, tmp_path: Path
    ) -> None:
        meta = TrackMetaData(album_artist="...", artist="Real Artist", album="A")
        result = organizer.sanitized_destination_path("f.mp3", meta, tmp_path)
        # Raw effective_artist picks album_artist ("..."), which
        # sanitize_path_component cannot represent as a folder name (it strips
        # entirely to dots). Must NOT silently substitute "artist" instead --
        # that would misrepresent the DB's chosen identity. Falls back to the
        # library root instead.
        assert result == tmp_path / "f.mp3"


class TestOrganizer:
    def _create_organizing_moving_organizer(
        self,
        music_dir: Path,
        *,
        add_to_database: Callable[[Track], bool] = lambda x: True,
        add_cover_art: Callable[[bytes, int | None], CoverArtAddResult] | None = None,
        release_cover_art: Mock | None = None,
    ) -> Organizer:
        ctx = organizer.OrganizerContext(
            music_library_dir=music_dir,
            should_organize_files=True,
            should_copy_files=False,
            add_to_database=add_to_database,
            add_cover_art=add_cover_art,
            release_cover_art=release_cover_art,
            owner_id=7,
        )
        return organizer.Organizer(ctx)

    def _create_nonorganizing_organizer(self, music_dir: Path) -> Organizer:
        ctx = organizer.OrganizerContext(
            music_library_dir=music_dir,
            should_organize_files=False,
            should_copy_files=False,
            add_to_database=lambda x: True,
        )
        return organizer.Organizer(ctx)

    def test_organize__organizing_moving_source_does_not_exist__does_not_organize(
        self, tmp_path: Path
    ) -> None:
        music_dir = Path(tmp_path / "music")
        organize = self._create_organizing_moving_organizer(music_dir=music_dir)
        file_path = tmp_path / "input/fake_file.mp3"

        result = organize.organize(file_path=file_path) is ImportOutcome.IMPORTED

        assert result is False
        assert not music_dir.exists()
        assert not (tmp_path / "input").exists()

    def test_organize__organizing_moving_empty_song__does_not_organize(
        self, tmp_path: Path
    ) -> None:
        music_dir = Path(tmp_path / "music")
        organize = self._create_organizing_moving_organizer(music_dir=music_dir)

        file_path = tmp_path / "file.mp3"
        file_path.touch()
        file_path.write_bytes(b"dataaaaa")

        with (
            patch("app.services.organizer.get_track_metadata") as get_track_metadata,
            patch.object(TrackMetaData, "is_empty", return_value=True),
        ):
            trackmetadata = TrackMetaData()
            get_track_metadata.return_value = trackmetadata

            result = organize.organize(file_path=file_path) is ImportOutcome.IMPORTED

            assert result is False
            assert not music_dir.exists()
            assert not Path(music_dir / "file.mp3").exists()

    @pytest.mark.parametrize(
        "trackmeta_kwargs, expected_subdir",
        [
            ({"duration": 1.0, "artist": "artist", "album": "album"}, "artist/album"),
            ({"duration": 1.0, "artist": "artist"}, "artist"),
            ({"duration": 1.0}, ""),
            (
                {
                    "duration": 1.0,
                    "artist": "artist",
                    "album": "album",
                    "album_artist": "album_artist",
                },
                "album_artist/album",
            ),
        ],
        ids=["album-and-artist", "artist-only", "no-artist-or-album", "album-artist"],
    )
    def test_organize__organizing_moving_various_scenarios(
        self, tmp_path: Path, trackmeta_kwargs: _MetaFields, expected_subdir: str
    ) -> None:
        music_dir = Path(tmp_path / "music")
        organize = self._create_organizing_moving_organizer(music_dir=music_dir)

        file_path = tmp_path / "file.mp3"
        file_path.touch()
        file_path.write_bytes(b"dataaaaaaaaaa")

        with patch("app.services.organizer.get_track_metadata") as get_track_metadata:
            trackmetadata = TrackMetaData(**trackmeta_kwargs)
            get_track_metadata.return_value = trackmetadata

            result = organize.organize(file_path=file_path) is ImportOutcome.IMPORTED

            assert result is True

            organized_dir = music_dir / expected_subdir if expected_subdir else music_dir

            assert Path(organized_dir).is_dir()
            organized_file_path = Path(organized_dir / "file.mp3")
            assert organized_file_path.is_file()

    def test_organize__move_failure__cleans_up_new_cover_art(self, tmp_path: Path) -> None:
        music_dir = Path(tmp_path / "music")
        add_cover_art = Mock(return_value=CoverArtAddResult(cover_art_id=7, was_created=True))
        release_cover_art = Mock(return_value=True)
        organize = self._create_organizing_moving_organizer(
            music_dir=music_dir,
            add_cover_art=add_cover_art,
            release_cover_art=release_cover_art,
        )

        file_path = tmp_path / "file.mp3"
        file_path.touch()
        file_path.write_bytes(b"dataaaaaaaaaa")

        with (
            patch("app.services.organizer.get_track_metadata") as get_track_metadata,
            patch("app.services.organizer.extract_cover_art_bytes", return_value=b"art"),
            patch(
                "app.services.organizer.move_file", return_value=file_ops.MoveResult(moved=False)
            ),
        ):
            get_track_metadata.return_value = TrackMetaData(
                duration=1.0,
                artist="artist",
                has_album_art=True,
            )

            result = organize.organize(file_path=file_path) is ImportOutcome.IMPORTED

        assert result is False
        add_cover_art.assert_called_once_with(b"art", 7)
        release_cover_art.assert_called_once_with(7)

    def test_organize__cover_art_over_the_size_cap__imports_as_if_it_had_no_picture(
        self, tmp_path: Path
    ) -> None:
        from app.services.metadata import CoverArtTooLarge

        music_dir = Path(tmp_path / "music")
        added = []
        add_cover_art = Mock(return_value=CoverArtAddResult(cover_art_id=7, was_created=True))
        release_cover_art = Mock(return_value=True)
        organize = self._create_organizing_moving_organizer(
            music_dir=music_dir,
            add_to_database=lambda track: added.append(track) or True,
            add_cover_art=add_cover_art,
            release_cover_art=release_cover_art,
        )
        file_path = tmp_path / "file.mp3"
        file_path.write_bytes(b"dataaaaaaaaaa")

        with (
            patch("app.services.organizer.get_track_metadata") as get_track_metadata,
            patch("app.services.organizer.extract_cover_art_bytes", side_effect=CoverArtTooLarge()),
        ):
            get_track_metadata.return_value = TrackMetaData(
                duration=1.0,
                artist="artist",
                has_album_art=True,
            )

            outcome = organize.organize(file_path=file_path)

        assert outcome is ImportOutcome.IMPORTED
        [track] = added
        assert track.metadata.cover_art_id is None
        add_cover_art.assert_not_called()
        release_cover_art.assert_not_called()

    def test_organize__database_failure__rolls_back_file_and_cover_art(
        self, tmp_path: Path
    ) -> None:
        music_dir = Path(tmp_path / "music")
        add_cover_art = Mock(return_value=CoverArtAddResult(cover_art_id=11, was_created=True))
        release_cover_art = Mock(return_value=True)
        organize = self._create_organizing_moving_organizer(
            music_dir=music_dir,
            add_to_database=lambda _: False,
            add_cover_art=add_cover_art,
            release_cover_art=release_cover_art,
        )

        file_path = tmp_path / "file.mp3"
        file_path.touch()
        file_path.write_bytes(b"dataaaaaaaaaa")

        with (
            patch("app.services.organizer.get_track_metadata") as get_track_metadata,
            patch("app.services.organizer.extract_cover_art_bytes", return_value=b"art"),
        ):
            get_track_metadata.return_value = TrackMetaData(
                duration=1.0,
                artist="artist",
                has_album_art=True,
            )

            result = organize.organize(file_path=file_path) is ImportOutcome.IMPORTED

        destination_path = music_dir / "artist" / "file.mp3"
        assert result is False
        assert file_path.exists()
        assert not destination_path.exists()
        release_cover_art.assert_called_once_with(11)

    def test_organize__cover_art_lookup_fails__imports_without_art_and_names_the_file(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        music_dir = Path(tmp_path / "music")
        added = []
        add_cover_art = Mock(side_effect=sqlite3.OperationalError("database is locked"))
        release_cover_art = Mock(return_value=True)
        organize = self._create_organizing_moving_organizer(
            music_dir=music_dir,
            add_to_database=lambda track: added.append(track) or True,
            add_cover_art=add_cover_art,
            release_cover_art=release_cover_art,
        )
        file_path = tmp_path / "file.mp3"
        file_path.write_bytes(b"dataaaaaaaaaa")

        with (
            patch("app.services.organizer.get_track_metadata") as get_track_metadata,
            patch("app.services.organizer.extract_cover_art_bytes", return_value=b"art"),
            caplog.at_level(logging.WARNING, logger="uvicorn.error"),
        ):
            get_track_metadata.return_value = TrackMetaData(
                duration=1.0,
                artist="artist",
                has_album_art=True,
            )

            outcome = organize.organize(file_path=file_path)

        assert outcome is ImportOutcome.IMPORTED
        [track] = added
        assert track.metadata.cover_art_id is None
        assert track.metadata.has_album_art is True
        warnings = [
            r.getMessage()
            for r in caplog.records
            if r.levelno == logging.WARNING and "was not stored" in r.getMessage()
        ]
        assert len(warnings) == 1
        assert warnings[0].startswith('Cover art of "file.mp3" of user ')
        assert (
            "(OperationalError); the track is imported without it and its art is read "
            "again at the next start"
        ) in warnings[0]

    @pytest.mark.parametrize(
        "error, file_name, shown_name, reason",
        [
            (
                ValueError(
                    "Invalid image bytes: cannot identify image file <_io.BytesIO object at 0x1>"
                ),
                "file.mp3",
                "file.mp3",
                "is not an image this server can read",
            ),
            (
                CoverArtTooManyPixels(
                    "Invalid image bytes: the picture has more pixels than cover art may have"
                ),
                "file.mp3",
                "file.mp3",
                "is too large",
            ),
            (
                ValueError(
                    "Invalid image bytes: cannot identify image file <_io.BytesIO object at 0x1>"
                ),
                "a\nb.mp3",
                "a\\nb.mp3",
                "is not an image this server can read",
            ),
        ],
    )
    def test_organize__cover_art_is_refused__imports_without_art_and_names_file_and_user_only(
        self,
        tmp_path: Path,
        caplog: pytest.LogCaptureFixture,
        error: Exception,
        file_name: str,
        shown_name: str,
        reason: str,
    ) -> None:
        music_dir = Path(tmp_path / "music")
        added = []
        organize = self._create_organizing_moving_organizer(
            music_dir=music_dir,
            add_to_database=lambda track: added.append(track) or True,
            add_cover_art=Mock(side_effect=error),
            release_cover_art=Mock(return_value=True),
        )
        file_path = tmp_path / file_name
        file_path.write_bytes(b"dataaaaaaaaaa")

        with (
            patch("app.services.organizer.get_track_metadata") as get_track_metadata,
            patch("app.services.organizer.extract_cover_art_bytes", return_value=b"art"),
            caplog.at_level(logging.WARNING, logger="uvicorn.error"),
        ):
            get_track_metadata.return_value = TrackMetaData(
                duration=1.0,
                artist="artist",
                has_album_art=True,
            )

            outcome = organize.organize(file_path=file_path)

        assert outcome is ImportOutcome.IMPORTED
        [track] = added
        assert track.metadata.cover_art_id is None
        warnings = [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING]
        assert len(warnings) == 1
        assert warnings[0].startswith(f'Art of "{shown_name}" of user ')
        assert warnings[0].endswith(
            f"{reason}; the track is imported without it and its art is read "
            "again at the next start"
        )
        assert "BytesIO" not in "".join(r.getMessage() for r in caplog.records)

    def test_organize__file_on_another_device_than_the_library__is_refused_before_any_work(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        music_dir = tmp_path / "music"
        music_dir.mkdir()
        file_path = tmp_path / "file.mp3"
        file_path.write_bytes(b"dataaaaaaaaaa")
        identity_calls = []
        ctx = organizer.OrganizerContext(
            music_library_dir=music_dir,
            should_organize_files=True,
            should_copy_files=False,
            add_to_database=lambda track: True,
            compute_identity=lambda path, codec: identity_calls.append(path),
            owner_id=7,
        )
        organize = organizer.Organizer(ctx)
        real_stat: Callable[..., os.stat_result] = os.stat

        class OtherDevice:  # this module's ``os``: the incoming file reports another device
            def __getattr__(self, name: str) -> object:
                return getattr(os, name)

            @staticmethod
            def stat(path: Path, *args: object, **kwargs: object) -> os.stat_result:
                result = real_stat(path, *args, **kwargs)
                if Path(path) == file_path:
                    fields = list(result)
                    fields[stat.ST_DEV] = result.st_dev + 1
                    return os.stat_result(fields)
                return result

        with (
            patch.object(organizer, "os", OtherDevice()),
            patch("app.services.organizer.get_track_metadata") as get_track_metadata,
            caplog.at_level(logging.WARNING, logger="app.services.organizer"),
        ):
            get_track_metadata.return_value = TrackMetaData(duration=1.0, artist="artist")

            outcome = organize.organize(file_path=file_path)

        assert outcome is ImportOutcome.MOVE_FAILED
        get_track_metadata.assert_not_called()
        assert identity_calls == []
        assert file_path.exists()
        assert [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING] == [
            (
                "could not move a file: the import folder and the music library are on "
                "different filesystems"
            )
        ]

    def test_organize__archive_member_on_another_device_than_the_library__names_the_unpack_folder(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.import_outcome import importing_archive_members

        music_dir = tmp_path / "music"
        music_dir.mkdir()
        file_path = tmp_path / "file.mp3"
        file_path.write_bytes(b"dataaaaaaaaaa")
        organize = organizer.Organizer(
            organizer.OrganizerContext(
                music_library_dir=music_dir,
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=lambda track: True,
                owner_id=7,
            )
        )
        real_stat: Callable[..., os.stat_result] = os.stat

        class OtherDevice:  # this module's ``os``: the incoming file reports another device
            def __getattr__(self, name: str) -> object:
                return getattr(os, name)

            @staticmethod
            def stat(path: Path, *args: object, **kwargs: object) -> os.stat_result:
                result = real_stat(path, *args, **kwargs)
                if Path(path) == file_path:
                    fields = list(result)
                    fields[stat.ST_DEV] = result.st_dev + 1
                    return os.stat_result(fields)
                return result

        token = importing_archive_members.set(True)
        try:
            with (
                patch.object(organizer, "os", OtherDevice()),
                patch("app.services.organizer.get_track_metadata") as get_track_metadata,
                caplog.at_level(logging.WARNING, logger="app.services.organizer"),
            ):
                outcome = organize.organize(file_path=file_path)
        finally:
            importing_archive_members.reset(token)

        assert outcome is ImportOutcome.MOVE_FAILED
        get_track_metadata.assert_not_called()
        assert file_path.exists()
        assert [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING] == [
            "could not move a file: MUSIC_LIBRARY_DIR/.import-unpack, where archives are unpacked,"
            " and the user's music folder are on different filesystems"
        ]

    def test_organize__database_failure_and_art_release_fails__keeps_the_database_error(
        self, tmp_path: Path
    ) -> None:
        music_dir = Path(tmp_path / "music")
        add_cover_art = Mock(return_value=CoverArtAddResult(cover_art_id=11, was_created=True))
        release_cover_art = Mock(side_effect=sqlite3.OperationalError("database is locked"))
        organize = self._create_organizing_moving_organizer(
            music_dir=music_dir,
            add_to_database=lambda _: False,
            add_cover_art=add_cover_art,
            release_cover_art=release_cover_art,
        )

        file_path = tmp_path / "file.mp3"
        file_path.write_bytes(b"dataaaaaaaaaa")

        with (
            patch("app.services.organizer.get_track_metadata") as get_track_metadata,
            patch("app.services.organizer.extract_cover_art_bytes", return_value=b"art"),
        ):
            get_track_metadata.return_value = TrackMetaData(
                duration=1.0,
                artist="artist",
                has_album_art=True,
            )

            outcome = organize.organize(file_path=file_path)

        assert outcome is ImportOutcome.DATABASE_ERROR
        assert file_path.exists()
        assert not (music_dir / "artist" / "file.mp3").exists()
        release_cover_art.assert_called_once_with(11)

    def test_organize__re_registration_failure__rolls_back_the_move(self, tmp_path: Path) -> None:
        # The art vanished before the insert (CoverArtGone) and
        # re-registering it fails too: the file must not be stranded in the library.
        from app.database.core import CoverArtGone

        music_dir = Path(tmp_path / "music")
        results = iter(
            [
                CoverArtAddResult(cover_art_id=5, was_created=False),
                sqlite3.OperationalError("database is locked"),
            ]
        )

        def add_cover_art(_: bytes, owner: int | None) -> CoverArtAddResult:
            result = next(results)
            if isinstance(result, Exception):
                raise result
            return result

        def add_to_database(_: Track) -> NoReturn:
            raise CoverArtGone(5)

        organize = self._create_organizing_moving_organizer(
            music_dir=music_dir,
            add_to_database=add_to_database,
            add_cover_art=add_cover_art,
            release_cover_art=Mock(return_value=True),
        )
        file_path = tmp_path / "file.mp3"
        file_path.write_bytes(b"dataaaaaaaaaa")

        with (
            patch("app.services.organizer.get_track_metadata") as get_track_metadata,
            patch("app.services.organizer.extract_cover_art_bytes", return_value=b"art"),
        ):
            get_track_metadata.return_value = TrackMetaData(
                duration=1.0,
                artist="artist",
                has_album_art=True,
            )
            result = organize.organize(file_path=file_path) is ImportOutcome.IMPORTED

        assert result is False
        assert file_path.read_bytes() == b"dataaaaaaaaaa"
        assert not (music_dir / "artist" / "file.mp3").exists()

    def test_organize__database_failure__does_not_remove_reused_cover_art(
        self, tmp_path: Path
    ) -> None:
        music_dir = Path(tmp_path / "music")
        release_cover_art = Mock(return_value=True)
        organize = self._create_organizing_moving_organizer(
            music_dir=music_dir,
            add_to_database=lambda _: False,
            add_cover_art=lambda _, owner: CoverArtAddResult(cover_art_id=22, was_created=False),
            release_cover_art=release_cover_art,
        )

        file_path = tmp_path / "file.mp3"
        file_path.touch()
        file_path.write_bytes(b"dataaaaaaaaaa")

        with (
            patch("app.services.organizer.get_track_metadata") as get_track_metadata,
            patch("app.services.organizer.extract_cover_art_bytes", return_value=b"art"),
        ):
            get_track_metadata.return_value = TrackMetaData(
                duration=1.0,
                artist="artist",
                has_album_art=True,
            )

            result = organize.organize(file_path=file_path) is ImportOutcome.IMPORTED

        assert result is False
        release_cover_art.assert_not_called()


# ── ingest path safety ─────────────────────────────────────────────────────

_WINDOWS_ILLEGAL = set(':*?"<>|\\/') | {chr(c) for c in range(0x20)}
_DEVICE_STEMS = (
    {"con", "prn", "aux", "nul"}
    | {f"com{i}" for i in range(1, 10)}
    | {f"lpt{i}" for i in range(1, 10)}
)


def _assert_portable(relative: Path) -> None:
    for part in relative.parts:
        assert part not in ("", ".", "..")
        assert not (set(part) & _WINDOWS_ILLEGAL), part
        assert not part.endswith((" ", ".")), part
        assert part.split(".", 1)[0].lower() not in _DEVICE_STEMS, part
        assert len(part) <= 200


def _files_under(path: Path) -> set[Path]:
    return {p for p in path.rglob("*") if p.is_file() or p.is_symlink()}


class TestOrganizeFileHostileNames:
    def _organize(
        self, tmp_path: Path, file_name: str, meta: TrackMetaData
    ) -> tuple[bool, Path, Path, list[Track]]:
        music_dir = tmp_path / "music"
        import_dir = tmp_path / "import"
        import_dir.mkdir()
        source = import_dir / file_name
        source.write_bytes(b"audio")
        added: list[Track] = []
        ctx = organizer.OrganizerContext(
            music_library_dir=music_dir,
            should_organize_files=True,
            should_copy_files=False,
            add_to_database=lambda t: added.append(t) or True,
        )
        with patch("app.services.organizer.get_track_metadata", return_value=meta):
            result = organizer.Organizer(ctx).organize(file_path=source) is ImportOutcome.IMPORTED
        return result, music_dir, source, added

    @pytest.mark.parametrize(
        "tag, folder",
        [
            ("../x", ".._x"),
            ("/abs", "_abs"),
            ("..\\x", ".._x"),
            ("a\x00b", "a_b"),
            ("a\nb", "a_b"),
            ("CON", "CON_"),
            ("Re: Stacks", "Re_ Stacks"),
        ],
        ids=["dotdot-slash", "absolute", "dotdot-backslash", "nul", "newline", "device", "colon"],
    )
    def test_hostile_artist_and_album_tags_land_inside_root_under_portable_names(
        self, tmp_path: Path, tag: str, folder: str
    ) -> None:
        meta = TrackMetaData(duration=1.0, artist=tag, album=tag)

        result, music_dir, source, added = self._organize(tmp_path, "AUX.mp3", meta)

        expected = music_dir / folder / folder / "AUX_.mp3"
        assert result is True
        assert expected.is_file()
        assert not source.exists()
        # Nothing was created anywhere except the one file in the library.
        assert _files_under(tmp_path) == {expected}
        assert set(tmp_path.iterdir()) == {music_dir, tmp_path / "import"}
        _assert_portable(expected.relative_to(music_dir))
        # The DB row points at the placed file; the tags stay raw.
        assert len(added) == 1
        assert added[0].file_path == expected
        assert added[0].metadata.artist == tag
        assert added[0].metadata.album == tag

    def test_device_file_name_with_plain_tags(self, tmp_path: Path) -> None:
        meta = TrackMetaData(duration=1.0, artist="Radiohead", album="OK Computer")

        result, music_dir, _, added = self._organize(tmp_path, "AUX.mp3", meta)

        expected = music_dir / "Radiohead" / "OK Computer" / "AUX_.mp3"
        assert result is True
        assert _files_under(music_dir) == {expected}
        assert added[0].file_path == expected

    def test_reserved_characters_in_file_name(self, tmp_path: Path) -> None:
        meta = TrackMetaData(duration=1.0, artist="A")

        result, music_dir, _, _ = self._organize(tmp_path, "Re: Stacks?.mp3", meta)

        assert result is True
        assert _files_under(music_dir) == {music_dir / "A" / "Re_ Stacks_.mp3"}

    def test_album_artist_wins_and_is_sanitized(self, tmp_path: Path) -> None:
        meta = TrackMetaData(
            duration=1.0, artist="Plain", album_artist="AC/DC", album="Back: In Black"
        )

        result, music_dir, _, _ = self._organize(tmp_path, "t.mp3", meta)

        assert result is True
        assert _files_under(music_dir) == {music_dir / "AC_DC" / "Back_ In Black" / "t.mp3"}

    def test_artist_that_cannot_be_a_folder_name_lands_at_the_root(self, tmp_path: Path) -> None:
        meta = TrackMetaData(duration=1.0, artist="..", album="Album")

        result, music_dir, _, _ = self._organize(tmp_path, "t.mp3", meta)

        assert result is True
        assert _files_under(music_dir) == {music_dir / "t.mp3"}

    def test_unusable_file_name_is_refused_and_nothing_is_created(self, tmp_path: Path) -> None:
        meta = TrackMetaData(duration=1.0, artist="A", album="B")

        result, music_dir, source, added = self._organize(tmp_path, "...", meta)

        assert result is False
        assert source.is_file()
        assert not music_dir.exists()
        assert added == []

    def test_create_destination_dir_is_gone(self) -> None:
        # The organizer and the editor share one builder.
        assert not hasattr(organizer, "create_destination_dir")


class TestOrganizeFileContainment:
    """A destination that resolves outside the library root is refused before
    anything is created."""

    def _setup(self, tmp_path: Path) -> tuple[Organizer, Path, Path, Mock, Mock]:
        music_dir = tmp_path / "music"
        music_dir.mkdir()
        outside = tmp_path / "outside"
        outside.mkdir()
        # A folder inside the library that is really a link to somewhere else.
        (music_dir / "Evil").symlink_to(outside, target_is_directory=True)
        source = tmp_path / "import" / "t.mp3"
        source.parent.mkdir()
        source.write_bytes(b"audio")
        add_to_database = Mock(return_value=True)
        add_cover_art = Mock(return_value=CoverArtAddResult(cover_art_id=3, was_created=True))
        ctx = organizer.OrganizerContext(
            music_library_dir=music_dir,
            should_organize_files=True,
            should_copy_files=False,
            add_to_database=add_to_database,
            add_cover_art=add_cover_art,
            release_cover_art=Mock(return_value=True),
        )
        return organizer.Organizer(ctx), outside, source, add_to_database, add_cover_art

    def test_escaping_destination_raises_and_leaves_nothing_outside_the_root(
        self, tmp_path: Path
    ) -> None:
        organize, outside, source, add_to_database, add_cover_art = self._setup(tmp_path)
        meta = TrackMetaData(duration=1.0, artist="Evil", album="Album", has_album_art=True)

        with (
            patch("app.services.organizer.get_track_metadata", return_value=meta),
            patch("app.services.organizer.extract_cover_art_bytes", return_value=b"art"),
            pytest.raises(PathEscapesRoot),
        ):
            organize.organize(file_path=source)

        assert list(outside.iterdir()) == []
        assert source.read_bytes() == b"audio"
        add_cover_art.assert_not_called()
        add_to_database.assert_not_called()

    def test_escaping_destination_at_artist_level_raises(self, tmp_path: Path) -> None:
        organize, outside, source, add_to_database, _ = self._setup(tmp_path)
        meta = TrackMetaData(duration=1.0, artist="Evil")

        with (
            patch("app.services.organizer.get_track_metadata", return_value=meta),
            pytest.raises(PathEscapesRoot),
        ):
            organize.organize(file_path=source)

        assert list(outside.iterdir()) == []
        assert source.is_file()
        add_to_database.assert_not_called()

    def test_root_reached_through_a_symlink_is_still_inside(self, tmp_path: Path) -> None:
        # Resolving both sides means a library root that is itself a link
        # is not mistaken for an escape.
        real_root = tmp_path / "real_music"
        real_root.mkdir()
        link_root = tmp_path / "music"
        link_root.symlink_to(real_root, target_is_directory=True)
        source = tmp_path / "t.mp3"
        source.write_bytes(b"audio")
        ctx = organizer.OrganizerContext(
            music_library_dir=link_root,
            should_organize_files=True,
            should_copy_files=False,
            add_to_database=lambda _: True,
        )
        meta = TrackMetaData(duration=1.0, artist="A")

        with patch("app.services.organizer.get_track_metadata", return_value=meta):
            assert organizer.Organizer(ctx).organize(file_path=source) is ImportOutcome.IMPORTED

        assert (real_root / "A" / "t.mp3").is_file()


class TestImportedTextIsNfc:
    """The text tags of an import are NFC-normalised once, before the
    destination is computed, so an NFD spelling ("e" + combining acute, as
    macOS tools often write) lands in the same artist row and the same folder
    as the NFC one, and the database and the folders agree."""

    NFC = "Beyoncé"
    NFD = "Beyoncé"

    def _env(self, tmp_path: Path) -> tuple[OwnedTestDatabase, Organizer]:
        from app.services.cover_art_manager import CoverArtContext, CoverArtManager
        from app.services.pipeline import make_pipeline
        from tests.database_fixtures import make_db

        db = make_db(tmp_path)
        manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
        org, _ = make_pipeline(
            db.get_user(db.owner_id),
            database=db,
            cover_art_manager=manager,
            music_library_dir=tmp_path / "music",
            workspace_root=tmp_path / "workspace",
        )
        return db, org

    def _import(
        self, org: Organizer, tmp_path: Path, name: str, meta: TrackMetaData
    ) -> ImportOutcome:
        source = tmp_path / "import" / name
        source.parent.mkdir(parents=True, exist_ok=True)
        source.write_bytes(b"audio " + name.encode())
        with (
            patch("app.services.organizer.get_track_metadata", return_value=meta),
            patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
        ):
            return org.organize(source)

    def _rows(self, db: OwnedTestDatabase, query: str) -> list[Any]:
        conn = sqlite3.connect(db.context.database_path)
        try:
            return conn.execute(query).fetchall()
        finally:
            conn.close()

    def test_an_nfd_artist_joins_the_nfc_artist_row_and_folder(self, tmp_path: Path) -> None:
        from app.services.import_outcome import ImportOutcome

        db, org = self._env(tmp_path)
        nfc = TrackMetaData(title="Halo", artist=self.NFC, album="I Am", duration=1.0)
        nfd = TrackMetaData(title="Sweet Dreams", artist=self.NFD, album="I Am", duration=1.0)

        assert self._import(org, tmp_path, "halo.mp3", nfc) is ImportOutcome.IMPORTED
        assert self._import(org, tmp_path, "dreams.mp3", nfd) is ImportOutcome.IMPORTED

        assert self._rows(db, "SELECT name FROM artists") == [(self.NFC,)]
        assert len(self._rows(db, "SELECT id FROM albums")) == 1
        folders = {t.file_path.parent for t in db.get_tracks(owner_id=db.owner_id)}
        assert folders == {org.ctx.music_library_dir / self.NFC / "I Am"}

    def test_every_text_tag_is_stored_nfc(self, tmp_path: Path) -> None:
        import unicodedata

        db, org = self._env(tmp_path)
        nfd = lambda s: unicodedata.normalize("NFD", s)  # noqa: E731
        meta = TrackMetaData(
            title=nfd("Café"),
            artist=nfd("Sigur Rós"),
            album=nfd("Ágætis byrjun"),
            album_artist=nfd("Sigur Rós"),
            genre=nfd("Post-rock é"),
            date=nfd("1999 é"),
            duration=1.0,
        )

        self._import(org, tmp_path, "cafe.mp3", meta)

        [track] = db.get_tracks(owner_id=db.owner_id)
        stored = track.metadata
        for value in (
            stored.title,
            stored.artist,
            stored.album,
            stored.album_artist,
            stored.genre,
            stored.date,
        ):
            assert value == unicodedata.normalize("NFC", value)
        assert stored.title == "Café"
        assert track.file_path.parent == org.ctx.music_library_dir / "Sigur Rós" / "Ágætis byrjun"


class TestADifferentTrackGetsANumberedName:
    """A different track whose library file name is taken is imported as
    ``"<stem> (N)<ext>"`` in the same folder, with no upper limit; the same
    audio stays DUPLICATE. A name is taken when the file exists or a track's
    path folds to it. The existing file's audio comes from the hash stored for
    its track when that is current, and is decoded only when there is none; a
    hash missing on either side compares bytes. The next number is one above
    the highest in use for that name (gaps are not reused)."""

    @pytest.fixture
    def rig(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Rig:
        return Rig(tmp_path, monkeypatch)

    def test_a_different_track_on_a_taken_name_is_imported_under_a_numbered_name(
        self, rig: Rig, caplog: pytest.LogCaptureFixture
    ) -> None:
        import logging

        from app.services.import_outcome import ImportOutcome

        first = rig.source("a", "song.flac", b"one|tags")
        second = rig.source("b", "song.flac", b"two|tags")

        assert rig.organize(first) is ImportOutcome.IMPORTED
        with caplog.at_level(logging.INFO, logger="app.services.organizer"):
            assert rig.organize(second) is ImportOutcome.IMPORTED

        assert rig.names() == ["song (2).flac", "song.flac"]
        assert (rig.folder / "song.flac").read_bytes() == b"one|tags"
        assert (rig.folder / "song (2).flac").read_bytes() == b"two|tags"
        assert rig.track_names() == ["song (2).flac", "song.flac"]
        assert not second.exists()
        lines = [r.getMessage() for r in caplog.records if r.name == "app.services.organizer"]
        assert (
            "import placed under a numbered name: a different track already uses the name" in lines
        )
        assert not any(str(rig.tmp) in line for line in lines)

    def test_the_same_audio_under_other_tags_stays_a_duplicate(
        self, rig: Rig, caplog: pytest.LogCaptureFixture
    ) -> None:
        import logging

        from app.services.import_outcome import ImportOutcome

        rig.seed_track("song.flac", b"one|old tags")
        again = rig.source("b", "song.flac", b"one|new tags, other bytes")

        with caplog.at_level(logging.INFO, logger="app.services.organizer"):
            assert rig.organize(again) is ImportOutcome.DUPLICATE

        assert rig.names() == ["song.flac"]
        assert again.read_bytes() == b"one|new tags, other bytes"
        assert rig.track_names() == ["song.flac"]
        lines = [r.getMessage() for r in caplog.records if r.name == "app.services.organizer"]
        assert "import refused: the same audio is already in the library under this name" in lines

    def test_a_case_only_clash_with_a_track_is_a_clash(self, rig: Rig) -> None:
        from app.services.import_outcome import ImportOutcome

        rig.seed_track("Song.flac", b"one|tags")
        other = rig.source("b", "song.flac", b"two|tags")

        assert rig.organize(other) is ImportOutcome.IMPORTED

        assert (rig.folder / "Song.flac").read_bytes() == b"one|tags"
        assert rig.track_names() == ["Song.flac", "song (2).flac"]

    def test_the_stored_hash_answers_and_the_existing_file_is_never_decoded(self, rig: Rig) -> None:
        from app.services.import_outcome import ImportOutcome

        rig.seed_track("song.flac", b"one|tags")
        other = rig.source("b", "song.flac", b"two|tags")

        assert rig.organize(other) is ImportOutcome.IMPORTED

        assert rig.decoded == [other]

    def test_sparse_high_numbered_clashes_need_no_decode_and_no_upper_limit(self, rig: Rig) -> None:
        from app.services.import_outcome import ImportOutcome

        rig.seed_track("song.flac", b"x1|t")
        for n in [*range(2, 20), 150]:
            rig.seed_track(f"song ({n}).flac", f"x{n}|t".encode())
        # More taken names than rounds of choosing one: the next name is computed.
        assert len(rig.names()) > rig.organizer.ctx.name_attempts
        new = rig.source("b", "song.flac", b"brand new|t")

        assert rig.organize(new) is ImportOutcome.IMPORTED

        assert (rig.folder / "song (151).flac").read_bytes() == b"brand new|t"
        assert rig.decoded == [new]

    def test_the_same_audio_as_one_numbered_copy_is_a_duplicate(self, rig: Rig) -> None:
        from app.services.import_outcome import ImportOutcome

        rig.seed_track("song.flac", b"x1|t")
        for n in [*range(2, 20), 150]:
            rig.seed_track(f"song ({n}).flac", f"x{n}|t".encode())
        same = rig.source("b", "song.flac", b"x150|retagged")

        assert rig.organize(same) is ImportOutcome.DUPLICATE

        assert len(rig.names()) == 20
        assert rig.decoded == [same]

    def test_a_gap_in_the_numbers_is_not_reused(self, rig: Rig) -> None:
        from app.services.import_outcome import ImportOutcome

        rig.seed_track("song.flac", b"one|t")
        rig.seed_track("song (3).flac", b"three|t")
        new = rig.source("b", "song.flac", b"four|t")

        assert rig.organize(new) is ImportOutcome.IMPORTED

        assert rig.names() == ["song (3).flac", "song (4).flac", "song.flac"]

    def test_an_untracked_file_without_a_stored_hash_is_decoded_once(self, rig: Rig) -> None:
        from app.services.import_outcome import ImportOutcome

        rig.folder.mkdir(parents=True)
        (rig.folder / "song.flac").write_bytes(b"one|untracked")
        same = rig.source("b", "song.flac", b"one|tags")

        assert rig.organize(same) is ImportOutcome.DUPLICATE

        assert sorted(p.name for p in rig.decoded) == ["song.flac", "song.flac"]
        assert (rig.folder / "song.flac").read_bytes() == b"one|untracked"

    @pytest.mark.parametrize(
        "content,outcome",
        [
            (b"unavailable|same bytes", "already_in"),
            (b"unavailable|other bytes", "imported"),
        ],
    )
    def test_without_hashes_the_bytes_decide(self, rig: Rig, content: bytes, outcome: str) -> None:
        from app.services.import_outcome import ImportOutcome

        rig.seed_track("song.flac", b"unavailable|same bytes", stored=False)
        incoming = rig.source("b", "song.flac", content)

        assert rig.organize(incoming) is ImportOutcome(outcome)

        assert (rig.folder / "song.flac").read_bytes() == b"unavailable|same bytes"

    def test_a_numbered_name_fits_the_byte_cap(self, rig: Rig) -> None:
        from app.services.import_outcome import ImportOutcome
        from app.services.path_sanitize import sanitize_file_name

        long_name = sanitize_file_name("曲" * 90 + ".flac")  # cut to 200 bytes
        rig.seed_track(long_name, b"one|t")
        other = rig.source("b", long_name, b"two|t")

        assert rig.organize(other) is ImportOutcome.IMPORTED

        [numbered] = [n for n in rig.names() if n != long_name]
        assert numbered.endswith(" (2).flac")
        assert len(numbered.encode("utf-8")) <= 200
        assert (rig.folder / long_name).read_bytes() == b"one|t"

    def test_two_concurrent_imports_of_one_name_end_as_two_tracks(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Both choose the free name; the folder lock lets one move win, the
        other's move is refused and it chooses again: never a replaced file."""
        import threading

        from app.services.import_outcome import ImportOutcome

        a = rig.source("a", "song.flac", b"one|t")
        b = rig.source("b", "song.flac", b"two|t")
        barrier = threading.Barrier(2, timeout=10)
        real_move = organizer.move_file
        first_call = threading.local()

        def move_after_both_chose(file_path: Path, destination_path: Path) -> MoveResult:
            if not getattr(first_call, "done", False):
                first_call.done = True
                barrier.wait()
            return real_move(file_path=file_path, destination_path=destination_path)

        monkeypatch.setattr(organizer, "move_file", move_after_both_chose)
        # The rig's per-call patches are not thread-safe: patch once, here.
        from tests.name_clash_rig import META

        monkeypatch.setattr(organizer, "get_track_metadata", lambda file_path: META)
        monkeypatch.setattr(organizer, "extract_cover_art_bytes", lambda path: None)
        outcomes = {}

        def run(path: Path) -> None:
            outcomes[path.parent.name] = rig.organizer.organize(path)

        threads = [threading.Thread(target=run, args=(p,)) for p in (a, b)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=20)

        assert outcomes == {"a": ImportOutcome.IMPORTED, "b": ImportOutcome.IMPORTED}
        assert rig.names() == ["song (2).flac", "song.flac"]
        assert sorted((rig.folder / n).read_bytes() for n in rig.names()) == [b"one|t", b"two|t"]
        assert rig.track_names() == ["song (2).flac", "song.flac"]


class TestNamesNeverReplaceAFile:
    """The guards the numbered-name rule relies on."""

    def test_moves_into_folders_differing_only_in_case_share_one_lock(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, watched_locks: _WatchedLocks
    ) -> None:
        """On a case-insensitive disk "ABBA/Gold" and "Abba/Gold" are one folder:
        two moves into them must not both pass the exists check before either
        replaces (the second would overwrite the first). Thread A is held inside
        its move (just before the rename); B's move must wait for A's lock."""
        import pathlib

        src_a, src_b = tmp_path / "a.flac", tmp_path / "b.flac"
        src_a.write_bytes(b"A")
        src_b.write_bytes(b"B")
        dest_a = tmp_path / "music" / "ABBA" / "Gold" / "song.flac"
        dest_b = tmp_path / "music" / "Abba" / "Gold" / "song.flac"
        inside, go = threading.Event(), threading.Event()
        real_replace = pathlib.Path.replace

        def held_replace(self: Path, target: str | os.PathLike[str]) -> Path:
            if Path(self) == src_a:
                inside.set()
                assert go.wait(10)
            return real_replace(self, target)

        monkeypatch.setattr(pathlib.Path, "replace", held_replace)
        results = {}
        ta = threading.Thread(target=lambda: results.update(a=organizer.move_file(src_a, dest_a)))
        tb = _contender(watched_locks, lambda: results.update(b=organizer.move_file(src_b, dest_b)))
        try:
            ta.start()
            assert inside.wait(10)
            tb.start()
            assert watched_locks.tried.wait(10)
            blocked = watched_locks.contended is True
        finally:
            go.set()
            ta.join(timeout=10)
            tb.join(timeout=10)

        assert blocked, "a move into a case-variant folder did not wait for the folder lock"
        [(_, lock_a)] = [(t, lock) for t, lock in watched_locks.entered if t is ta]
        [(_, lock_b)] = [(t, lock) for t, lock in watched_locks.entered if t is tb]
        assert lock_a is lock_b
        # Nothing lost: every byte string is still somewhere.
        contents = sorted(p.read_bytes() for p in tmp_path.rglob("*.flac"))
        assert contents == [b"A", b"B"]

    def test_a_dangling_symlink_at_the_destination_is_never_replaced(self, tmp_path: Path) -> None:
        src = tmp_path / "a.flac"
        src.write_bytes(b"A")
        dest = tmp_path / "music" / "song.flac"
        dest.parent.mkdir(parents=True)
        dest.symlink_to(tmp_path / "nowhere")

        assert organizer.move_file(src, dest) == file_ops.MoveResult(moved=False)

        assert dest.is_symlink() and src.read_bytes() == b"A"

    def _organizer(self, tmp_path: Path, **ctx: Unpack[_CtxOptions]) -> tuple[Organizer, list[int]]:
        released: list[int] = []
        org = organizer.Organizer(
            organizer.OrganizerContext(
                music_library_dir=tmp_path / "music",
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=lambda track: True,
                add_cover_art=lambda image, owner: CoverArtAddResult(
                    cover_art_id=5, was_created=True
                ),
                release_cover_art=lambda art_id: released.append(art_id) or True,
                **ctx,
            )
        )
        return org, released

    def _organize(self, org: Organizer, source: Path) -> ImportOutcome:
        meta = TrackMetaData(
            title="Song",
            artist="Artist",
            album="Album",
            codec="flac",
            duration=1.0,
            has_album_art=True,
        )
        with (
            patch("app.services.organizer.get_track_metadata", return_value=meta),
            patch("app.services.organizer.extract_cover_art_bytes", return_value=b"art"),
        ):
            return org.organize(source)

    def _source(self, tmp_path: Path, content: bytes = b"one|t") -> Path:
        source = tmp_path / "import" / "song.flac"
        source.parent.mkdir(parents=True, exist_ok=True)
        source.write_bytes(content)
        return source

    def test_a_database_error_reading_the_folder_releases_new_art(self, tmp_path: Path) -> None:
        from app.services.import_outcome import ImportOutcome

        def broken(folder: Path) -> NoReturn:
            raise sqlite3.OperationalError("database is locked")

        org, released = self._organizer(tmp_path, folder_tracks=broken)
        source = self._source(tmp_path)

        assert self._organize(org, source) is ImportOutcome.DATABASE_ERROR

        assert released == [5]
        assert source.exists()

    def test_a_duplicate_releases_the_art_it_created(self, tmp_path: Path) -> None:
        from app.services.import_outcome import ImportOutcome

        org, released = self._organizer(tmp_path)
        source = self._source(tmp_path)
        taken = tmp_path / "music" / "Artist" / "Album" / "song.flac"
        taken.parent.mkdir(parents=True)
        taken.write_bytes(b"one|t")  # same bytes, no hashes, no track row

        assert self._organize(org, source) is ImportOutcome.DUPLICATE

        assert released == [5]

    def test_a_source_gone_during_a_race_ends_at_once(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        from app.services.import_outcome import ImportOutcome

        org, released = self._organizer(tmp_path)
        source = self._source(tmp_path)
        calls = []

        def taken_and_source_gone(file_path: Path, destination_path: Path) -> MoveResult:
            calls.append(destination_path)
            destination_path.parent.mkdir(parents=True, exist_ok=True)
            destination_path.write_bytes(b"racer")
            Path(file_path).unlink(missing_ok=True)
            return file_ops.MoveResult(moved=False)

        monkeypatch.setattr(organizer, "move_file", taken_and_source_gone)

        assert self._organize(org, source) is ImportOutcome.MOVE_FAILED

        assert len(calls) == 1 and released == [5]

    def _placing_seen_by_rollback(self, monkeypatch: pytest.MonkeyPatch) -> list[bool]:
        seen = []
        real_rollback = organizer.rollback_move

        def recording(
            destination_path: Path, original_path: Path, source: OpenedSource | None = None
        ) -> bool:
            seen.append(organizer._is_being_placed(destination_path))
            return real_rollback(
                destination_path=destination_path, original_path=original_path, source=source
            )

        monkeypatch.setattr(organizer, "rollback_move", recording)
        return seen

    def test_a_refused_row_is_taken_back_while_its_name_is_still_being_placed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        from app.services.import_outcome import ImportOutcome

        org, _ = self._organizer(tmp_path)
        org = organizer.Organizer(dataclasses.replace(org.ctx, add_to_database=lambda track: False))
        seen = self._placing_seen_by_rollback(monkeypatch)
        destination = tmp_path / "music" / "Artist" / "Album" / "song.flac"

        assert self._organize(org, self._source(tmp_path)) is ImportOutcome.DATABASE_ERROR

        assert seen == [True]
        assert not organizer._is_being_placed(destination)

    def test_a_taken_path_is_taken_back_while_its_name_is_still_being_placed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        from app.database.core import TrackPathTaken
        from app.services.import_outcome import ImportOutcome

        refused = []

        def taken_once(track: Track) -> bool:
            if not refused:
                refused.append(track)
                raise TrackPathTaken()
            return True

        org, _ = self._organizer(tmp_path)
        org = organizer.Organizer(dataclasses.replace(org.ctx, add_to_database=taken_once))
        seen = self._placing_seen_by_rollback(monkeypatch)
        destination = tmp_path / "music" / "Artist" / "Album" / "song.flac"

        assert self._organize(org, self._source(tmp_path)) is ImportOutcome.IMPORTED

        assert seen == [True]
        assert not organizer._is_being_placed(destination)

    def test_rounds_of_refused_moves_end_as_move_failed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        from app.services.import_outcome import ImportOutcome

        org, released = self._organizer(tmp_path)
        source = self._source(tmp_path)
        calls = []

        def always_taken(file_path: Path, destination_path: Path) -> MoveResult:
            calls.append(destination_path.name)
            destination_path.parent.mkdir(parents=True, exist_ok=True)
            destination_path.write_bytes(f"racer {len(calls)}".encode())
            return file_ops.MoveResult(moved=False)

        monkeypatch.setattr(organizer, "move_file", always_taken)

        assert self._organize(org, source) is ImportOutcome.MOVE_FAILED

        assert len(calls) == org.ctx.name_attempts == 16
        assert calls[:3] == ["song.flac", "song (2).flac", "song (3).flac"]
        assert source.read_bytes() == b"one|t" and released == [5]


class TestCaseVariantRowsAreEachCompared:
    def test_two_tracks_whose_names_differ_only_in_case_are_both_compared(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """On a case-sensitive disk "Song.flac" and
        "song.flac" can both be tracks; the incoming file must be compared with
        each, or the same audio is imported twice."""
        from app.models import Track
        from app.services.import_outcome import ImportOutcome
        from tests.name_clash_rig import META, Rig, identity_of
        from tests.track_paths import allow_two_tracks_on_one_path

        rig = Rig(tmp_path, monkeypatch)
        rig.seed_track("Song.flac", b"one|t")
        # Its case twin: only the row (a case-insensitive disk cannot hold both files),
        # and only without the unique index, which refuses the twin on any disk.
        allow_two_tracks_on_one_path(rig.db)
        assert rig.db.add_track(
            Track(
                file_path=rig.folder / "song.flac", metadata=META, audio_identity=identity_of("two")
            )
        )
        incoming = rig.source("b", "song.flac", b"two|retagged")

        assert rig.organize(incoming) is ImportOutcome.DUPLICATE


class TestTheSameBytesCountAsInOnlyForALiveTrack:
    """A library file with the very same bytes counts as already in only when a
    live track stands behind it. A file with no row or a track being deleted is
    a duplicate: an archive is then set aside, never deleted, so the person's
    copy is not lost. One exception: an archive member that meets the file an
    interrupted import of its own left under the name (a kill between the move
    and the row's commit: the very same bytes, no row, no journal and no import
    of this process placing it) makes that file its track, so the archive can
    be deleted once every song is in."""

    @pytest.fixture
    def rig(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Rig:
        return Rig(tmp_path, monkeypatch)

    def test_a_file_with_no_track_row_is_a_duplicate(self, rig: Rig) -> None:
        rig.folder.mkdir(parents=True)
        (rig.folder / "song.flac").write_bytes(b"one|t")
        incoming = rig.source("b", "song.flac", b"one|t")

        assert rig.organize(incoming) is ImportOutcome.DUPLICATE
        assert incoming.read_bytes() == b"one|t"
        assert rig.track_names() == []

    def test_a_track_being_deleted_is_a_duplicate(self, rig: Rig) -> None:
        from tests.pending_deletion import mark_pending_deletion

        rig.seed_track("song.flac", b"one|t")
        [track] = rig.db.get_tracks(owner_id=rig.db.owner_id)
        mark_pending_deletion(rig.tmp / "db.sqlite", track.uuid_id)
        incoming = rig.source("b", "song.flac", b"one|t")

        assert rig.organize(incoming) is ImportOutcome.DUPLICATE
        assert incoming.read_bytes() == b"one|t"

    def test_a_live_track_is_already_in(self, rig: Rig) -> None:
        rig.seed_track("song.flac", b"one|t")
        incoming = rig.source("b", "song.flac", b"one|t")

        assert rig.organize(incoming) is ImportOutcome.ALREADY_IN

    def _ingest_archive(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch, content: bytes = b"one|tags"
    ) -> tuple[Path, Path]:
        """Import a zip holding ``a.flac`` (``content``) from an import folder;
        returns the archive's path and the folder it is set aside in."""
        import zipfile

        from app.services import ingestion
        from tests.name_clash_rig import META

        monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)
        folder = rig.tmp / "import-folder"
        folder.mkdir()
        archive = folder / "a.zip"
        with zipfile.ZipFile(archive, "w") as z:
            z.writestr("a.flac", content)
        imported_dir = folder / ".imported"

        with (
            patch("app.services.organizer.get_track_metadata", return_value=META),
            patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
        ):
            rig.ingestor.ingest(archive, imported_dir=imported_dir)
        return archive, imported_dir

    def _leftover(self, rig: Rig, content: bytes = b"one|tags") -> Path:
        rig.folder.mkdir(parents=True, exist_ok=True)
        leftover = rig.folder / "a.flac"
        leftover.write_bytes(content)
        return leftover

    def _set_aside_with_no_track(self, rig: Rig, archive: Path, imported_dir: Path) -> None:
        assert not archive.exists()
        assert (imported_dir / "a.zip").exists()
        assert rig.track_names() == []

    def test_an_archive_whose_member_meets_its_own_leftover_makes_it_a_track(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        leftover = self._leftover(rig)

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        assert not archive.exists() and not (imported_dir / "a.zip").exists()
        assert rig.names() == ["a.flac"] and rig.track_names() == ["a.flac"]
        assert leftover.read_bytes() == b"one|tags"
        [track] = rig.db.get_tracks(owner_id=rig.db.owner_id)
        assert must(rig.db.get_track_file(track.uuid_id, owner_id=rig.db.owner_id)).size == 8

    def test_a_leftover_with_other_bytes_sets_the_archive_aside(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        leftover = self._leftover(rig, b"one|other tags")

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        self._set_aside_with_no_track(rig, archive, imported_dir)
        assert leftover.read_bytes() == b"one|other tags"

    def test_a_leftover_an_edit_journal_names_is_not_made_a_track(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        leftover = self._leftover(rig)
        rig.db.insert_journal_entry(
            "relocate", "some-uuid", new_path=str(leftover), owner_id=rig.db.owner_id
        )

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        self._set_aside_with_no_track(rig, archive, imported_dir)
        assert leftover.read_bytes() == b"one|tags"

    def test_a_leftover_an_upload_commit_names_is_not_made_a_track(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        leftover = self._leftover(rig)
        asked = []
        monkeypatch.setattr(
            rig.db, "library_path_claimed", lambda path, *, owner_id: asked.append(path) or True
        )

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        self._set_aside_with_no_track(rig, archive, imported_dir)
        assert asked == [str(leftover)]

    def test_a_name_this_process_is_placing_is_not_made_a_track(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        leftover = self._leftover(rig)

        with organizer._being_placed(leftover):
            archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        self._set_aside_with_no_track(rig, archive, imported_dir)

    def test_a_hard_linked_leftover_is_not_made_a_track(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        leftover = self._leftover(rig)
        os.link(leftover, rig.tmp / "elsewhere.flac")

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        self._set_aside_with_no_track(rig, archive, imported_dir)

    @pytest.mark.parametrize("in_library", [False, True])
    def test_a_symbolic_link_at_the_name_is_not_made_a_track(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch, in_library: bool
    ) -> None:
        # The link leads outside the library, or elsewhere in it.
        outside = rig.root / "Other" / "a.flac" if in_library else rig.tmp / "outside.flac"
        outside.parent.mkdir(parents=True, exist_ok=True)
        outside.write_bytes(b"one|tags")
        rig.folder.mkdir(parents=True)
        link = rig.folder / "a.flac"
        link.symlink_to(outside)

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        self._set_aside_with_no_track(rig, archive, imported_dir)
        assert link.is_symlink() and os.readlink(link) == str(outside)
        assert outside.read_bytes() == b"one|tags"

    def test_a_live_track_of_the_same_audio_in_the_family_wins(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        self._leftover(rig)
        rig.seed_track("a (2).flac", b"one|tags")

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        assert not archive.exists() and not (imported_dir / "a.zip").exists()
        assert rig.track_names() == ["a (2).flac"]

    def test_a_row_that_lands_first_makes_the_member_already_in(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        from app.models import Track
        from tests.name_clash_rig import META, identity_of

        leftover = self._leftover(rig)
        real_add: Callable[..., bool] = rig.db.add_track
        competed = []

        def competing_first(track: Track, *args: object, **kwargs: object) -> bool:
            if not competed:
                competed.append(track)
                assert real_add(
                    Track(file_path=leftover, metadata=META, audio_identity=identity_of("one")),
                    owner_id=rig.db.owner_id,
                )
            return real_add(track, *args, **kwargs)

        monkeypatch.setattr(rig.db, "add_track", competing_first)

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        assert len(competed) == 1
        assert not archive.exists() and not (imported_dir / "a.zip").exists()
        assert rig.track_names() == ["a.flac"]

    def test_a_row_that_keeps_refusing_the_leftover_makes_the_member_a_duplicate_once(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        # A row of another spelling (letter case, Unicode form) that the folder's
        # rows do not show for this name: the unique folded-path index refuses
        # every write for the leftover's path.
        from app.database.core import TrackPathTaken

        leftover = self._leftover(rig)
        real_add: Callable[..., bool] = rig.db.add_track
        refused = []

        def refusing(track: Track, *args: object, **kwargs: object) -> bool:
            if Path(track.file_path) == leftover:
                refused.append(track)
                raise TrackPathTaken()
            return real_add(track, *args, **kwargs)

        monkeypatch.setattr(rig.db, "add_track", refusing)

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        self._set_aside_with_no_track(rig, archive, imported_dir)
        assert leftover.read_bytes() == b"one|tags"
        assert len(refused) == 1

    def test_the_leftovers_own_bytes_reach_the_disk_before_its_row(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        leftover = self._leftover(rig)
        calls = []
        real_flush = organizer.flush_move
        monkeypatch.setattr(
            organizer, "fsync_file", lambda path: calls.append(("fsync_file", Path(path)))
        )
        monkeypatch.setattr(
            organizer,
            "flush_move",
            lambda *args, **kwargs: (
                calls.append(("flush_move", Path(args[0]))) or real_flush(*args, **kwargs)
            ),
        )

        _archive, _imported_dir = self._ingest_archive(rig, monkeypatch)

        assert rig.track_names() == ["a.flac"]
        assert calls[:2] == [("fsync_file", leftover), ("flush_move", leftover)]

    def test_a_leftover_whose_bytes_cannot_be_flushed_is_not_made_a_track(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        leftover = self._leftover(rig)

        def failing(path: Path) -> NoReturn:
            raise OSError("the disk refused the flush")

        monkeypatch.setattr(organizer, "fsync_file", failing)

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        self._set_aside_with_no_track(rig, archive, imported_dir)
        assert leftover.read_bytes() == b"one|tags"

    def test_two_row_less_files_with_the_members_bytes_are_a_duplicate(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        leftover = self._leftover(rig)
        second = rig.folder / "a (2).flac"
        second.write_bytes(b"one|tags")

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        self._set_aside_with_no_track(rig, archive, imported_dir)
        assert leftover.read_bytes() == b"one|tags" and second.read_bytes() == b"one|tags"
        assert rig.names() == ["a (2).flac", "a.flac"]

    def test_a_leftover_beside_audio_that_cannot_be_read_now_defers_the_member(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        leftover = self._leftover(rig)
        unreadable = rig.folder / "a (2).flac"
        unreadable.write_bytes(b"two|untracked")
        rig.failures[unreadable] = "tool_missing"

        archive, imported_dir = self._ingest_archive(rig, monkeypatch)

        assert archive.exists() and not (imported_dir / "a.zip").exists()
        assert rig.track_names() == []
        assert leftover.read_bytes() == b"one|tags"
        assert rig.names() == ["a (2).flac", "a.flac"]


class TestAHashFailureOnATakenNameIsRetried:
    """When the audio of the file already under a taken name cannot be read
    now (the decoder cannot run, a time-out, a kill, an unexpected error, an
    I/O error), the import is an environmental failure retried later: nothing
    is placed, no numbered name is taken, the source stays. Only a file the
    identity code classes as unreadable for good
    (identity_reasons.is_content_failure, an unsupported codec, ffprobe
    refusing it) still lets the bytes decide."""

    OUTSIDE: ClassVar = ["tool_missing", "timeout", "killed", "internal_error", None]

    @pytest.fixture
    def rig(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Rig:
        return Rig(tmp_path, monkeypatch)

    def _untracked(self, rig: Rig, name: str, content: bytes) -> Path:
        rig.folder.mkdir(parents=True, exist_ok=True)
        path = rig.folder / name
        path.write_bytes(content)
        return path

    @pytest.mark.parametrize("reason", OUTSIDE)
    def test_an_outside_failure_is_retried_later_and_nothing_is_placed(
        self, rig: Rig, reason: str | None
    ) -> None:
        from app.services.import_outcome import ImportOutcome

        existing = self._untracked(rig, "song.flac", b"one|untracked")
        rig.failures[existing] = reason
        incoming = rig.source("b", "song.flac", b"two|t")

        outcome = rig.organize(incoming)

        assert outcome is ImportOutcome.TOOL_UNAVAILABLE and not outcome.belongs_to_file
        assert rig.names() == ["song.flac"]
        assert incoming.read_bytes() == b"two|t"
        assert rig.track_names() == []

    def test_a_compute_that_raises_is_retried_later(self, rig: Rig) -> None:
        from app.services.import_outcome import ImportOutcome

        existing = self._untracked(rig, "song.flac", b"one|untracked")
        rig.failures[existing] = RuntimeError("boom")
        incoming = rig.source("b", "song.flac", b"one|retagged")

        assert rig.organize(incoming) is ImportOutcome.TOOL_UNAVAILABLE
        assert rig.names() == ["song.flac"] and incoming.exists()

    def test_a_probe_that_cannot_run_now_is_retried_later(self, rig: Rig) -> None:
        from app.services.import_outcome import ImportOutcome
        from app.services.metadata import ProbeUnavailable
        from tests.name_clash_rig import META

        existing = self._untracked(rig, "song.flac", b"one|untracked")
        incoming = rig.source("b", "song.flac", b"one|retagged")

        def probe(file_path: Path) -> TrackMetaData:
            if Path(file_path) == existing:
                raise ProbeUnavailable("ffprobe timed out")
            return META

        with (
            patch("app.services.organizer.get_track_metadata", side_effect=probe),
            patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
        ):
            assert rig.organizer.organize(incoming) is ImportOutcome.TOOL_UNAVAILABLE

        assert rig.names() == ["song.flac"] and incoming.exists()

    @pytest.mark.requires_chmod_denial
    def test_a_file_that_cannot_be_read_now_is_retried_later(self, rig: Rig) -> None:
        """No hash on either side, and the library file cannot be opened now:
        the bytes cannot answer, so the import waits."""
        from app.services.import_outcome import ImportOutcome

        existing = self._untracked(rig, "song.flac", b"unavailable|x")
        incoming = rig.source("b", "song.flac", b"unavailable|y")
        existing.chmod(0)
        try:
            assert rig.organize(incoming) is ImportOutcome.TOOL_UNAVAILABLE
        finally:
            existing.chmod(0o644)

        assert rig.names() == ["song.flac"] and incoming.exists()

    @pytest.mark.parametrize("audio,expected", [("one", "duplicate"), ("two", "imported")])
    def test_the_retry_decides_once_the_cause_is_gone(
        self, rig: Rig, audio: str, expected: str
    ) -> None:
        from app.services.import_outcome import ImportOutcome

        existing = self._untracked(rig, "song.flac", b"one|untracked")
        rig.failures[existing] = "timeout"
        incoming = rig.source("b", "song.flac", f"{audio}|retagged".encode())
        assert rig.organize(incoming) is ImportOutcome.TOOL_UNAVAILABLE

        del rig.failures[existing]  # the decoder answers again
        outcome = rig.organize(incoming)

        assert outcome is ImportOutcome(expected)
        if expected == "duplicate":
            assert rig.names() == ["song.flac"] and incoming.exists()
        else:
            assert rig.names() == ["song (2).flac", "song.flac"] and not incoming.exists()

    @pytest.mark.parametrize("reason", ["decode_error", "probe_error", "output_error"])
    def test_a_file_unreadable_for_good_lets_the_bytes_decide(self, rig: Rig, reason: str) -> None:
        from app.services.import_outcome import ImportOutcome

        existing = self._untracked(rig, "song.flac", b"one|damaged")
        rig.failures[existing] = reason
        incoming = rig.source("b", "song.flac", b"one|other bytes")

        assert rig.organize(incoming) is ImportOutcome.IMPORTED

        assert rig.names() == ["song (2).flac", "song.flac"]

    def test_a_library_file_ffprobe_refuses_lets_the_bytes_decide(self, rig: Rig) -> None:
        from app.services.import_outcome import ImportOutcome
        from tests.name_clash_rig import META

        existing = self._untracked(rig, "song.flac", b"one|not audio any more")
        incoming = rig.source("b", "song.flac", b"one|tags")

        with (
            patch(
                "app.services.organizer.get_track_metadata",
                side_effect=lambda file_path: None if Path(file_path) == existing else META,
            ),
            patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
        ):
            assert rig.organizer.organize(incoming) is ImportOutcome.IMPORTED

        assert rig.names() == ["song (2).flac", "song.flac"]

    def test_a_track_whose_file_is_gone_does_not_block_the_name_for_ever(self, rig: Rig) -> None:
        from app.models import Track
        from app.services.import_outcome import ImportOutcome
        from tests.name_clash_rig import META

        assert rig.db.add_track(Track(file_path=rig.folder / "song.flac", metadata=META))
        incoming = rig.source("b", "song.flac", b"two|t")

        assert rig.organize(incoming) is ImportOutcome.IMPORTED

        assert rig.names() == ["song (2).flac"]

    def test_art_created_for_a_deferred_import_is_released(self, tmp_path: Path) -> None:
        from app.services.audio_identity import AudioIdentity, ExactUnavailable
        from app.services.import_outcome import ImportOutcome
        from tests.name_clash_rig import identity_of

        released = []
        taken = tmp_path / "music" / "Artist" / "Album" / "song.flac"
        taken.parent.mkdir(parents=True)
        taken.write_bytes(b"one|untracked")

        def compute(path: Path, codec: str | None) -> AudioIdentity:
            if Path(path) == taken:
                return AudioIdentity(
                    exact=ExactUnavailable("failed", "timeout"), tool_versions=None, computed_at=1
                )
            return identity_of("two")

        org = organizer.Organizer(
            organizer.OrganizerContext(
                music_library_dir=tmp_path / "music",
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=lambda track: True,
                add_cover_art=lambda image, owner: CoverArtAddResult(
                    cover_art_id=5, was_created=True
                ),
                release_cover_art=lambda art_id: released.append(art_id) or True,
                compute_identity=compute,
            )
        )
        source = tmp_path / "import" / "song.flac"
        source.parent.mkdir(parents=True)
        source.write_bytes(b"two|t")
        meta = TrackMetaData(
            title="Song",
            artist="Artist",
            album="Album",
            codec="flac",
            duration=1.0,
            has_album_art=True,
        )

        with (
            patch("app.services.organizer.get_track_metadata", return_value=meta),
            patch("app.services.organizer.extract_cover_art_bytes", return_value=b"art"),
        ):
            assert org.organize(source) is ImportOutcome.TOOL_UNAVAILABLE

        assert released == [5] and source.exists()
        assert sorted(p.name for p in taken.parent.iterdir()) == ["song.flac"]

    def test_a_stop_during_the_existing_files_decode_is_stopped(self, tmp_path: Path) -> None:
        from app.services.import_outcome import ImportOutcome
        from tests.name_clash_rig import identity_of

        taken = tmp_path / "music" / "Artist" / "Album" / "song.flac"
        taken.parent.mkdir(parents=True)
        taken.write_bytes(b"one|untracked")
        asked = []

        def stopping() -> bool:
            asked.append(1)
            return len(asked) > 1  # the incoming hash runs; the stop comes before the second

        org = organizer.Organizer(
            organizer.OrganizerContext(
                music_library_dir=tmp_path / "music",
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=lambda track: True,
                compute_identity=lambda path, codec: identity_of("two"),
                should_stop=stopping,
            )
        )
        source = tmp_path / "import" / "song.flac"
        source.parent.mkdir(parents=True)
        source.write_bytes(b"two|t")
        meta = TrackMetaData(
            title="Song", artist="Artist", album="Album", codec="flac", duration=1.0
        )

        with patch("app.services.organizer.get_track_metadata", return_value=meta):
            assert org.organize(source) is ImportOutcome.STOPPED

        assert source.exists()
        assert sorted(p.name for p in taken.parent.iterdir()) == ["song.flac"]


class TestAHashFailureOnATakenNameReviewR1:
    """A taken name whose file cannot be read now: retried, not numbered."""

    @pytest.fixture
    def rig(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Rig:
        return Rig(tmp_path, monkeypatch)

    def _untracked(self, rig: Rig, name: str, content: bytes) -> Path:
        rig.folder.mkdir(parents=True, exist_ok=True)
        path = rig.folder / name
        path.write_bytes(content)
        return path

    @pytest.mark.requires_chmod_denial
    def test_a_library_file_that_cannot_be_opened_now_is_retried_not_numbered(
        self, rig: Rig
    ) -> None:
        """ffprobe answers a file it cannot open (EACCES, EIO) with the same exit
        as a refusal, so "no metadata" alone is not proof the file is unreadable
        for good: a file that cannot be opened now waits."""
        from app.services.import_outcome import ImportOutcome
        from tests.name_clash_rig import META

        existing = self._untracked(rig, "song.flac", b"one|untracked, other size")
        incoming = rig.source("b", "song.flac", b"one|tags")
        existing.chmod(0)
        try:
            with (
                patch(
                    "app.services.organizer.get_track_metadata",
                    side_effect=lambda file_path: None if Path(file_path) == existing else META,
                ),
                patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
            ):
                outcome = rig.organizer.organize(incoming)
        finally:
            existing.chmod(0o644)

        assert outcome is ImportOutcome.TOOL_UNAVAILABLE
        assert rig.names() == ["song.flac"] and incoming.exists()

    def test_a_certain_duplicate_answers_even_when_another_copy_cannot_be_read_now(
        self, rig: Rig
    ) -> None:
        from app.services.import_outcome import ImportOutcome

        unreadable = self._untracked(rig, "song.flac", b"x|untracked")
        rig.failures[unreadable] = "timeout"
        rig.seed_track("song (2).flac", b"one|t")
        incoming = rig.source("b", "song.flac", b"one|retagged")

        assert rig.organize(incoming) is ImportOutcome.DUPLICATE

    @pytest.mark.parametrize("failure", [("unsupported", None), "master_missing"])
    def test_an_unsupported_or_missing_master_lets_the_bytes_decide(
        self, rig: Rig, failure: tuple[str, None] | str
    ) -> None:
        from app.services.import_outcome import ImportOutcome

        existing = self._untracked(rig, "song.flac", b"one|untracked")
        rig.failures[existing] = failure
        incoming = rig.source("b", "song.flac", b"one|other bytes")

        assert rig.organize(incoming) is ImportOutcome.IMPORTED

        assert rig.names() == ["song (2).flac", "song.flac"]

    def test_a_probe_killed_by_the_shutdown_reads_as_stopped(self, tmp_path: Path) -> None:
        from app.services.import_outcome import ImportOutcome
        from app.services.metadata import ProbeUnavailable
        from tests.name_clash_rig import identity_of

        taken = tmp_path / "music" / "Artist" / "Album" / "song.flac"
        taken.parent.mkdir(parents=True)
        taken.write_bytes(b"one|untracked")
        asked = []

        def stopping() -> bool:
            asked.append(1)
            return len(asked) > 1  # the incoming hash runs; the stop comes after it

        meta = TrackMetaData(
            title="Song", artist="Artist", album="Album", codec="flac", duration=1.0
        )

        def probe(file_path: Path) -> TrackMetaData:
            if Path(file_path) == taken:
                raise ProbeUnavailable("ffprobe was killed")
            return meta

        org = organizer.Organizer(
            organizer.OrganizerContext(
                music_library_dir=tmp_path / "music",
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=lambda track: True,
                compute_identity=lambda path, codec: identity_of("two"),
                should_stop=stopping,
            )
        )
        source = tmp_path / "import" / "song.flac"
        source.parent.mkdir(parents=True)
        source.write_bytes(b"two|t")

        with patch("app.services.organizer.get_track_metadata", side_effect=probe):
            assert org.organize(source) is ImportOutcome.STOPPED

        assert source.exists()

    def test_a_library_name_that_cannot_be_examined_now_is_retried(
        self, rig: Rig, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        import pathlib

        from app.services.import_outcome import ImportOutcome

        existing = self._untracked(rig, "song.flac", b"one|untracked")
        incoming = rig.source("b", "song.flac", b"two|t")
        real_is_file: Callable[..., bool] = pathlib.Path.is_file

        def is_file(self: Path, *args: object, **kwargs: object) -> bool:
            if self == existing:
                raise PermissionError(13, "Permission denied")
            return real_is_file(self, *args, **kwargs)

        monkeypatch.setattr(pathlib.Path, "is_file", is_file)

        assert rig.organize(incoming) is ImportOutcome.TOOL_UNAVAILABLE
        assert incoming.exists()

    @pytest.mark.requires_chmod_denial
    def test_a_decode_error_on_a_file_that_cannot_be_opened_now_still_waits(self, rig: Rig) -> None:
        """ffmpeg reports an unopenable file as a decode error (a content
        reason): the readable-now check runs before the bytes decide."""
        from app.services.import_outcome import ImportOutcome

        existing = self._untracked(rig, "song.flac", b"one|untracked, other size")
        rig.failures[existing] = "decode_error"
        incoming = rig.source("b", "song.flac", b"one|tags")
        existing.chmod(0)
        try:
            outcome = rig.organize(incoming)
        finally:
            existing.chmod(0o644)

        assert outcome is ImportOutcome.TOOL_UNAVAILABLE
        assert rig.names() == ["song.flac"] and incoming.exists()


def test_a_shutdown_also_ends_the_cover_extraction_of_an_import(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # The import's probes run registered in the organizer's probe registry so
    # a shutdown ends them; the cover extraction must be one of them, not wait
    # out its own bound.
    import signal

    from app.services import metadata
    from app.services.ffmpeg_runner import CaptureResult, FfmpegProcessRegistry, run_capture
    from tests.tool_call_capture import tool_call

    song = tmp_path / "song.m4a"  # never read: the runner below stands in for ffmpeg
    picture = (Path(__file__).parent / "fixtures" / "attached-picture.jpg").read_bytes()
    registry = FfmpegProcessRegistry()
    registry.close()  # shutting down: every run registered from now on is killed
    calls = []

    def killed_when_registered(cmd: list[str], **kwargs: object) -> CaptureResult:
        call = tool_call(run_capture, cmd, **kwargs)
        calls.append(call)
        if call["registry"] is registry and call["job_id"] is not None:
            return CaptureResult(-signal.SIGKILL, b"", "")
        return CaptureResult(0, picture, "")

    monkeypatch.setattr(metadata, "run_capture", killed_when_registered)
    add_cover_art = Mock()
    ctx = organizer.OrganizerContext(
        music_library_dir=tmp_path / "music",
        should_organize_files=True,
        should_copy_files=False,
        add_to_database=lambda x: True,
        add_cover_art=add_cover_art,
        probe_registry=registry,
    )

    meta = TrackMetaData(title="T", artist="A", codec="aac", has_album_art=True)
    _, art = organizer.Organizer(ctx)._register_cover_art(song, meta)

    assert (art.result, art.image) == (None, None)
    add_cover_art.assert_not_called()
    [call] = calls
    assert call["registry"] is registry and call["job_id"] is not None

"""The operator lines of a failed import: each names the song, the archive or the
folder it is about, relative to the import folder, and gives its reason."""

import errno
import logging
from collections.abc import Callable
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from app.services import file_watcher, ingestion
from app.services.import_archive import ArchiveUnpacker
from app.services.import_outcome import ImportOutcome
from tests.chmod_denial import without_access
from tests.upload_zip_fixtures import Entry, build_zip, tiny_limits

OWNER = 7


def _ingestor(tmp_path: Path, organize: Callable[[Path], ImportOutcome]) -> ingestion.Ingestor:
    return ingestion.Ingestor(
        ingestion.IngestorContext(
            workspace_dir=tmp_path / "workspace",
            organize_function=organize,
            archives=ArchiveUnpacker(owner_id=OWNER, ledger=None, limits=tiny_limits),
        )
    )


def _warnings(caplog: pytest.LogCaptureFixture, tmp_path: Path) -> list[str]:
    lines = [r.getMessage() for r in caplog.records if r.levelno >= logging.WARNING]
    assert str(tmp_path) not in "\n".join(lines)
    return lines


def _zip(path: Path, *entries: Entry) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    return build_zip(path, entries)


def _by_name(path: Path) -> ImportOutcome:
    return {
        "there.mp3": ImportOutcome.DUPLICATE,
        "twin.mp3": ImportOutcome.ALREADY_IN,
        "later.mp3": ImportOutcome.MOVE_FAILED,
    }.get(path.name, ImportOutcome.IMPORTED)


def _passes_check(path: Path) -> bool:
    return path.name != "noise.mp3"


class TestARefusedSongOfAnArchiveIsNamed:
    def test_each_refused_song_is_named_once_with_its_own_reason(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        names = ["fine.mp3", "Disc 1/noise.mp3", "there.mp3", "twin.mp3", "later.mp3"]
        archive = _zip(folder / "Albums" / "album.zip", *(Entry(n, b"x") for n in names))
        svc = _ingestor(tmp_path, _by_name)

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", _passes_check),
            caplog.at_level(logging.INFO),
        ):
            for _ in range(2):  # the archive waits for one song and is unpacked again
                svc.ingest(archive, imported_dir=folder / ".imported")

        lines = _warnings(caplog, tmp_path)
        assert sorted(line for line in lines if " in the archive " in line) == [
            f"noise.mp3 in the archive Albums/album.zip of user {OWNER} was not "
            "imported (fails_check).",
            f"there.mp3 in the archive Albums/album.zip of user {OWNER} was not "
            "imported (duplicate).",
        ]

    def test_a_set_aside_archive_counts_the_refused_songs_without_guessing_why(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        archive = _zip(folder / "album.zip", Entry("fine.mp3", b"x"), Entry("there.mp3", b"x"))

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", _passes_check),
            caplog.at_level(logging.INFO),
        ):
            _ingestor(tmp_path, _by_name).ingest(archive, imported_dir=folder / ".imported")

        assert (
            f"An archive in an import folder of user {OWNER} was moved to .imported as "
            ".imported/album.zip (it was album.zip): 1 imported, 1 refused for their own "
            "content."
        ) in [r.getMessage() for r in caplog.records]

    def test_a_line_break_in_a_name_cannot_start_a_line_of_its_own(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        archive = _zip(folder / "al\nbum.zip", Entry("noise.mp3", b"x"))

        with patch("app.services.ingestion.does_music_pass_quick_check", _passes_check):
            _ingestor(tmp_path, _by_name).ingest(archive, imported_dir=folder / ".imported")

        lines = _warnings(caplog, tmp_path)
        assert (
            f"noise.mp3 in the archive al\\nbum.zip of user {OWNER} was not imported (fails_check)."
        ) in lines
        assert "\n" not in "".join(lines)


class TestEachArchiveLineNamesItsArchive:
    def test_two_archives_refused_for_different_reasons_are_told_apart(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        locked = _zip(folder / "Albums" / "locked.zip", Entry("a.mp3", b"x", flag_bits=0x1))
        crowded = _zip(folder / "crowded.zip", *(Entry(f"{n}.mp3", b"x") for n in range(9)))
        svc = _ingestor(tmp_path, _by_name)

        with caplog.at_level(logging.INFO):
            for archive in (locked, crowded):
                svc.ingest(archive, imported_dir=folder / ".imported")

        assert [line for line in _warnings(caplog, tmp_path) if "unpacked" in line] == [
            f"The archive Albums/locked.zip of user {OWNER} was not unpacked "
            "(encrypted); it stays in the folder.",
            f"The archive crowded.zip of user {OWNER} was not unpacked (too_many_members); "
            "it stays in the folder.",
        ]

    def test_a_kept_and_a_deleted_archive_are_named(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        kept = _zip(folder / "Albums" / "kept.zip", Entry("later.mp3", b"x"))
        whole = _zip(folder / "Albums" / "whole.zip", Entry("fine.mp3", b"x"))
        svc = _ingestor(tmp_path, _by_name)

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", _passes_check),
            caplog.at_level(logging.INFO),
        ):
            for archive in (kept, whole):
                svc.ingest(archive, imported_dir=folder / ".imported")

        lines = _warnings(caplog, tmp_path)
        assert [line for line in lines if line.startswith("The archive")] == [
            f"The archive Albums/kept.zip of user {OWNER} was kept: 1 of 1 files could not "
            "be imported.",
            f"The archive Albums/whole.zip of user {OWNER} was imported in full (1 audio "
            "files) and deleted.",
        ]

    def test_an_archive_that_cannot_be_moved_aside_is_named_with_its_folder(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        archive = _zip(folder / "Albums" / "album.zip", Entry("there.mp3", b"x"))
        (folder / ".imported").write_bytes(b"a file at the folder's name")

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", _passes_check),
            caplog.at_level(logging.INFO),
        ):
            _ingestor(tmp_path, _by_name).ingest(archive, imported_dir=folder / ".imported")

        assert archive.exists()
        assert (
            f"The archive Albums/album.zip of user {OWNER} could not be set aside in .imported "
            "(EEXIST); it stays in the folder and is tried again when it changes or when the "
            "server restarts."
        ) in _warnings(caplog, tmp_path)


class TestARefusedSongThatCannotBeMovedAside:
    def test_one_line_says_why_and_that_the_file_stays(
        self,
        tmp_path: Path,
        caplog: pytest.LogCaptureFixture,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        song = folder / "a.mp3"
        song.write_bytes(b"x")
        changing = folder / "b.mp3"
        changing.write_bytes(b"x")

        def change_then_refuse(path: Path) -> ImportOutcome:
            if path.name == "b.mp3":
                path.write_bytes(b"more bytes")
            return ImportOutcome.DUPLICATE

        def refused(*_args: object, **_kwargs: object) -> None:
            raise PermissionError(errno.EACCES, "read-only folder")

        monkeypatch.setattr(ingestion, "rename_into", refused)

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.INFO),
        ):
            svc = _ingestor(tmp_path, change_then_refuse)
            for path in (song, changing):
                svc.ingest(path, imported_dir=folder / ".imported")

        assert song.exists() and changing.exists()
        assert _warnings(caplog, tmp_path) == [
            f"a.mp3 of user {OWNER} was not imported (duplicate) and could not be moved to "
            ".imported/ (EACCES); it stays in the folder.",
            f"import failed: b.mp3 of user {OWNER} (duplicate)",
        ]


def _watcher(root: Path) -> file_watcher.FileWatcher:
    return file_watcher.FileWatcher(
        root,
        MagicMock(return_value=ImportOutcome.IMPORTED),
        pool=None,
        threads=1,
        quiet_window_s=0.0,
        poll_s=0.0,
        follow_folder_links=True,
    )


class TestWhatTheServerMayNotReadIsNamed:
    def test_each_unreadable_folder_is_told_once_by_its_name(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        root = tmp_path / "import-users"
        closed = [root / "kim" / "Albums", root / "sam" / "Albums"]
        for folder in closed:
            folder.mkdir(parents=True)
        watcher = _watcher(root)

        with without_access(closed[0]), without_access(closed[1]), caplog.at_level(logging.INFO):
            watcher.look_again()
            watcher.look_again()
        watcher.stop_file_watcher(timeout=5)

        assert sorted(_warnings(caplog, tmp_path)) == [
            f"a folder could not be read: {name} (PermissionError); its files are not imported"
            for name in ("import-users/kim/Albums", "import-users/sam/Albums")
        ]

    def test_an_unreadable_import_folder_is_told_by_its_own_name(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        root = tmp_path / "import"
        root.mkdir()
        watcher = _watcher(root)

        with without_access(root), caplog.at_level(logging.INFO):
            watcher.look_again()
        watcher.stop_file_watcher(timeout=5)

        assert _warnings(caplog, tmp_path) == [
            "a folder could not be read: import (PermissionError); its files are not imported"
        ]

    def test_a_song_the_server_cannot_open_is_named(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        root = tmp_path / "import-users"
        song = root / "sam" / "a.flac"
        song.parent.mkdir(parents=True)
        song.write_bytes(b"x")
        watcher = _watcher(root)

        with (
            patch.object(file_watcher, "wait_until_ready", return_value=None),
            patch.object(file_watcher, "can_open_for_read", return_value=False),
            caplog.at_level(logging.INFO),
        ):
            watcher.process_file_after_stable(song)
        watcher.stop_file_watcher(timeout=5)

        assert _warnings(caplog, tmp_path) == [
            "The file sam/a.flac in an import folder cannot be opened for reading by the "
            "server, so it was not imported; it is looked at again when it changes."
        ]

from __future__ import annotations

import contextlib
import io
import json
import logging
import os
import sqlite3
import tarfile
import threading
import zipfile
from collections.abc import Callable, Sequence
from pathlib import Path
from types import ModuleType
from typing import TYPE_CHECKING, BinaryIO, ClassVar, Self
from unittest.mock import MagicMock, patch

import pytest

import app.services.ingestion as ingestion
from app.core.media_types import ARCHIVE_EXTENSIONS, AUDIO_EXTENSIONS
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services import import_archive, upload_zip
from app.services.ffmpeg_runner import CaptureResult, FfmpegProcessRegistry, ToolOptions
from app.services.import_outcome import AttemptNote, ImportOutcome, attempt_note, file_identity
from app.services.ingestion import Ingestor
from app.services.organizer import Organizer
from app.services.path_sanitize import PathEscapesRoot, UnsafePathComponent
from app.services.upload_zip import ArchiveLimits, ArchivePlan
from app.services.work_pool import Slot, WorkLevel, WorkPool
from tests.archive_builders import Members
from tests.archive_builders import rar4 as _rar4
from tests.archive_builders import rar5 as _rar5
from tests.archive_builders import rar_vint as _rar_vint
from tests.conftest import acquire_on_own_thread
from tests.database_fixtures import OwnedTestDatabase
from tests.rows import must
from tests.test_work_pool import _Clock as _PoolClock  # the pool's own injected clock
from tests.tool_stand_ins import CaptureRunner
from tests.upload_zip_fixtures import tiny_limits

if TYPE_CHECKING:
    from _typeshed import StrOrBytesPath

    from tests.name_clash_rig import Rig

# Every pool test runs on one core and on a large server.
POOL_SIZES = [1, 12]


class TestDoesMusicPassQuickCheck:
    def test_does_music_pass_quick_check__audio_stream_present__returns_true(self) -> None:
        with patch("app.services.ingestion.run_capture", autospec=True) as run:
            run.return_value = CaptureResult(
                returncode=0,
                stdout=json.dumps({"streams": [{"codec_type": "audio"}]}).encode("utf-8"),
                stderr="",
            )

            assert ingestion.does_music_pass_quick_check(Path("song.mp3")) is True

    def test_does_music_pass_quick_check__ffprobe_nonzero_exit__returns_false(self) -> None:
        with patch("app.services.ingestion.run_capture", autospec=True) as run:
            run.return_value = CaptureResult(
                returncode=1,
                stdout=b"",
                stderr="error",
            )

            assert ingestion.does_music_pass_quick_check(Path("song.mp3")) is False

    def test_does_music_pass_quick_check__no_audio_streams__returns_false(self) -> None:
        with patch("app.services.ingestion.run_capture", autospec=True) as run:
            run.return_value = CaptureResult(
                returncode=0,
                stdout=json.dumps({"streams": [{"codec_type": "video"}]}).encode("utf-8"),
                stderr="",
            )

            assert ingestion.does_music_pass_quick_check(Path("video_only.mp4")) is False

    def test_does_music_pass_quick_check__ffprobe_missing__raises_probe_unavailable(self) -> None:
        # ffprobe that cannot run is environmental, not a verdict on the file.
        with (
            patch("app.services.ffmpeg_runner.subprocess.Popen", side_effect=FileNotFoundError),
            pytest.raises(ingestion.ProbeUnavailable),
        ):
            ingestion.does_music_pass_quick_check(Path("song.mp3"))

    def test_does_music_pass_quick_check__invalid_json__returns_false(self) -> None:
        with patch("app.services.ingestion.run_capture", autospec=True) as run:
            run.return_value = CaptureResult(
                returncode=0,
                stdout=b"not-json",
                stderr="",
            )

            assert ingestion.does_music_pass_quick_check(Path("song.mp3")) is False

    def test_does_music_pass_quick_check__json_not_an_object__returns_false(self) -> None:
        with patch("app.services.ingestion.run_capture", autospec=True) as run:
            run.return_value = CaptureResult(
                returncode=0,
                stdout=json.dumps(["streams"]).encode("utf-8"),
                stderr="",
            )

            assert ingestion.does_music_pass_quick_check(Path("song.mp3")) is False

    def test_does_music_pass_quick_check__json_missing_streams_key__returns_false(self) -> None:
        with patch("app.services.ingestion.run_capture", autospec=True) as run:
            run.return_value = CaptureResult(
                returncode=0,
                stdout=json.dumps({"not_streams": []}).encode("utf-8"),
                stderr="",
            )

            assert ingestion.does_music_pass_quick_check(Path("song.mp3")) is False

    def test_does_music_pass_quick_check__streams_is_none__returns_false(self) -> None:
        with patch("app.services.ingestion.run_capture", autospec=True) as run:
            run.return_value = CaptureResult(
                returncode=0,
                stdout=json.dumps({"streams": None}).encode("utf-8"),
                stderr="",
            )

            assert ingestion.does_music_pass_quick_check(Path("song.mp3")) is False

    def test_does_music_pass_quick_check__streams_empty__returns_false(self) -> None:
        with patch("app.services.ingestion.run_capture", autospec=True) as run:
            run.return_value = CaptureResult(
                returncode=0,
                stdout=json.dumps({"streams": []}).encode("utf-8"),
                stderr="",
            )

            assert ingestion.does_music_pass_quick_check(Path("song.mp3")) is False

    def test_does_music_pass_quick_check__non_dict_stream_entries_ignored__still_finds_audio(
        self,
    ) -> None:
        with patch("app.services.ingestion.run_capture", autospec=True) as run:
            run.return_value = CaptureResult(
                returncode=0,
                stdout=json.dumps({"streams": [None, 123, {"codec_type": "audio"}]}).encode(
                    "utf-8"
                ),
                stderr="",
            )

            assert ingestion.does_music_pass_quick_check(Path("song.mp3")) is True


class TestTheQuickCheckReadsExitsLikeTheSharedRule:
    """Only a SIGKILL (a stop through the registry, the OOM killer) says nothing
    about the file; ffprobe dying of another signal (a crafted file crashing it)
    is the file's own answer, as in identity_reasons.reason_for_exit. An OSError
    while starting the probe is "cannot run now"."""

    def test_a_sigkill_is_unavailable_for_now(self) -> None:
        import signal

        with (
            patch(
                "app.services.ingestion.run_capture",
                autospec=True,
                return_value=CaptureResult(returncode=-signal.SIGKILL, stdout=b"", stderr=""),
            ),
            pytest.raises(ingestion.ProbeUnavailable),
        ):
            ingestion.does_music_pass_quick_check(Path("song.mp3"))

    @pytest.mark.parametrize("sig", ["SIGSEGV", "SIGABRT", "SIGTERM"])
    def test_another_signal_is_the_files_own_answer(self, sig: str) -> None:
        import signal

        with patch(
            "app.services.ingestion.run_capture",
            autospec=True,
            return_value=CaptureResult(returncode=-getattr(signal, sig), stdout=b"", stderr=""),
        ):
            assert ingestion.does_music_pass_quick_check(Path("song.mp3")) is False

    def test_an_oserror_while_starting_is_unavailable_for_now(self) -> None:
        import errno

        with (
            patch(
                "app.services.ingestion.run_capture",
                autospec=True,
                side_effect=OSError(errno.EMFILE, "Too many open files"),
            ),
            pytest.raises(ingestion.ProbeUnavailable),
        ):
            ingestion.does_music_pass_quick_check(Path("song.mp3"))


class TestIsMusicFile:
    @pytest.mark.parametrize("ext", sorted(AUDIO_EXTENSIONS))
    def test_is_music_file__supported_extension__returns_true(self, ext: str) -> None:
        assert ingestion.is_music_file(Path(f"song{ext}")) is True

    @pytest.mark.parametrize("ext", sorted(AUDIO_EXTENSIONS))
    def test_is_music_file__supported_extension_uppercase__returns_true(self, ext: str) -> None:
        assert ingestion.is_music_file(Path(f"song{ext.upper()}")) is True

    def test_is_music_file__no_extension__returns_false(self) -> None:
        assert ingestion.is_music_file(Path("song")) is False

    def test_is_music_file__unsupported_extension__returns_false(self) -> None:
        assert ingestion.is_music_file(Path("song.txt")) is False


class TestIsArchive:
    @pytest.mark.parametrize("ext", sorted(ARCHIVE_EXTENSIONS, key=lambda e: (len(e), e)))
    def test_is_archive__supported_extension__returns_true(self, ext: str) -> None:
        assert ingestion.is_archive(Path(f"archive{ext}")) is True

    def test_is_archive__supported_extension_with_extra_dots__returns_true(self) -> None:
        assert ingestion.is_archive(Path("my.album.v1.zip")) is True
        assert ingestion.is_archive(Path("backup.2025.12.tar.gz")) is True

    def test_is_archive__no_extension__returns_false(self) -> None:
        assert ingestion.is_archive(Path("archive")) is False

    def test_is_archive__unsupported_extension__returns_false(self) -> None:
        assert ingestion.is_archive(Path("archive.gz")) is False


class TestIngestionServiceIngestFile:
    def test_ingest_file__valid_music_file__organizes_and_returns_true(
        self, tmp_path: Path
    ) -> None:
        music_path = tmp_path / "song.mp3"
        music_path.write_bytes(b"fake")

        organize_function = MagicMock()
        ctx = ingestion.IngestorContext(
            workspace_dir=tmp_path / "workspace", organize_function=organize_function
        )
        svc = ingestion.Ingestor(ctx)

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            assert (
                svc.ingest(music_path, imported_dir=tmp_path / ".imported")
                is ImportOutcome.IMPORTED
            )
            organize_function.assert_called_once_with(music_path)

    def test_a_loose_file_whose_import_raises_writes_one_not_imported_line(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        music_path = folder / "song.mp3"
        music_path.write_bytes(b"fake")
        svc = ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=tmp_path / "workspace",
                organize_function=MagicMock(side_effect=RuntimeError("boom")),
            )
        )

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.INFO),
        ):
            outcome = svc.ingest(music_path, imported_dir=folder / ".imported")

        assert outcome is ImportOutcome.MOVE_FAILED
        warnings = [
            r.getMessage()
            for r in caplog.records
            if r.levelno >= logging.WARNING
            and not r.getMessage().startswith("import of a file raised ")
        ]
        assert len(warnings) == 1, warnings
        assert warnings[0].startswith("import failed: song.mp3 ")

    @pytest.mark.parametrize("error", [PathEscapesRoot("outside"), UnsafePathComponent("empty")])
    def test_a_loose_file_whose_place_leads_outside_the_music_folder_is_final_and_promises_no_retry(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture, error: Exception
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        music_path = folder / "song.mp3"
        music_path.write_bytes(b"fake")
        svc = ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=tmp_path / "workspace", organize_function=MagicMock(side_effect=error)
            )
        )
        note = AttemptNote()
        token = attempt_note.set(note)
        try:
            with (
                patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
                caplog.at_level(logging.INFO),
            ):
                outcome = svc.ingest(music_path, imported_dir=folder / ".imported")
        finally:
            attempt_note.reset(token)

        assert outcome is ImportOutcome.FAILS_CHECK
        assert note.promises == []
        assert (
            "A file in an import folder of user None was not imported: its place in "
            "the music library leads outside the user's music folder."
        ) in note.lines
        assert any(
            type(error).__name__ in r.getMessage()
            for r in caplog.records
            if r.levelno == logging.WARNING
        )

    def test_a_loose_file_whose_import_raises_an_unexpected_error_names_its_type_at_warning(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        music_path = folder / "song.mp3"
        music_path.write_bytes(b"fake")
        svc = ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=tmp_path / "workspace",
                organize_function=MagicMock(side_effect=KeyError("x")),
            )
        )

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.INFO),
        ):
            outcome = svc.ingest(music_path, imported_dir=folder / ".imported")

        assert outcome is ImportOutcome.MOVE_FAILED
        assert any(
            r.getMessage() == "import of a file raised KeyError"
            for r in caplog.records
            if r.levelno == logging.WARNING
        )

    @pytest.mark.parametrize(
        "error, expected",
        [
            (sqlite3.OperationalError("database is locked"), ImportOutcome.DATABASE_ERROR),
            (OSError("disk full"), ImportOutcome.MOVE_FAILED),
        ],
    )
    def test_a_loose_file_whose_import_raises_is_a_database_error_only_for_a_database_error(
        self,
        tmp_path: Path,
        caplog: pytest.LogCaptureFixture,
        error: Exception,
        expected: ImportOutcome,
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        music_path = folder / "song.mp3"
        music_path.write_bytes(b"fake")
        svc = ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=tmp_path / "workspace", organize_function=MagicMock(side_effect=error)
            )
        )

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.INFO),
        ):
            outcome = svc.ingest(music_path, imported_dir=folder / ".imported")

        assert outcome is expected
        warnings = [
            r.getMessage()
            for r in caplog.records
            if r.levelno >= logging.WARNING
            and not r.getMessage().startswith("import of a file raised ")
        ]
        assert len(warnings) == 1, warnings
        assert warnings[0].startswith("import failed: song.mp3 ")
        assert expected.value in warnings[0]

    @pytest.mark.parametrize(
        "error, expected",
        [
            (sqlite3.OperationalError("database is locked"), ImportOutcome.DATABASE_ERROR),
            (OSError("disk full"), ImportOutcome.MOVE_FAILED),
        ],
    )
    def test_an_archive_member_whose_import_raises_is_a_database_error_only_for_a_database_error(
        self, tmp_path: Path, error: Exception, expected: ImportOutcome
    ) -> None:
        folder = tmp_path / "import"
        archive = TestHandledArchiveIsSetAside._zip(folder / "album.zip", **{"a.mp3": "a"})
        svc = TestHandledArchiveIsSetAside._ingestor(
            tmp_path / "workspace", MagicMock(side_effect=error)
        )

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            outcome = svc.ingest(archive, imported_dir=folder / ".imported")

        assert outcome is expected

    def test_ingest_file__unsupported_extension__returns_false_and_does_not_organize(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "note.txt"
        path.write_text("hello")

        organize_function = MagicMock()
        ctx = ingestion.IngestorContext(
            workspace_dir=tmp_path / "workspace", organize_function=organize_function
        )
        svc = ingestion.Ingestor(ctx)

        quick_check = MagicMock(return_value=True)

        with patch("app.services.ingestion.does_music_pass_quick_check", quick_check):
            assert (
                svc.ingest(path, imported_dir=tmp_path / ".imported") is not ImportOutcome.IMPORTED
            )

            organize_function.assert_not_called()
            quick_check.assert_not_called()

    def test_ingest_file__music_file_fails_quick_check__returns_false_and_does_not_organize(
        self, tmp_path: Path
    ) -> None:
        music_path = tmp_path / "song.mp3"
        music_path.write_bytes(b"fake")

        organize_function = MagicMock()
        ctx = ingestion.IngestorContext(
            workspace_dir=tmp_path / "workspace", organize_function=organize_function
        )
        svc = ingestion.Ingestor(ctx)

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=False):
            assert (
                svc.ingest(music_path, imported_dir=tmp_path / ".imported")
                is not ImportOutcome.IMPORTED
            )
            organize_function.assert_not_called()

    def test_ingest_file__invalid_archive__returns_false_and_does_not_organize(
        self, tmp_path: Path
    ) -> None:
        archive_path = tmp_path / "bad.zip"
        archive_path.write_bytes(b"not a zip")

        organize_function = MagicMock()
        ctx = ingestion.IngestorContext(
            workspace_dir=tmp_path / "workspace", organize_function=organize_function
        )
        svc = ingestion.Ingestor(ctx)

        assert (
            svc.ingest(archive_path, imported_dir=tmp_path / ".imported")
            is not ImportOutcome.IMPORTED
        )
        organize_function.assert_not_called()

    def test_ingest_file__archive_with_music_and_non_music__organizes_only_music(
        self, tmp_path: Path
    ) -> None:
        archive_path = tmp_path / "complex.zip"
        workspace_dir = tmp_path / "workspace"

        with zipfile.ZipFile(archive_path, "w") as z:
            z.writestr("valid_music.mp3", "hello")
            z.writestr("dir1/valid_music.mp3", "world")
            z.writestr("dir1/dir2/valid_music.mp3", "foo")
            z.writestr("not_music.txt", "nope")

        organize_function = MagicMock()
        ctx = ingestion.IngestorContext(
            workspace_dir=workspace_dir, organize_function=organize_function
        )
        svc = ingestion.Ingestor(ctx)

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            assert (
                svc.ingest(archive_path, imported_dir=tmp_path / ".imported")
                is ImportOutcome.IMPORTED
            )

        # The extraction dir is removed after handling, so compare with the
        # archive's audio members, not the workspace. Each member is unpacked
        # into a folder of its own (its position).
        called = sorted(
            call.args[0].relative_to(workspace_dir).as_posix().split("/", 1)[1]
            for call in organize_function.call_args_list
        )
        assert called == ["0/valid_music.mp3", "1/valid_music.mp3", "2/valid_music.mp3"]

    def test_ingest_file__archive_name_with_extra_dots__still_detected_as_archive(
        self, tmp_path: Path
    ) -> None:
        archive_path = tmp_path / "my.album.v1.zip"
        workspace_dir = tmp_path / "workspace"

        with zipfile.ZipFile(archive_path, "w") as z:
            z.writestr("song.mp3", "hello")

        organize_function = MagicMock()
        ctx = ingestion.IngestorContext(
            workspace_dir=workspace_dir, organize_function=organize_function
        )
        svc = ingestion.Ingestor(ctx)

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            assert (
                svc.ingest(archive_path, imported_dir=tmp_path / ".imported")
                is ImportOutcome.IMPORTED
            )

        assert any(
            call.args[0].suffix.lower() in AUDIO_EXTENSIONS
            for call in organize_function.call_args_list
        )

    def test_ingest_file__archive_music_fails_quick_check__skips_bad_tracks(
        self, tmp_path: Path
    ) -> None:
        archive_path = tmp_path / "mix.zip"
        workspace_dir = tmp_path / "workspace"

        with zipfile.ZipFile(archive_path, "w") as z:
            z.writestr("good.mp3", "good")
            z.writestr("bad.mp3", "bad")

        organize_function = MagicMock()
        ctx = ingestion.IngestorContext(
            workspace_dir=workspace_dir, organize_function=organize_function
        )
        svc = ingestion.Ingestor(ctx)

        def quick_check_side_effect(p: Path) -> bool:
            return p.name != "bad.mp3"

        with patch(
            "app.services.ingestion.does_music_pass_quick_check",
            side_effect=quick_check_side_effect,
        ):
            assert (
                svc.ingest(archive_path, imported_dir=tmp_path / ".imported")
                is ImportOutcome.IMPORTED
            )

        called_paths = {call.args[0].name for call in organize_function.call_args_list}
        assert called_paths == {"good.mp3"}

    def test_ingest_file__archive_with_no_music_files__returns_true_and_organizes_nothing(
        self, tmp_path: Path
    ) -> None:
        archive_path = tmp_path / "no_music.zip"
        workspace_dir = tmp_path / "workspace"

        with zipfile.ZipFile(archive_path, "w") as z:
            z.writestr("readme.txt", "no songs here")

        organize_function = MagicMock()
        ctx = ingestion.IngestorContext(
            workspace_dir=workspace_dir, organize_function=organize_function
        )
        svc = ingestion.Ingestor(ctx)

        quick_check = MagicMock(return_value=True)
        with patch("app.services.ingestion.does_music_pass_quick_check", quick_check):
            assert (
                svc.ingest(archive_path, imported_dir=tmp_path / ".imported")
                is ImportOutcome.IMPORTED
            )

        organize_function.assert_not_called()
        quick_check.assert_not_called()


def test_ingestor_has_one_entry_point() -> None:
    assert not hasattr(ingestion.Ingestor, "ingest_file")
    assert callable(ingestion.Ingestor.ingest)


class TestTheImportFolderIsAlwaysNamed:
    """Without its import folder an import cannot delete or set aside a fully
    handled archive, so the archive would stay and be unpacked again at every
    start. A caller must say which folder the file lies in."""

    def test_a_call_without_the_imported_folder_is_refused(self, tmp_path: Path) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "album.zip"
        with zipfile.ZipFile(archive, "w") as z:
            z.writestr("song.mp3", "a")
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        svc = ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=tmp_path / "workspace", organize_function=organize
            )
        )

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            pytest.raises(TypeError),
        ):
            svc.ingest(archive)

        organize.assert_not_called()
        assert archive.exists() and not (tmp_path / "workspace").exists()


class TestHandledArchiveIsSetAside:
    """Once an archive has been extracted and its contents handled, it moves to
    ``<import folder>/.imported/`` (same name, a numeric suffix on a clash) and
    its extraction directory leaves the workspace. An archive whose extraction
    or handling fails stays put. An archive whose every audio file was imported
    is deleted instead (test_import_archive_delete.py); ``.imported/`` keeps the
    ones with a refused track or no audio."""

    @staticmethod
    def _zip(path: Path, **members: str) -> Path:
        path.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(path, "w") as z:
            for name, data in members.items():
                z.writestr(name, data)
        return path

    @staticmethod
    def _ingestor(
        workspace: Path, organize: Callable[[Path], ImportOutcome | bool] | None = None
    ) -> ingestion.Ingestor:
        return ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=workspace, organize_function=organize or MagicMock()
            )
        )

    def test_a_handled_archive_moves_to_imported_and_leaves_no_workspace_copy(
        self, tmp_path: Path
    ) -> None:
        folder = tmp_path / "import-users" / "sam"
        archive = self._zip(
            folder / "Albums" / "album.zip", **{"song.mp3": "a", "dup.mp3": "d", "notes.txt": "b"}
        )
        workspace = tmp_path / "workspace"
        # One track refused for its own content: set aside, not deleted.
        organize = MagicMock(
            side_effect=lambda p: (
                ImportOutcome.DUPLICATE if Path(p).name == "dup.mp3" else ImportOutcome.IMPORTED
            )
        )

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            assert (
                self._ingestor(workspace, organize).ingest(
                    archive, imported_dir=folder / ".imported"
                )
                is ImportOutcome.IMPORTED
            )

        assert not archive.exists()
        assert sorted(p.name for p in (folder / ".imported").iterdir()) == ["album.zip"]
        assert zipfile.ZipFile(folder / ".imported" / "album.zip").namelist() == [
            "song.mp3",
            "dup.mp3",
            "notes.txt",
        ]
        assert list(workspace.iterdir()) == []

    def test_an_archive_with_nothing_importable_is_still_set_aside(self, tmp_path: Path) -> None:
        folder = tmp_path / "import"
        archive = self._zip(folder / "readme.zip", **{"readme.txt": "no songs"})
        workspace = tmp_path / "workspace"

        assert (
            self._ingestor(workspace).ingest(archive, imported_dir=folder / ".imported")
            is ImportOutcome.IMPORTED
        )

        assert [p.name for p in (folder / ".imported").iterdir()] == ["readme.zip"]
        assert list(workspace.iterdir()) == []

    def test_an_archive_without_audio_moved_to_imported_is_logged_as_holding_none(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import-users" / "sam"
        archive = self._zip(folder / "Albums" / "scans.zip", **{"cover.jpg": "img"})

        with caplog.at_level(logging.INFO):
            assert (
                self._ingestor(tmp_path / "workspace").ingest(
                    archive, imported_dir=folder / ".imported"
                )
                is ImportOutcome.IMPORTED
            )

        lines = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
        assert len(lines) == 1
        assert "held no audio" in lines[0]
        assert ".imported/scans.zip" in lines[0] and "Albums/scans.zip" in lines[0]
        assert str(tmp_path) not in lines[0]

    def test_an_archive_moved_to_imported_is_logged_with_what_was_imported_and_refused(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import-users" / "sam"
        archive = self._zip(folder / "album.zip", **{"song.mp3": "a", "dup.mp3": "d"})
        organize = MagicMock(
            side_effect=lambda p: (
                ImportOutcome.DUPLICATE if Path(p).name == "dup.mp3" else ImportOutcome.IMPORTED
            )
        )

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.INFO),
        ):
            self._ingestor(tmp_path / "workspace", organize).ingest(
                archive, imported_dir=folder / ".imported"
            )

        lines = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
        assert len(lines) == 1
        assert "1 imported, 1 refused" in lines[0]
        assert ".imported/album.zip" in lines[0] and "(it was album.zip)" in lines[0]
        assert str(tmp_path) not in lines[0]

    def test_a_member_in_the_library_from_an_earlier_attempt_counts_as_imported_in_the_line(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import-users" / "sam"
        archive = self._zip(folder / "album.zip", **{"a.mp3": "a", "song.mp3": "s", "dup.mp3": "d"})
        answers = {
            "a.mp3": ImportOutcome.ALREADY_IN,
            "song.mp3": ImportOutcome.IMPORTED,
            "dup.mp3": ImportOutcome.DUPLICATE,
        }
        organize = MagicMock(side_effect=lambda p: answers[Path(p).name])

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.INFO),
        ):
            self._ingestor(tmp_path / "workspace", organize).ingest(
                archive, imported_dir=folder / ".imported"
            )

        lines = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
        assert len(lines) == 1
        assert "2 imported, 1 refused" in lines[0]

    def test_a_name_clash_in_imported_keeps_both_archives(self, tmp_path: Path) -> None:
        folder = tmp_path / "import"
        earlier = self._zip(folder / ".imported" / "album.zip", **{"old.mp3": "old"})
        earlier_bytes = earlier.read_bytes()
        archive = self._zip(folder / "album.zip", **{"new.mp3": "new"})
        refused = MagicMock(return_value=ImportOutcome.DUPLICATE)  # set aside, not deleted

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            assert (
                self._ingestor(tmp_path / "ws", refused).ingest(
                    archive, imported_dir=folder / ".imported"
                )
                is ImportOutcome.IMPORTED
            )

        assert not archive.exists()
        names = sorted(p.name for p in (folder / ".imported").iterdir())
        assert len(names) == 2 and "album.zip" in names
        assert earlier.read_bytes() == earlier_bytes
        (moved,) = [folder / ".imported" / n for n in names if n != "album.zip"]
        assert moved.name.startswith("album") and ingestion.is_archive(moved)
        assert zipfile.ZipFile(moved).namelist() == ["new.mp3"]

    def test_an_archive_that_fails_to_extract_stays_where_it_is(self, tmp_path: Path) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "broken.zip"
        archive.write_bytes(b"not a zip")
        workspace = tmp_path / "workspace"

        assert (
            self._ingestor(workspace).ingest(archive, imported_dir=folder / ".imported")
            is ImportOutcome.REFUSED
        )

        assert archive.read_bytes() == b"not a zip"
        assert not (folder / ".imported").exists()

    def test_an_archive_whose_handling_raises_stays_and_its_extraction_is_removed(
        self, tmp_path: Path
    ) -> None:
        folder = tmp_path / "import"
        archive = self._zip(folder / "album.zip", **{"song.mp3": "a"})
        workspace = tmp_path / "workspace"
        organize = MagicMock(side_effect=OSError("disk full"))

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            assert (
                self._ingestor(workspace, organize).ingest(
                    archive, imported_dir=folder / ".imported"
                )
                is ImportOutcome.MOVE_FAILED
            )

        assert archive.exists()
        assert not (folder / ".imported").exists()
        assert list(workspace.iterdir()) == []


class TestAnEnvironmentalFailureKeepsTheArchive:
    """An archive moves to ``.imported/`` only when every member was imported or
    refused for a reason of its own. A member that failed for an environmental
    reason keeps the archive where it is (its extraction is still removed) so
    the next scan retries it, and the failure is logged once with the archive's
    name and the reason."""

    _zip = staticmethod(TestHandledArchiveIsSetAside._zip)
    _ingestor = staticmethod(TestHandledArchiveIsSetAside._ingestor)

    @staticmethod
    def _organize_by_name(outcomes: dict[str, ImportOutcome]) -> MagicMock:
        return MagicMock(side_effect=lambda p: outcomes[Path(p).name])

    @staticmethod
    def _archive_warnings(caplog: pytest.LogCaptureFixture, name: str) -> list[logging.LogRecord]:
        return [
            r for r in caplog.records if r.levelno >= logging.WARNING and name in r.getMessage()
        ]

    @pytest.mark.parametrize(
        "failure",
        [ImportOutcome.DATABASE_ERROR, ImportOutcome.MOVE_FAILED, ImportOutcome.TOOL_UNAVAILABLE],
    )
    def test_an_environmental_member_failure_keeps_the_archive(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture, failure: ImportOutcome
    ) -> None:
        folder = tmp_path / "import"
        archive = self._zip(folder / "album.zip", **{"a.mp3": "a", "b.mp3": "b"})
        before = archive.read_bytes()
        workspace = tmp_path / "workspace"
        organize = self._organize_by_name({"a.mp3": ImportOutcome.IMPORTED, "b.mp3": failure})

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.INFO),
        ):
            handled = self._ingestor(workspace, organize).ingest(
                archive, imported_dir=folder / ".imported"
            )

        assert handled is failure
        assert archive.read_bytes() == before
        assert not (folder / ".imported").exists()
        assert list(workspace.iterdir()) == []
        (warning,) = self._archive_warnings(caplog, "album.zip")
        assert failure.value in warning.getMessage()

    def test_a_member_that_raises_does_not_stop_the_others_and_the_archive_is_kept(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        archive = self._zip(folder / "album.zip", **{"a.mp3": "a", "b.mp3": "b", "c.mp3": "c"})
        before = archive.read_bytes()
        workspace = tmp_path / "workspace"
        organized: list[str] = []

        def organize(path: Path) -> ImportOutcome:
            organized.append(Path(path).name)
            if Path(path).name == "b.mp3":
                raise OSError("disk full")
            return ImportOutcome.IMPORTED

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.INFO),
        ):
            outcome = self._ingestor(workspace, MagicMock(side_effect=organize)).ingest(
                archive, imported_dir=folder / ".imported"
            )

        assert organized == ["a.mp3", "b.mp3", "c.mp3"]
        assert not outcome.belongs_to_file and outcome is not ImportOutcome.IMPORTED
        assert archive.read_bytes() == before
        assert not (folder / ".imported").exists()
        assert list(workspace.iterdir()) == []
        lines = [
            r.getMessage()
            for r in caplog.records
            if r.name == "uvicorn.error" and "Archive kept" in r.getMessage()
        ]
        assert lines == ["Archive kept: 1 of 3 files could not be imported."]
        assert str(tmp_path) not in "\n".join(r.getMessage() for r in caplog.records)

    def test_a_member_whose_quick_check_cannot_answer_now_does_not_stop_the_others(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        """A quick check that times out on one member is that member's
        environmental outcome, like a metadata-probe time-out; the members after
        it are still tried and the archive is kept."""
        folder = tmp_path / "import"
        archive = self._zip(folder / "album.zip", **{"a.mp3": "a", "b.mp3": "b"})
        before = archive.read_bytes()
        organize = self._organize_by_name({"b.mp3": ImportOutcome.IMPORTED})

        def quick_check(path: Path) -> bool:
            if Path(path).name == "a.mp3":
                raise ingestion.ProbeUnavailable("ffprobe timed out")
            return True

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", quick_check),
            caplog.at_level(logging.INFO),
        ):
            outcome = self._ingestor(tmp_path / "workspace", organize).ingest(
                archive, imported_dir=folder / ".imported"
            )

        assert outcome is ImportOutcome.TOOL_UNAVAILABLE
        assert [Path(c.args[0]).name for c in organize.call_args_list] == ["b.mp3"]
        assert archive.read_bytes() == before
        assert not (folder / ".imported").exists()

    def test_members_refused_for_their_own_reasons_still_set_the_archive_aside(
        self, tmp_path: Path
    ) -> None:
        folder = tmp_path / "import"
        archive = self._zip(folder / "album.zip", **{"a.mp3": "a", "b.mp3": "b", "c.mp3": "c"})
        organize = self._organize_by_name(
            {
                "a.mp3": ImportOutcome.IMPORTED,
                "b.mp3": ImportOutcome.DUPLICATE,
                "c.mp3": ImportOutcome.FAILS_CHECK,
            }
        )

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            assert (
                self._ingestor(tmp_path / "ws", organize).ingest(
                    archive, imported_dir=folder / ".imported"
                )
                is ImportOutcome.IMPORTED
            )

        assert not archive.exists()
        assert [p.name for p in (folder / ".imported").iterdir()] == ["album.zip"]

    @pytest.mark.parametrize("error", [FileNotFoundError, PermissionError, BlockingIOError])
    def test_ffprobe_that_cannot_run_keeps_the_archive(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture, error: type[OSError]
    ) -> None:
        folder = tmp_path / "import"
        archive = self._zip(folder / "album.zip", **{"a.mp3": "a"})
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)

        with (
            patch("app.services.ffmpeg_runner.subprocess.Popen", side_effect=error),
            caplog.at_level(logging.INFO),
        ):
            handled = self._ingestor(tmp_path / "ws", organize).ingest(
                archive, imported_dir=folder / ".imported"
            )

        assert handled is not ImportOutcome.IMPORTED
        organize.assert_not_called()
        assert archive.exists()
        assert not (folder / ".imported").exists()
        (warning,) = self._archive_warnings(caplog, "album.zip")
        assert ImportOutcome.TOOL_UNAVAILABLE.value in warning.getMessage()

    def test_a_loose_file_is_left_when_ffprobe_cannot_run(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        song = tmp_path / "import" / "song.mp3"
        song.parent.mkdir(parents=True)
        song.write_bytes(b"audio")
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)

        with (
            patch("app.services.ffmpeg_runner.subprocess.Popen", side_effect=FileNotFoundError),
            caplog.at_level(logging.INFO),
        ):
            assert (
                self._ingestor(tmp_path / "ws", organize).ingest(
                    song, imported_dir=song.parent / ".imported"
                )
                is not ImportOutcome.IMPORTED
            )

        organize.assert_not_called()
        assert song.read_bytes() == b"audio"
        (warning,) = self._archive_warnings(caplog, "song.mp3")
        assert ImportOutcome.TOOL_UNAVAILABLE.value in warning.getMessage()


class TestAnArchiveThatChangesIsNotSetAside:
    """The archive's size and modification time are re-checked after extraction
    and right before it is set aside. A change abandons the attempt: nothing is
    organized from a snapshot that was still growing, the archive stays, and a
    later attempt imports it whole."""

    _ingestor = staticmethod(TestHandledArchiveIsSetAside._ingestor)

    @staticmethod
    def _tar_bytes(tmp_path: Path, names: Sequence[str]) -> tuple[bytes, int]:
        src = tmp_path / "tar-src"
        src.mkdir()
        path = tmp_path / "full.tar"
        with tarfile.open(path, "w") as tar:
            for name in names:
                member = src / name
                member.write_bytes(name.encode() * 300)
                tar.add(member, arcname=name)
        with tarfile.open(path) as tar:
            boundary = tar.getmembers()[1].offset
        return path.read_bytes(), boundary

    def test_a_tar_still_being_copied_is_neither_imported_from_nor_set_aside(
        self, tmp_path: Path
    ) -> None:
        data, boundary = self._tar_bytes(tmp_path, ["a.mp3", "b.mp3", "c.mp3"])
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "album.tar"
        archive.write_bytes(data[:boundary])
        workspace = tmp_path / "ws"
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        real_inspect: Callable[..., ArchivePlan] = import_archive.inspect

        def inspect_while_the_copy_goes_on(
            source: str | os.PathLike[str] | BinaryIO, limits: ArchiveLimits, **kw: object
        ) -> ArchivePlan:
            plan = real_inspect(source, limits, **kw)
            with open(archive, "ab") as f:  # the writer appends the rest
                f.write(data[boundary:])
            return plan

        # The cut tar lacks its end marker; this test is about the
        # re-check after extraction, so the completeness check is passed.
        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            patch("app.services.ingestion.archive_is_complete", return_value=True),
            patch(
                "app.services.import_archive.inspect", side_effect=inspect_while_the_copy_goes_on
            ),
        ):
            outcome = self._ingestor(workspace, organize).ingest(
                archive, imported_dir=folder / ".imported"
            )

        assert outcome is ImportOutcome.CHANGED
        organize.assert_not_called()
        assert archive.read_bytes() == data
        assert not (folder / ".imported").exists()
        assert list(workspace.iterdir()) == []

        # The next attempt (the watcher resubmits it) imports every member.
        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            outcome = self._ingestor(workspace, organize).ingest(
                archive, imported_dir=folder / ".imported"
            )

        assert outcome is ImportOutcome.IMPORTED
        assert sorted(Path(c.args[0]).name for c in organize.call_args_list) == [
            "a.mp3",
            "b.mp3",
            "c.mp3",
        ]
        assert not archive.exists() and not (folder / ".imported").exists()  # all imported: deleted

    def test_an_archive_that_changes_before_it_is_set_aside_stays(self, tmp_path: Path) -> None:
        folder = tmp_path / "import"
        archive = TestHandledArchiveIsSetAside._zip(folder / "album.zip", **{"a.mp3": "a"})

        def organize_while_the_archive_is_touched(path: Path) -> ImportOutcome:
            with open(archive, "ab") as f:
                f.write(b"more")
            return ImportOutcome.IMPORTED

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            outcome = self._ingestor(
                tmp_path / "ws", MagicMock(side_effect=organize_while_the_archive_is_touched)
            ).ingest(archive, imported_dir=folder / ".imported")

        assert outcome is ImportOutcome.CHANGED
        assert archive.exists()
        assert not (folder / ".imported").exists()


def test_two_same_named_archives_set_aside_at_once_are_both_kept(tmp_path: Path) -> None:
    """``Sam/A/album.zip`` and ``Sam/B/album.zip`` finish
    on two workers together. The probe for a free name and the move are one
    step, so neither replaces the other ("nothing is ever deleted")."""
    folder = tmp_path / "import-users" / "sam"
    first = TestHandledArchiveIsSetAside._zip(folder / "A" / "album.zip", **{"a.mp3": "A"})
    second = TestHandledArchiveIsSetAside._zip(folder / "B" / "album.zip", **{"b.mp3": "B"})
    imported = folder / ".imported"
    # Both moves wait at a barrier so, WITHOUT the product's lock, both would
    # have probed a free name before either moves (the race). With the lock the
    # second set-aside cannot reach its move; a spy lock sees it fail to take
    # the lock and breaks the barrier at once, so nothing waits out a timeout.
    both_probed = threading.Barrier(2, timeout=5)  # guard only
    real_rename = os.rename  # the set-aside's move (into the opened folder)
    real_lock = ingestion._imported_lock

    class SpyLock:
        def __enter__(self) -> Self:
            if not real_lock.acquire(blocking=False):
                both_probed.abort()  # contended: serialized, release the holder
                real_lock.acquire()
            return self

        def __exit__(self, *exc: object) -> None:
            real_lock.release()

    def move_after_both_probed(
        src: StrOrBytesPath, dst: StrOrBytesPath, **kwargs: int | None
    ) -> None:
        # Broken when serialized: the other set-aside waits for this one.
        with contextlib.suppress(threading.BrokenBarrierError):
            both_probed.wait()
        return real_rename(src, dst, **kwargs)

    with (
        patch.object(ingestion, "_imported_lock", SpyLock()),
        patch("app.services.ingestion.os.rename", side_effect=move_after_both_probed),
    ):
        threads = [
            threading.Thread(
                target=ingestion.move_to_imported, args=(archive, imported, file_identity(archive))
            )
            for archive in (first, second)
        ]
        for t in threads:
            t.start()
        for t in threads:
            t.join(10)

    kept = sorted(imported.iterdir())
    assert len(kept) == 2
    assert sorted(zipfile.ZipFile(p).namelist()[0] for p in kept) == ["a.mp3", "b.mp3"]


class TestTheNumberedSetAsideNameFits:
    """A copy of the same name already in ``.imported`` makes the set-aside number its
    name. The numbered name is cut on a UTF-8 boundary so that it fits a file name's
    255 bytes; one that cannot be made is not offered again by itself."""

    def test_a_numbered_name_that_would_be_too_long_is_cut_on_a_character_boundary(
        self, tmp_path: Path
    ) -> None:
        name = "\u00e9" * 125 + ".zip"  # 254 bytes: the name itself fits, "-2" added would not
        assert len(name.encode()) == 254
        imported = tmp_path / ".imported"
        imported.mkdir()
        (imported / name).write_bytes(b"first")
        archive = TestHandledArchiveIsSetAside._zip(tmp_path / "in" / name, **{"a.mp3": "a"})

        target = ingestion.move_to_imported(archive, imported, file_identity(archive))

        assert target.name.endswith("-2.zip")
        assert len(target.name.encode()) <= 255
        assert target.name.removesuffix("-2.zip") == "\u00e9" * 124  # whole characters only
        assert target.exists() and not archive.exists()
        assert (imported / name).read_bytes() == b"first"

    def test_a_name_too_long_for_the_filesystem_needs_the_operator(self) -> None:
        assert "ENAMETOOLONG" in ingestion._SET_ASIDE_NEEDS_THE_OPERATOR


class TestAnIncompleteArchiveIsKept:
    """A tar copied with a pause exactly at an entry boundary looks like a
    whole, shorter tar to libarchive. A tar (plain, or inside a gzip) is
    complete only when it ends with its end-of-archive marker (two zero blocks);
    without it the archive is not extracted and not set aside
    (``archive kept (incomplete)``) and a later attempt imports it whole.
    Deterministic: no timing is involved."""

    _ingestor = staticmethod(TestHandledArchiveIsSetAside._ingestor)

    @staticmethod
    def _tar(tmp_path: Path, names: Sequence[str]) -> tuple[bytes, int]:
        """(bytes of a complete tar, offset of the second member's header)."""
        import io

        path = tmp_path / "full.tar"
        with tarfile.open(path, "w") as tar:
            for name in names:
                data = name.encode() * 300
                info = tarfile.TarInfo(name)
                info.size = len(data)
                tar.addfile(info, io.BytesIO(data))
        with tarfile.open(path) as tar:
            boundary = tar.getmembers()[1].offset
        return path.read_bytes(), boundary

    @staticmethod
    def _members_seen(organize: MagicMock) -> list[str]:
        return sorted(Path(c.args[0]).name for c in organize.call_args_list)

    def _attempt(
        self, archive: Path, workspace: Path, organize: MagicMock, caplog: pytest.LogCaptureFixture
    ) -> ImportOutcome:
        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.INFO),
        ):
            return self._ingestor(workspace, organize).ingest(
                archive, imported_dir=archive.parent / ".imported"
            )

    @pytest.mark.parametrize(
        "cut",
        ["at_entry_boundary", "after_one_end_block", "mid_header", "mid_data"],
    )
    def test_a_tar_without_its_end_marker_is_kept_and_later_imported_whole(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture, cut: str
    ) -> None:
        data, boundary = self._tar(tmp_path, ["a.mp3", "b.mp3"])
        end = len(data.rstrip(b"\0"))
        end += -end % 512  # first end-of-archive block
        offset = {
            "at_entry_boundary": boundary,
            "after_one_end_block": end + 512,  # one zero block of the two
            "mid_header": boundary + 100,
            "mid_data": boundary + 512 + 100,
        }[cut]
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "album.tar"
        archive.write_bytes(data[:offset])
        workspace = tmp_path / "ws"
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        extract = MagicMock(side_effect=import_archive.inspect)

        with patch("app.services.import_archive.inspect", extract):
            outcome = self._attempt(archive, workspace, organize, caplog)

        assert outcome is ImportOutcome.INCOMPLETE
        assert outcome.value == "incomplete"
        assert not outcome.belongs_to_file
        extract.assert_not_called()
        organize.assert_not_called()
        assert archive.read_bytes() == data[:offset]
        assert not (folder / ".imported").exists()
        assert not workspace.exists() or list(workspace.iterdir()) == []
        kept = [r.getMessage() for r in caplog.records if "album.tar" in r.getMessage()]
        # Named relative to its import folder, never by its full path.
        assert kept == ["archive kept: album.tar of user None (incomplete)"]

        # The writer resumes; the next attempt (modify event or scan) imports it whole.
        with open(archive, "ab") as f:
            f.write(data[offset:])
        assert self._attempt(archive, workspace, organize, caplog) is ImportOutcome.IMPORTED
        assert self._members_seen(organize) == ["a.mp3", "b.mp3"]
        assert not archive.exists() and not (folder / ".imported").exists()  # all imported: deleted

    def test_a_tar_with_its_end_marker_but_no_record_padding_is_complete(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        data, _ = self._tar(tmp_path, ["a.mp3", "b.mp3"])
        end = len(data.rstrip(b"\0"))
        end += -end % 512
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "album.tar"
        archive.write_bytes(data[: end + 1024])  # two zero blocks, no padding to 10 KiB
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)

        assert self._attempt(archive, tmp_path / "ws", organize, caplog) is ImportOutcome.IMPORTED
        assert self._members_seen(organize) == ["a.mp3", "b.mp3"]

    def test_a_gzip_of_a_tar_cut_at_an_entry_boundary_is_kept(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        import gzip

        data, boundary = self._tar(tmp_path, ["a.mp3", "b.mp3"])
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "album.tar.gz"
        archive.write_bytes(gzip.compress(data[:boundary]))
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)

        assert self._attempt(archive, tmp_path / "ws", organize, caplog) is ImportOutcome.INCOMPLETE
        organize.assert_not_called()
        assert archive.exists() and not (folder / ".imported").exists()

        archive.write_bytes(gzip.compress(data))
        assert self._attempt(archive, tmp_path / "ws", organize, caplog) is ImportOutcome.IMPORTED
        assert self._members_seen(organize) == ["a.mp3", "b.mp3"]

    def test_a_truncated_gzip_fails_on_its_trailer(self, tmp_path: Path) -> None:
        """Why a cut .tar.gz copy can't pass as complete: the gzip stream
        itself is short (no trailer), so libarchive refuses it."""
        import gzip

        data, _ = self._tar(tmp_path, ["a.mp3", "b.mp3"])
        whole = gzip.compress(data)
        for cut in (len(whole) - 1, len(whole) - 8, len(whole) // 2):
            archive = tmp_path / f"cut{cut}.tar.gz"
            archive.write_bytes(whole[:cut])
            organize = MagicMock(return_value=ImportOutcome.IMPORTED)
            assert (
                self._ingestor(tmp_path / "ws", organize).ingest(
                    archive, imported_dir=tmp_path / ".imported"
                )
                is ImportOutcome.REFUSED
            )
            organize.assert_not_called()

    def test_a_zip_cut_at_a_member_boundary_fails_without_its_central_directory(
        self, tmp_path: Path
    ) -> None:
        """Why a cut .zip copy can't pass as complete: libarchive reads a zip
        through its central directory, written last; without it the zip fails
        to extract (refused, kept). A zip whose central directory is whole
        lists every member, so nothing can be lost. (The shared ZIP
        inspection reads it, and refuses it as invalid.)"""
        whole = tmp_path / "whole.zip"
        with zipfile.ZipFile(whole, "w") as z:
            z.writestr("a.mp3", "a" * 3000)
            z.writestr("b.mp3", "b" * 3000)
        with zipfile.ZipFile(whole) as z:
            boundary = z.infolist()[1].header_offset
        data = whole.read_bytes()
        central = data.find(b"PK\x01\x02")
        for cut in (boundary, central):
            archive = tmp_path / f"cut{cut}.zip"
            archive.write_bytes(data[:cut])
            organize = MagicMock(return_value=ImportOutcome.IMPORTED)
            assert (
                self._ingestor(tmp_path / "ws", organize).ingest(
                    archive, imported_dir=tmp_path / ".imported"
                )
                is ImportOutcome.REFUSED
            )
            organize.assert_not_called()


class TestAnIncompleteRarIsKept:
    """The same rule for RAR: libarchive reads a RAR (RAR5 and RAR 2.9-4.x) cut
    at a member boundary as a shorter archive, and one without its
    end-of-archive header as complete. A RAR is complete only when its headers
    walk to the end-of-archive header."""

    _attempt = TestAnIncompleteArchiveIsKept._attempt
    _members_seen = staticmethod(TestAnIncompleteArchiveIsKept._members_seen)
    _ingestor = staticmethod(TestHandledArchiveIsSetAside._ingestor)

    _MEMBERS: ClassVar = [("a.mp3", b"a" * 3000), ("b.mp3", b"b" * 3000)]

    @pytest.mark.parametrize("build", [_rar5, _rar4], ids=["rar5", "rar4"])
    @pytest.mark.parametrize("cut", ["at_member_boundary", "without_end_header", "mid_member"])
    def test_a_rar_without_its_end_header_is_kept_and_later_imported_whole(
        self,
        tmp_path: Path,
        caplog: pytest.LogCaptureFixture,
        build: Callable[[Members], tuple[bytes, list[int], int]],
        cut: str,
    ) -> None:
        data, offsets, end = build(self._MEMBERS)
        offset = {
            "at_member_boundary": offsets[1],
            "without_end_header": end,
            "mid_member": offsets[1] + 100,
        }[cut]
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "album.rar"
        archive.write_bytes(data[:offset])
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        extract = MagicMock(side_effect=import_archive.inspect)

        with patch("app.services.import_archive.inspect", extract):
            outcome = self._attempt(archive, tmp_path / "ws", organize, caplog)

        assert outcome is ImportOutcome.INCOMPLETE
        extract.assert_not_called()
        organize.assert_not_called()
        assert archive.read_bytes() == data[:offset]
        assert not (folder / ".imported").exists()

        with open(archive, "ab") as f:
            f.write(data[offset:])
        assert self._attempt(archive, tmp_path / "ws", organize, caplog) is ImportOutcome.IMPORTED
        assert self._members_seen(organize) == ["a.mp3", "b.mp3"]
        assert not archive.exists() and not (folder / ".imported").exists()  # all imported: deleted

    def test_a_file_named_rar_that_is_not_one_is_refused(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "album.rar"
        archive.write_bytes(b"not a rar at all" * 10)
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)

        assert self._attempt(archive, tmp_path / "ws", organize, caplog) is ImportOutcome.REFUSED
        assert archive.exists()


class TestAHugeRarCompletenessCheckIsBounded:
    """The RAR walk has the same two bounds as the tar walk: it asks
    ``should_stop`` every 1,024 headers (incomplete: tried again later) and
    gives up past ``max_headers`` (complete: the inspection refuses it by its
    header count)."""

    _HEADERS = 5000

    @staticmethod
    def _rar5_without_end_header(count: int) -> bytes:
        # crc (4) + header size 2 + type 1 (main) + flags 0: the smallest header.
        return b"Rar!\x1a\x07\x01\x00" + (b"\0\0\0\0\x02\x01\x00") * count

    @staticmethod
    def _rar4_without_end_header(count: int) -> bytes:
        # crc (2) + type 0x73 + flags (2) + header size 7: the smallest block.
        return b"Rar!\x1a\x07\x00" + (b"\0\0\x73\0\0\x07\0") * count

    @pytest.mark.parametrize(
        "build",
        [_rar5_without_end_header.__func__, _rar4_without_end_header.__func__],
        ids=["rar5", "rar4"],
    )
    def test_a_stop_request_ends_the_walk_as_incomplete(
        self, tmp_path: Path, build: Callable[[int], bytes]
    ) -> None:
        archive = tmp_path / "huge.rar"
        archive.write_bytes(build(self._HEADERS))
        calls: list[int] = []

        def should_stop() -> bool:
            calls.append(1)
            return len(calls) > 1

        assert ingestion.archive_is_complete(archive, should_stop=should_stop) is False
        assert calls  # asked at all
        assert len(calls) == 2  # and the second ask ends the walk

    @pytest.mark.parametrize(
        "build",
        [_rar5_without_end_header.__func__, _rar4_without_end_header.__func__],
        ids=["rar5", "rar4"],
    )
    def test_past_the_header_cap_the_archive_counts_as_complete(
        self, tmp_path: Path, build: Callable[[int], bytes]
    ) -> None:
        archive = tmp_path / "huge.rar"
        archive.write_bytes(build(self._HEADERS))

        assert ingestion.archive_is_complete(archive) is False  # no bound: walks to EOF, cut
        assert ingestion.archive_is_complete(archive, max_headers=100) is True


class TestTheCompletenessCheckOnMalformedArchives:
    """The check reads sizes from a file that may be corrupt or crafted (a
    friend can drop anything into their import folder). It never allocates what
    a header claims beyond a small fixed bound, and it never raises: a malformed
    archive is answered like any invalid one, kept where it is (not imported,
    not set aside) with an outcome."""

    _attempt = TestAnIncompleteArchiveIsKept._attempt
    _ingestor = staticmethod(TestHandledArchiveIsSetAside._ingestor)

    @staticmethod
    def _rar5_with_first_header_size(size_vint: bytes) -> bytes:
        return b"Rar!\x1a\x07\x01\x00" + b"\0\0\0\0" + size_vint

    @staticmethod
    def _assert_kept(archive: Path, before: bytes, outcome: ImportOutcome) -> None:
        assert outcome is not ImportOutcome.IMPORTED
        assert archive.read_bytes() == before
        assert not (archive.parent / ".imported").exists()

    def test_a_rar_header_claiming_a_huge_size_is_not_read_into_memory(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        import tracemalloc

        claimed = 64 * 1024 * 1024
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "huge.rar"
        archive.write_bytes(self._rar5_with_first_header_size(_rar_vint(claimed)))
        with open(archive, "r+b") as f:
            f.truncate(claimed + 4096)  # sparse: the claimed bytes "exist"

        tracemalloc.start()
        try:
            ingestion.archive_is_complete(archive)
            _, peak = tracemalloc.get_traced_memory()
        finally:
            tracemalloc.stop()
        assert peak < 8 * 1024 * 1024, f"the check allocated {peak} bytes"

        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        outcome = self._attempt(archive, tmp_path / "ws", organize, caplog)
        organize.assert_not_called()
        assert outcome is not ImportOutcome.IMPORTED
        assert archive.exists()
        assert not (folder / ".imported").exists()

    def test_a_rar_header_size_beyond_any_integer_does_not_raise(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "vint.rar"
        archive.write_bytes(self._rar5_with_first_header_size(b"\xff" * 9 + b"\x01") + b"x" * 64)
        before = archive.read_bytes()

        assert isinstance(ingestion.archive_is_complete(archive), bool)
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        self._assert_kept(
            archive, before, self._attempt(archive, tmp_path / "ws", organize, caplog)
        )
        organize.assert_not_called()

    @pytest.mark.parametrize("flip", [20, 25, 30, 35])
    def test_a_gzip_with_corrupt_data_does_not_raise(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture, flip: int
    ) -> None:
        import gzip
        import io

        buf = io.BytesIO()
        with tarfile.open(fileobj=buf, mode="w") as tar:
            data = (b"abcdefgh" * 3 + bytes(range(256))) * 800
            info = tarfile.TarInfo("a.mp3")
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
        raw = bytearray(gzip.compress(buf.getvalue(), mtime=0))
        raw[flip] ^= 0xFF
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "corrupt.tar.gz"
        archive.write_bytes(bytes(raw))

        assert isinstance(ingestion.archive_is_complete(archive), bool)
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        self._assert_kept(
            archive, bytes(raw), self._attempt(archive, tmp_path / "ws", organize, caplog)
        )
        organize.assert_not_called()

    def test_any_error_while_walking_the_archive_is_not_raised(self, tmp_path: Path) -> None:
        archive = tmp_path / "odd.tar"
        archive.write_bytes(bytes(1024))
        with patch.object(ingestion, "_tar_is_complete", side_effect=ValueError("odd")):
            assert isinstance(ingestion.archive_is_complete(archive), bool)


class TestMetadataProbeThatCannotStart:
    """The organizer's own ffprobe (the metadata read) failing to start is
    environmental, like the quick check's: ``tool_unavailable``, never the
    file's own refusal. An archive with such a member is kept for the next
    attempt, not set aside."""

    _zip = staticmethod(TestHandledArchiveIsSetAside._zip)
    _ingestor = staticmethod(TestHandledArchiveIsSetAside._ingestor)

    @staticmethod
    def _organizer(library: Path) -> tuple[Organizer, MagicMock]:
        from app.services import organizer

        add = MagicMock(return_value=True)
        return organizer.Organizer(
            organizer.OrganizerContext(
                music_library_dir=library,
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=add,
            )
        ), add

    @pytest.mark.parametrize("error", [BlockingIOError, PermissionError, FileNotFoundError])
    def test_the_organizer_reports_tool_unavailable(
        self, tmp_path: Path, error: type[Exception]
    ) -> None:
        song = tmp_path / "import" / "song.mp3"
        song.parent.mkdir(parents=True)
        song.write_bytes(b"audio")
        org, add = self._organizer(tmp_path / "library")

        with patch("app.services.ffmpeg_runner.subprocess.Popen", side_effect=error):
            outcome = org.organize(song)

        assert outcome is ImportOutcome.TOOL_UNAVAILABLE
        assert song.read_bytes() == b"audio"
        add.assert_not_called()

    def test_an_archive_whose_member_cannot_be_probed_is_kept(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        archive = self._zip(folder / "album.zip", **{"a.mp3": "a"})
        before = archive.read_bytes()
        org, add = self._organizer(tmp_path / "library")

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            patch("app.services.ffmpeg_runner.subprocess.Popen", side_effect=BlockingIOError),
            caplog.at_level(logging.INFO),
        ):
            outcome = self._ingestor(tmp_path / "ws", org.organize).ingest(
                archive, imported_dir=folder / ".imported"
            )

        assert outcome is ImportOutcome.TOOL_UNAVAILABLE
        assert archive.read_bytes() == before
        assert not (folder / ".imported").exists()
        add.assert_not_called()
        warnings = [r.getMessage() for r in caplog.records if "album.zip" in r.getMessage()]
        assert warnings == ["archive kept: album.zip of user None (tool_unavailable)"]


class TestAFolderSwappedForALinkDuringTheImport:
    """A folder between the import folder and a loose file is swapped for a link
    to another place after the linked-folder check (a user who can make links in
    their own import folder). The import moves only the file that was checked,
    never the one the link leads to, which may be another user's file."""

    def test_the_file_the_link_leads_to_is_not_moved(self, tmp_path: Path) -> None:
        import shutil

        from app.models.track_meta_data import TrackMetaData
        from app.services import organizer

        folder = tmp_path / "import"
        mine = folder / "a" / "x" / "song.flac"
        mine.parent.mkdir(parents=True)
        mine.write_bytes(b"mine!")
        theirs = tmp_path / "other" / "x" / "song.flac"
        theirs.parent.mkdir(parents=True)
        theirs.write_bytes(b"their")  # the same size and the same time: the same signature
        checked = os.stat(mine)
        os.utime(theirs, ns=(checked.st_atime_ns, checked.st_mtime_ns))
        library = tmp_path / "library"
        library.mkdir()
        add = MagicMock(return_value=True)
        org = organizer.Organizer(
            organizer.OrganizerContext(
                music_library_dir=library,
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=add,
            )
        )
        swaps = []

        def probe(file_path: Path) -> TrackMetaData:
            if not swaps:  # on its first call, after the check: a/x becomes a link to other/x
                swaps.append(file_path)
                shutil.rmtree(folder / "a" / "x")
                (folder / "a" / "x").symlink_to(theirs.parent, target_is_directory=True)
            return TrackMetaData(duration=1.0, artist="artist")

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            patch("app.services.organizer.get_track_metadata", side_effect=probe),
        ):
            outcome = TestHandledArchiveIsSetAside._ingestor(tmp_path / "ws", org.organize).ingest(
                folder / "a" / "x" / "song.flac", imported_dir=folder / ".imported"
            )

        assert swaps
        assert outcome is ImportOutcome.CHANGED
        assert theirs.read_bytes() == b"their"
        assert [p for p in library.rglob("*") if p.is_file()] == []
        add.assert_not_called()

    @pytest.mark.parametrize("swapped_by", ["probe", "hash"])
    def test_a_folder_renamed_and_replaced_by_a_link_is_not_imported(
        self, tmp_path: Path, swapped_by: str
    ) -> None:
        """The user's folder is kept whole under another name, so the file the
        ingest opened is still there; the path now leads to another file."""
        from app.models.track_meta_data import TrackMetaData
        from app.services import organizer

        folder = tmp_path / "import"
        mine = folder / "a" / "x" / "song.flac"
        mine.parent.mkdir(parents=True)
        mine.write_bytes(b"mine!")
        theirs = tmp_path / "other" / "x" / "song.flac"
        theirs.parent.mkdir(parents=True)
        theirs.write_bytes(b"their")
        library = tmp_path / "library"
        library.mkdir()
        swaps = []

        def swap() -> None:
            if not swaps:  # a/x is renamed to a/y, and a/x becomes a link to other/x
                swaps.append(True)
                (folder / "a" / "x").rename(folder / "a" / "y")
                (folder / "a" / "x").symlink_to(theirs.parent, target_is_directory=True)

        def probe(file_path: Path) -> TrackMetaData:
            if swapped_by == "probe":
                swap()
            return TrackMetaData(duration=1.0, artist="artist")

        hashed = []

        def compute_identity(path: Path, codec: str | None) -> None:
            hashed.append(path)
            if swapped_by == "hash":
                swap()
            return

        add = MagicMock(return_value=True)
        org = organizer.Organizer(
            organizer.OrganizerContext(
                music_library_dir=library,
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=add,
                compute_identity=compute_identity,
            )
        )

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            patch("app.services.organizer.get_track_metadata", side_effect=probe),
        ):
            outcome = TestHandledArchiveIsSetAside._ingestor(tmp_path / "ws", org.organize).ingest(
                folder / "a" / "x" / "song.flac", imported_dir=folder / ".imported"
            )

        assert swaps
        assert outcome is ImportOutcome.CHANGED
        add.assert_not_called()
        assert [p for p in library.rglob("*") if p.is_file()] == []
        assert (folder / "a" / "y" / "song.flac").read_bytes() == b"mine!"
        assert theirs.read_bytes() == b"their"
        if swapped_by == "probe":  # stopped before the hash reads the other file
            assert hashed == []

    def test_a_folder_that_cannot_be_opened_for_lack_of_permission_is_tried_again(
        self, tmp_path: Path
    ) -> None:
        import errno

        folder = tmp_path / "import"
        song = folder / "a" / "song.flac"
        song.parent.mkdir(parents=True)
        song.write_bytes(b"mine!")
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            patch.object(
                ingestion,
                "_open_own_folder",
                side_effect=PermissionError(errno.EACCES, "Permission denied"),
            ),
        ):
            outcome = TestHandledArchiveIsSetAside._ingestor(tmp_path / "ws", organize).ingest(
                song, imported_dir=folder / ".imported"
            )

        assert outcome is ImportOutcome.MOVE_FAILED
        organize.assert_not_called()


class TestAnArchiveFolderSwappedForALinkDuringTheImport:
    """A folder between the import folder and an archive is renamed and replaced
    by a link to another place after the linked-folder check. The archive the
    link leads to (which may be another user's) is not unpacked, imported,
    deleted or set aside in this user's .imported."""

    @pytest.mark.parametrize("member_imports", [True, False])
    def test_the_archive_the_link_leads_to_is_not_read_or_removed(
        self, tmp_path: Path, member_imports: bool
    ) -> None:
        from app.models.track_meta_data import TrackMetaData
        from app.services import organizer

        folder = tmp_path / "import"
        mine = TestHandledArchiveIsSetAside._zip(
            folder / "a" / "x" / "album.zip", **{"mine.flac": "mine!"}
        )
        mine_bytes = mine.read_bytes()
        theirs = TestHandledArchiveIsSetAside._zip(
            tmp_path / "other" / "x" / "album.zip", **{"theirs.flac": "their"}
        )
        theirs_bytes = theirs.read_bytes()
        library = tmp_path / "library"
        library.mkdir()
        add = MagicMock(return_value=True)
        org = organizer.Organizer(
            organizer.OrganizerContext(
                music_library_dir=library,
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=add,
            )
        )
        real_check = ingestion._under_a_linked_folder
        swaps = []

        def check_then_swap(path: Path, import_folder: Path) -> Path | None:
            answer = real_check(path, import_folder)
            if not swaps:  # after the check: a/x becomes a/y, and a/x a link to other/x
                swaps.append(True)
                (folder / "a" / "x").rename(folder / "a" / "y")
                (folder / "a" / "x").symlink_to(theirs.parent, target_is_directory=True)
            return answer

        metadata = TrackMetaData(duration=1.0, artist="artist") if member_imports else None
        with (
            patch.object(ingestion, "_under_a_linked_folder", side_effect=check_then_swap),
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            patch("app.services.organizer.get_track_metadata", return_value=metadata),
        ):
            outcome = TestHandledArchiveIsSetAside._ingestor(tmp_path / "ws", org.organize).ingest(
                folder / "a" / "x" / "album.zip", imported_dir=folder / ".imported"
            )

        assert swaps
        assert outcome is not ImportOutcome.IMPORTED
        assert theirs.read_bytes() == theirs_bytes
        add.assert_not_called()
        assert [p for p in library.rglob("*") if p.is_file()] == []
        assert not (folder / ".imported" / "album.zip").exists()
        assert (folder / "a" / "y" / "album.zip").read_bytes() == mine_bytes


class TestAFolderSwappedForALinkBeforeTheMoveBack:
    """The file is already in the library when the catalog write fails, and a
    folder between the import folder and the file's old place has been swapped
    for a link to another place. The move back puts the file into the folder it
    came from, never where the link leads (which may be another user's import
    folder, whose watcher would import it)."""

    @staticmethod
    def _arrange(tmp_path: Path, add: MagicMock) -> tuple[Path, Path, Path, Organizer]:
        from app.services import organizer

        folder = tmp_path / "import"
        mine = folder / "a" / "x" / "song.flac"
        mine.parent.mkdir(parents=True)
        mine.write_bytes(b"mine!")
        other = tmp_path / "other" / "x"
        other.mkdir(parents=True)
        library = tmp_path / "library"
        library.mkdir()
        org = organizer.Organizer(
            organizer.OrganizerContext(
                music_library_dir=library,
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=add,
            )
        )
        return folder, other, library, org

    @staticmethod
    def _swap(folder: Path, other: Path) -> None:
        (folder / "a" / "x").rename(folder / "a" / "y")
        (folder / "a" / "x").symlink_to(other, target_is_directory=True)

    @staticmethod
    def _import(tmp_path: Path, folder: Path, org: Organizer) -> ImportOutcome:
        from app.models.track_meta_data import TrackMetaData

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            patch(
                "app.services.organizer.get_track_metadata",
                return_value=TrackMetaData(duration=1.0, artist="artist"),
            ),
        ):
            return TestHandledArchiveIsSetAside._ingestor(tmp_path / "ws", org.organize).ingest(
                folder / "a" / "x" / "song.flac", imported_dir=folder / ".imported"
            )

    def test_a_row_not_added_puts_the_file_back_into_its_own_folder(self, tmp_path: Path) -> None:
        add = MagicMock(return_value=False)
        folder, other, library, org = self._arrange(tmp_path, add)
        add.side_effect = lambda track: (self._swap(folder, other), False)[1]

        outcome = self._import(tmp_path, folder, org)

        assert add.call_count == 1
        assert outcome is ImportOutcome.DATABASE_ERROR
        assert not (other / "song.flac").exists()
        assert (folder / "a" / "y" / "song.flac").read_bytes() == b"mine!"
        assert [p for p in library.rglob("*") if p.is_file()] == []

    def test_a_path_taken_puts_the_file_back_into_its_own_folder_and_stops(
        self, tmp_path: Path
    ) -> None:
        from app.database.core import TrackPathTaken

        calls = []

        def add_once_taken(track: Track) -> bool:
            calls.append(track)
            if len(calls) == 1:
                self._swap(folder, other)
                raise TrackPathTaken()
            return True

        folder, other, _library, org = self._arrange(
            tmp_path, MagicMock(side_effect=add_once_taken)
        )

        outcome = self._import(tmp_path, folder, org)

        assert list(other.iterdir()) == []
        assert outcome is ImportOutcome.CHANGED  # the path now leads elsewhere: not tried again
        assert len(calls) == 1 and (folder / "a" / "y" / "song.flac").read_bytes() == b"mine!"


class TestTheCompletenessCheckIsBounded:
    """The tar completeness check runs before the inspection. It must not
    decompress more than the ratio allows, it stops when the server stops, and
    an archive refused before (unchanged) is not checked again."""

    @staticmethod
    def _tar_of_zeros(size: int, *, end_marker: bool) -> bytes:

        info = tarfile.TarInfo("zeros.txt")
        info.size = size
        data = info.tobuf(format=tarfile.USTAR_FORMAT) + bytes(size) + bytes(-size % 512)
        return data + (bytes(1024) if end_marker else b"")

    class _Counting(io.BytesIO):
        def __init__(self, data: bytes) -> None:
            super().__init__(data)
            self.read_bytes = 0

        def read(self, n: int | None = -1, /) -> bytes:
            block = super().read(n)
            self.read_bytes += len(block)
            return block

    def test_the_walk_stops_at_the_byte_budget_and_lets_the_inspection_decide(self) -> None:
        f = self._Counting(self._tar_of_zeros(8 * 1024 * 1024, end_marker=False))

        assert ingestion._tar_is_complete(f, max_bytes=1024 * 1024) is True
        assert f.read_bytes <= 2 * 1024 * 1024 + 512

    def test_without_a_budget_the_walk_reads_to_the_end(self) -> None:
        f = self._Counting(self._tar_of_zeros(3 * 1024 * 1024, end_marker=False))

        assert ingestion._tar_is_complete(f) is False
        assert f.read_bytes >= 3 * 1024 * 1024

    def test_the_walk_stops_when_the_server_stops(self) -> None:
        f = self._Counting(self._tar_of_zeros(8 * 1024 * 1024, end_marker=True))

        assert ingestion._tar_is_complete(f, should_stop=lambda: True) is False
        assert f.read_bytes <= 1024 * 1024 + 512

    @staticmethod
    def _ingestor(
        workspace: Path, organize: Callable[[Path], ImportOutcome | bool] | None = None
    ) -> Ingestor:
        from app.services.import_archive import ArchiveUnpacker

        return ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=workspace,
                organize_function=organize or MagicMock(),
                archives=ArchiveUnpacker(owner_id=1, ledger=None, limits=tiny_limits),
            )
        )

    def test_a_gzip_bomb_still_being_copied_is_refused_by_its_ratio(self, tmp_path: Path) -> None:
        """Without the budget the walk would inflate it all and call it
        incomplete (kept, and inflated again at every start)."""
        import gzip

        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "bomb.tar.gz"
        archive.write_bytes(gzip.compress(self._tar_of_zeros(4 * 1024 * 1024, end_marker=False)))

        assert (
            self._ingestor(tmp_path / "ws").ingest(archive, imported_dir=folder / ".imported")
            is ImportOutcome.REFUSED
        )

    def test_an_unchanged_refused_archive_is_not_checked_for_completeness_again(
        self, tmp_path: Path
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        archive = folder / "five.tar"
        with tarfile.open(archive, "w") as t:
            import io

            for i in range(9):  # tiny_limits: at most 8 entries
                info = tarfile.TarInfo(f"{i}.mp3")
                info.size = 3
                t.addfile(info, io.BytesIO(b"abc"))
        ingestor = self._ingestor(tmp_path / "ws")
        check = MagicMock(side_effect=ingestion.archive_is_complete)

        with patch("app.services.ingestion.archive_is_complete", check):
            assert (
                ingestor.ingest(archive, imported_dir=folder / ".imported") is ImportOutcome.REFUSED
            )
            assert (
                ingestor.ingest(archive, imported_dir=folder / ".imported") is ImportOutcome.REFUSED
            )

        assert check.call_count == 1


def test_the_completeness_walk_caps_the_number_of_headers() -> None:
    """Without the cap, 2M empty headers took 7.8 s."""
    raw = b"".join(
        tarfile.TarInfo(f"{i}.txt").tobuf(format=tarfile.USTAR_FORMAT) for i in range(100)
    )
    f = TestTheCompletenessCheckIsBounded._Counting(raw)

    assert ingestion._tar_is_complete(f, max_headers=10) is True
    assert f.read_bytes <= 11 * 512


# --- the two ingest probes are bounded, and a stop ends them ----------


class TestTheIngestProbesAreBounded:
    """A probe that never answers: each ingest probe runs under the shared
    probe bound and its time-out comes back as "unreadable for now"
    (TOOL_UNAVAILABLE, environmental: the file stays for the next scan), never
    as the file's own refusal. The pipeline hands both probes the identity
    registry, so closing it at shutdown kills a probe as it starts, and the
    killed probe is again "unreadable for now"."""

    # Distinctive, so the recorded bound can only have come from the shared one.
    SHARED_BOUND_S = 0.417

    @pytest.fixture(autouse=True)
    def _song(self, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
        self.monkeypatch = monkeypatch
        self.song = tmp_path / "import" / "song.mp3"
        self.song.parent.mkdir(parents=True)
        self.song.write_bytes(b"audio")

    def _pipeline(
        self, tmp_path: Path, db: OwnedTestDatabase, registry: FfmpegProcessRegistry | None = None
    ) -> tuple[Organizer, Ingestor]:
        from app.services.cover_art_manager import CoverArtContext, CoverArtManager
        from app.services.pipeline import make_pipeline

        manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
        organizer, ingestor = make_pipeline(
            db.get_user(db.owner_id),
            database=db,
            cover_art_manager=manager,
            music_library_dir=tmp_path / "music",
            workspace_root=tmp_path / "workspace",
            identity_registry=registry,
        )
        return organizer, ingestor

    def _timing_out(self, module: ModuleType) -> CaptureRunner:
        from app.services import audio_identity
        from app.services.ffmpeg_runner import CaptureTimeout
        from tests.tool_stand_ins import CaptureRunner

        self.monkeypatch.setattr(audio_identity, "PROBE_TIMEOUT_S", self.SHARED_BOUND_S)
        runner = CaptureRunner({"ffprobe": CaptureTimeout("ffprobe timed out")})
        self.monkeypatch.setattr(module, "run_capture", runner)
        return runner

    def _killed_on_arrival(
        self, module: ModuleType, registry: FfmpegProcessRegistry
    ) -> CaptureRunner:
        """The probe as a closed registry ends it: the child it starts is
        registered under the probe's job id and killed on arrival."""
        import signal
        import types

        from app.services import ffmpeg_runner
        from tests.tool_stand_ins import CaptureRunner

        runner = CaptureRunner({"ffprobe": CaptureResult(-signal.SIGKILL, b"", "")})
        kills = []
        self.monkeypatch.setattr(
            ffmpeg_runner.os, "killpg", lambda pid, sig: kills.append((pid, sig))
        )

        def run(cmd: list[str], **kwargs: object) -> CaptureResult:
            options = kwargs["options"]
            assert isinstance(options, ToolOptions) and options.registry is registry
            assert options.job_id is not None
            child = types.SimpleNamespace(pid=48151)
            try:
                # Reason: a stand-in child is registered where a real Popen is expected
                registry.register(options.job_id, child)  # pyright: ignore[reportArgumentType]
                assert kills == [(48151, signal.SIGKILL)]
            finally:
                registry.discard(options.job_id)
            return runner(cmd, **kwargs)

        self.monkeypatch.setattr(module, "run_capture", run)
        return runner

    def test_a_hung_quick_check_is_unavailable_for_now_within_the_bound(self) -> None:
        runner = self._timing_out(ingestion)
        with pytest.raises(ingestion.ProbeUnavailable) as raised:
            ingestion.does_music_pass_quick_check(self.song)

        assert [call["timeout_s"] for _, call in runner.calls] == [self.SHARED_BOUND_S]
        assert "not found" not in str(raised.value)

    def test_a_hung_metadata_probe_leaves_the_file_for_the_next_scan(
        self, tmp_path: Path, db: OwnedTestDatabase
    ) -> None:
        from app.services import metadata

        runner = self._timing_out(metadata)
        organizer, _ = self._pipeline(tmp_path, db)
        outcome = organizer.organize(self.song)

        assert [call["timeout_s"] for _, call in runner.calls] == [self.SHARED_BOUND_S]
        assert outcome is ImportOutcome.TOOL_UNAVAILABLE
        assert self.song.read_bytes() == b"audio"
        assert db.get_tracks(owner_id=db.owner_id) == []

    def test_a_closed_registry_ends_the_quick_check_without_waiting_out_the_bound(
        self, tmp_path: Path, db: OwnedTestDatabase
    ) -> None:
        from app.services.ffmpeg_runner import FfmpegProcessRegistry

        registry = FfmpegProcessRegistry()
        registry.close()  # shutdown: every probe started from now on is killed
        runner = self._killed_on_arrival(ingestion, registry)
        _, ingestor = self._pipeline(tmp_path, db, registry)
        outcome = ingestor.ingest(self.song, imported_dir=self.song.parent / ".imported")

        assert len(runner.calls) == 1
        assert outcome is ImportOutcome.TOOL_UNAVAILABLE
        assert self.song.read_bytes() == b"audio"

    def test_a_closed_registry_ends_the_metadata_probe_without_waiting_out_the_bound(
        self, tmp_path: Path, db: OwnedTestDatabase
    ) -> None:
        from app.services import metadata
        from app.services.ffmpeg_runner import FfmpegProcessRegistry

        registry = FfmpegProcessRegistry()
        registry.close()
        runner = self._killed_on_arrival(metadata, registry)
        organizer, _ = self._pipeline(tmp_path, db, registry)
        outcome = organizer.organize(self.song)

        assert len(runner.calls) == 1
        assert outcome is ImportOutcome.TOOL_UNAVAILABLE
        assert self.song.read_bytes() == b"audio"
        assert db.get_tracks(owner_id=db.owner_id) == []


# --- an archive takes an unpack slot first, then one pool slot -----------------


class _CountedSlots(threading.BoundedSemaphore):
    """The semaphore of the shared unpack slots, counting how many are held."""

    def __init__(self, n: int) -> None:
        super().__init__(n)
        self.held = 0

    def acquire(self, blocking: bool = True, timeout: float | None = None) -> bool:
        got = super().acquire(blocking, timeout)
        if got:
            self.held += 1
        return got

    def release(self, n: int = 1) -> None:
        self.held -= n
        super().release(n)


class TestAnArchiveTakesAnUnpackSlotThenOnePoolSlot:
    """An unpack slot is always taken with no pool slot held; the pool slot
    is then held from the inspection to the last member, and a waiting
    archive reserves nothing and unpacks nothing."""

    @pytest.fixture(autouse=True)
    def _slots(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self.unpack_slots = _CountedSlots(upload_zip.CONCURRENT_UNPACKS)
        monkeypatch.setattr(upload_zip, "unpack_slots", upload_zip.UnpackSlots(self.unpack_slots))
        monkeypatch.setattr(import_archive, "_SLOT_POLL_S", 0.01)
        monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)
        self.monkeypatch = monkeypatch

    def _ingestor(
        self,
        db: OwnedTestDatabase,
        tmp_path: Path,
        pool: WorkPool | None,
        organize: Callable[[Path], ImportOutcome | bool],
        should_stop: Callable[[], bool] = lambda: False,
    ) -> Ingestor:
        from tests.owned_database import add_test_user
        from tests.upload_zip_fixtures import LedgerSpy, make_ledger

        self.db = db
        owner = add_test_user(db, "sam")
        self.ledger = LedgerSpy(make_ledger(db, tmp_path))
        self.workspace = tmp_path / "workspace" / f"u{owner}"
        return ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=self.workspace,
                organize_function=organize,
                should_stop=should_stop,
                archives=import_archive.ArchiveUnpacker(
                    owner_id=owner, ledger=self.ledger, limits=tiny_limits
                ),
                pool=pool,
            )
        )

    @staticmethod
    def _archive(tmp_path: Path, *names: str) -> Path:
        folder = tmp_path / "import"
        folder.mkdir(parents=True, exist_ok=True)
        path = folder / "album.zip"
        with zipfile.ZipFile(path, "w") as z:
            for name in names:
                z.writestr(name, f"audio of {name}")
        return path

    def _reservations(self) -> list[dict]:
        from tests.identity_worker_fixtures import sql

        return sql(self.db, "SELECT owner_id, purpose, bytes FROM storage_reservations")

    def _left_untouched(self, archive: Path, before: bytes, organize: MagicMock) -> None:
        assert archive.read_bytes() == before
        assert not (archive.parent / ".imported").exists()
        organize.assert_not_called()
        assert not self.workspace.exists() or list(self.workspace.iterdir()) == []
        assert self.ledger.reserves == [] and self._reservations() == []
        assert self.unpack_slots.held == 0

    def _reweighs(self) -> list[int]:
        asked = []
        real = Slot.reweigh

        def reweigh(
            slot: Slot,
            slots: int,
            *,
            should_stop: Callable[[], bool],
            between: Callable[[Callable[[], bool]], bool] | None = None,
            level: WorkLevel | None = None,
        ) -> bool:
            asked.append(slots)
            return real(slot, slots, should_stop=should_stop, between=between, level=level)

        self.monkeypatch.setattr(Slot, "reweigh", reweigh)
        return asked

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_the_unpack_slot_comes_first_and_the_pool_slot_lasts_to_the_last_member(
        self, db: OwnedTestDatabase, tmp_path: Path, hard_max: int
    ) -> None:
        pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
        seen = []

        def note(what: str) -> None:
            seen.append((what, self.unpack_slots.held, pool.running))

        real_complete, real_inspect = ingestion.archive_is_complete, import_archive.inspect
        self.monkeypatch.setattr(
            ingestion,
            "archive_is_complete",
            lambda *a, **k: note("complete") or real_complete(*a, **k),
        )
        self.monkeypatch.setattr(
            import_archive, "inspect", lambda *a, **k: note("inspect") or real_inspect(*a, **k)
        )
        organize = MagicMock(
            side_effect=lambda path: note(Path(path).name) or ImportOutcome.IMPORTED
        )
        archive = self._archive(tmp_path, "a.mp3", "b.mp3")

        outcome = self._ingestor(db, tmp_path, pool, organize).ingest(
            archive, imported_dir=archive.parent / ".imported"
        )

        assert outcome is ImportOutcome.IMPORTED
        # (step, unpack slots held, pool slots held)
        assert seen == [("complete", 1, 0), ("inspect", 1, 1), ("a.mp3", 0, 1), ("b.mp3", 0, 1)]
        assert (self.unpack_slots.held, pool.running) == (0, 0)
        assert not archive.exists()

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_a_third_archive_holds_no_pool_slot_while_both_unpack_slots_are_taken(
        self, db: OwnedTestDatabase, tmp_path: Path, hard_max: int
    ) -> None:
        pool = WorkPool(
            hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock(), stop_poll_s=0.01
        )
        waits = []

        def should_stop() -> bool:
            waits.append((pool.running, len(self.ledger.reserves)))
            return len(waits) >= 3

        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        archive = self._archive(tmp_path, "a.mp3")
        before = archive.read_bytes()
        ingestor = self._ingestor(db, tmp_path, pool, organize, should_stop)
        for _ in range(upload_zip.CONCURRENT_UNPACKS):  # the other two archives' slots
            assert self.unpack_slots.acquire(blocking=False)
        try:
            outcome = ingestor.ingest(archive, imported_dir=archive.parent / ".imported")
        finally:
            for _ in range(upload_zip.CONCURRENT_UNPACKS):
                self.unpack_slots.release()

        assert outcome is ImportOutcome.STOPPED
        assert len(waits) == 3 and set(waits) == {(0, 0)}  # no pool slot, no reservation
        assert pool.running == 0
        self._left_untouched(archive, before, organize)

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_a_stop_while_waiting_for_the_pool_slot_leaves_the_archive_with_nothing_reserved(
        self, db: OwnedTestDatabase, tmp_path: Path, hard_max: int
    ) -> None:
        from app.services.work_pool import WorkLevel, WorkPool

        # A budget of one, so the other job's slot leaves none, at either hard maximum.
        pool = WorkPool(hard_maximum=hard_max, base_budget=1, clock=_PoolClock(), stop_poll_s=0.01)
        other = acquire_on_own_thread(
            pool, WorkLevel.BULK, source="import_folder", should_stop=lambda: False
        )
        waits = []

        def should_stop() -> bool:
            waits.append((self.unpack_slots.held, len(self.ledger.reserves)))
            return len(waits) >= 3

        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        archive = self._archive(tmp_path, "a.mp3")
        before = archive.read_bytes()

        outcome = self._ingestor(db, tmp_path, pool, organize, should_stop).ingest(
            archive, imported_dir=archive.parent / ".imported"
        )

        assert outcome is ImportOutcome.STOPPED
        assert waits and set(waits) == {(1, 0)}  # waiting under the unpack slot, nothing reserved
        assert pool.running == 1  # the other job's slot only
        self._left_untouched(archive, before, organize)
        other.release(finished=True)

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    @pytest.mark.parametrize("wide", ["b.flac", "b.m4a"])
    def test_a_wide_member_reweighs_the_slot_once_to_three(
        self, db: OwnedTestDatabase, tmp_path: Path, wide: str, hard_max: int
    ) -> None:
        from app.services.work_pool import WIDE_DECODE_SLOTS, WorkPool

        asked = self._reweighs()
        pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
        held = {}
        organize = MagicMock(
            side_effect=lambda path: (
                held.setdefault(Path(path).name, pool.running) and ImportOutcome.IMPORTED
            )
        )
        archive = self._archive(tmp_path, "a.mp3", wide, "c.flac", "d.mp3")

        outcome = self._ingestor(db, tmp_path, pool, organize).ingest(
            archive, imported_dir=archive.parent / ".imported"
        )

        assert outcome is ImportOutcome.IMPORTED
        assert asked == [WIDE_DECODE_SLOTS]
        assert held == {"a.mp3": 3, wide: 3, "c.flac": 3, "d.mp3": 3}
        assert pool.running == 0

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_a_stop_between_members_leaves_the_archive_and_the_next_attempt_unpacks_it_again(
        self, db: OwnedTestDatabase, tmp_path: Path, hard_max: int
    ) -> None:
        pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
        stop = []
        inspected = []
        real_inspect = import_archive.inspect
        self.monkeypatch.setattr(
            import_archive, "inspect", lambda *a, **k: inspected.append(1) or real_inspect(*a, **k)
        )

        def organize(path: Path) -> ImportOutcome:
            if not inspected[1:]:  # the first attempt stops after its first member
                stop.append(True)
            return ImportOutcome.IMPORTED

        organize = MagicMock(side_effect=organize)
        archive = self._archive(tmp_path, "a.mp3", "b.mp3")
        before = archive.read_bytes()
        ingestor = self._ingestor(db, tmp_path, pool, organize, should_stop=lambda: bool(stop))

        first = ingestor.ingest(archive, imported_dir=archive.parent / ".imported")

        assert first is ImportOutcome.STOPPED
        assert archive.read_bytes() == before
        assert [Path(c.args[0]).name for c in organize.call_args_list] == ["a.mp3"]
        assert list(self.workspace.iterdir()) == []
        assert self._reservations() == []
        assert (self.unpack_slots.held, pool.running) == (0, 0)

        stop.clear()
        again = ingestor.ingest(archive, imported_dir=archive.parent / ".imported")

        assert again is ImportOutcome.IMPORTED
        assert len(inspected) == 2
        assert [Path(c.args[0]).name for c in organize.call_args_list] == [
            "a.mp3",
            "a.mp3",
            "b.mp3",
        ]
        assert (self.unpack_slots.held, pool.running) == (0, 0)

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_a_members_probes_run_under_the_archives_slot_at_low_priority(
        self, db: OwnedTestDatabase, tmp_path: Path, hard_max: int
    ) -> None:
        from app.services import metadata
        from app.services.work_pool import WorkLevel, WorkPool

        pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
        seen = []

        def record(what: str) -> None:
            with metadata.probe_registration() as options:
                seen.append((what, options.held, options.low_priority))

        self.monkeypatch.setattr(
            ingestion, "does_music_pass_quick_check", lambda path: record("quick check") or True
        )
        organize = MagicMock(side_effect=lambda path: record("probe") or ImportOutcome.IMPORTED)
        archive = self._archive(tmp_path, "a.mp3", "b.mp3")

        outcome = self._ingestor(db, tmp_path, pool, organize).ingest(
            archive, imported_dir=archive.parent / ".imported"
        )

        assert outcome is ImportOutcome.IMPORTED
        assert [(what, low) for what, _, low in seen] == [
            ("quick check", True),
            ("probe", True),
        ] * 2
        held = {slot for _, slot, _ in seen}
        assert len(held) == 1
        slot = held.pop()
        assert slot is not None and slot.level is WorkLevel.BULK and slot.source == "import_folder"
        assert slot.released and pool.running == 0

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_through_a_pooled_watcher_the_unpack_slot_is_taken_with_no_slot_of_the_archive_held(
        self, db: OwnedTestDatabase, tmp_path: Path, hard_max: int
    ) -> None:
        from app.services import file_watcher
        from app.services.work_pool import WorkPool

        pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
        seen = []
        real_complete = ingestion.archive_is_complete
        self.monkeypatch.setattr(
            ingestion,
            "archive_is_complete",
            lambda *a, **k: (
                seen.append((self.unpack_slots.held, pool.running)) or real_complete(*a, **k)
            ),
        )
        self.monkeypatch.setattr(file_watcher, "wait_until_ready", lambda *a, **k: True)
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        archive = self._archive(tmp_path, "a.mp3")
        ingestor = self._ingestor(db, tmp_path, pool, organize)
        watcher = file_watcher.FileWatcher(
            archive.parent,
            lambda path: ingestor.ingest(path, imported_dir=archive.parent / ".imported"),
            pool=pool,
            threads=1,
            quiet_window_s=0.0,
            poll_s=0.0,
        )
        try:
            assert watcher.process_file_after_stable(archive) is True
        finally:
            watcher.executor.shutdown(wait=True)

        assert seen == [(1, 0)]  # (unpack slots held, pool slots held)
        organize.assert_called_once()
        assert not archive.exists()
        assert pool.running == 0

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    @pytest.mark.parametrize("wide", ["b.flac", "b.m4a"])
    def test_a_wide_member_reweighs_once_after_the_inspection_and_before_the_reservation(
        self, db: OwnedTestDatabase, tmp_path: Path, wide: str, hard_max: int
    ) -> None:
        from app.services import work_pool
        from app.services.work_pool import WIDE_DECODE_SLOTS, WorkPool

        pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
        seen = []
        real_inspect = import_archive.inspect
        real_reweigh: Callable[..., bool] = work_pool.Slot.reweigh
        self.monkeypatch.setattr(
            import_archive,
            "inspect",
            lambda *a, **k: seen.append("inspect") or real_inspect(*a, **k),
        )

        def reweigh(slot: Slot, slots: int, **kwargs: object) -> bool:
            seen.append(("reweigh", slots, len(self.ledger.reserves)))
            return real_reweigh(slot, slots, **kwargs)

        self.monkeypatch.setattr(work_pool.Slot, "reweigh", reweigh)
        organize = MagicMock(
            side_effect=lambda path: (
                seen.append((Path(path).name, pool.running)) or ImportOutcome.IMPORTED
            )
        )
        archive = self._archive(tmp_path, "a.mp3", wide, "c.flac")

        outcome = self._ingestor(db, tmp_path, pool, organize).ingest(
            archive, imported_dir=archive.parent / ".imported"
        )

        assert outcome is ImportOutcome.IMPORTED
        # (what, slots asked or held, reservations made so far)
        assert seen == [
            "inspect",
            ("reweigh", WIDE_DECODE_SLOTS, 0),
            ("a.mp3", WIDE_DECODE_SLOTS),
            (wide, WIDE_DECODE_SLOTS),
            ("c.flac", WIDE_DECODE_SLOTS),
        ]
        assert len(self.ledger.reserves) == 1
        assert pool.running == 0

    @pytest.mark.parametrize("hard_max", [4, 12])
    def test_a_stopped_reweigh_leaves_no_slot_of_the_archive_and_counts_no_finished_job(
        self, db: OwnedTestDatabase, tmp_path: Path, hard_max: int
    ) -> None:
        from app.services import work_pool
        from app.services.work_pool import WorkLevel, WorkPool

        # A budget of four: the other job's two slots leave too few for three, at either size.
        pool = WorkPool(hard_maximum=hard_max, base_budget=4, clock=_PoolClock(), stop_poll_s=0.01)
        other = acquire_on_own_thread(
            pool, WorkLevel.BULK, source="upload_check", slots=2, should_stop=lambda: False
        )
        waiting = []
        real_reweigh: Callable[..., bool] = work_pool.Slot.reweigh

        def reweigh(slot: Slot, slots: int, **kwargs: object) -> bool:
            waiting.append(slots)  # three cannot be granted beside the other job's two: it waits
            return real_reweigh(slot, slots, **kwargs)

        self.monkeypatch.setattr(work_pool.Slot, "reweigh", reweigh)
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        archive = self._archive(tmp_path, "a.mp3", "b.flac")
        before = archive.read_bytes()

        outcome = self._ingestor(
            db, tmp_path, pool, organize, should_stop=lambda: bool(waiting)
        ).ingest(archive, imported_dir=archive.parent / ".imported")

        assert outcome is ImportOutcome.STOPPED
        assert archive.read_bytes() == before
        assert pool.running == 2  # the other job's slots only
        other.release()
        assert pool.running == 0
        assert pool.snapshot().finished["import_folder"] == 0

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_a_stopped_archive_counts_no_finished_job_and_an_imported_one_counts_one(
        self, db: OwnedTestDatabase, tmp_path: Path, hard_max: int
    ) -> None:
        from app.services.work_pool import WorkPool

        pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
        stop = []
        organize = MagicMock(side_effect=lambda path: stop.append(True) or ImportOutcome.IMPORTED)
        archive = self._archive(tmp_path, "a.mp3", "b.mp3")
        ingestor = self._ingestor(db, tmp_path, pool, organize, should_stop=lambda: bool(stop))

        assert (
            ingestor.ingest(archive, imported_dir=archive.parent / ".imported")
            is ImportOutcome.STOPPED
        )
        assert pool.running == 0
        assert pool.snapshot().finished["import_folder"] == 0

        organize.side_effect = None
        organize.return_value = ImportOutcome.IMPORTED
        stop.clear()
        assert (
            ingestor.ingest(archive, imported_dir=archive.parent / ".imported")
            is ImportOutcome.IMPORTED
        )
        assert pool.running == 0
        assert pool.snapshot().finished["import_folder"] == 1


# --- a loose file that changed while it waited for its slot is looked at again --


@pytest.mark.parametrize("hard_max", POOL_SIZES)
@pytest.mark.parametrize("change", ["size", "mtime"])
def test_a_file_changed_while_it_waited_for_its_slot_goes_through_the_quiet_window_again(
    tmp_path: Path, change: str, hard_max: int
) -> None:
    """The file is compared, after the grant, with what its quiet window ended
    on. A difference gives the slot back and sends the file through the quiet
    window again; nothing of it is imported before."""
    from app.services.file_watcher import FileWatcher
    from app.services.work_pool import WorkPool

    folder = tmp_path / "import"
    folder.mkdir()
    song = folder / "song.mp3"
    song.write_bytes(b"first copy")
    pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
    grants = []
    real_acquire: Callable[..., Slot | None] = pool.acquire

    def acquire(*args: object, **kwargs: object) -> Slot | None:
        grants.append(pool.running)
        if len(grants) == 1:  # the file changes while this request waits
            if change == "size":
                song.write_bytes(b"the whole copy")
            else:
                st = os.stat(song)
                os.utime(song, ns=(st.st_atime_ns, st.st_mtime_ns + 10**9))
        return real_acquire(*args, **kwargs)

    pool.acquire = acquire
    handed = []

    def on_file(path: Path) -> ImportOutcome:
        handed.append((len(grants), path.read_bytes(), pool.running))
        return ImportOutcome.IMPORTED

    watcher = FileWatcher(folder, on_file, pool=pool, threads=1, quiet_window_s=0.0, poll_s=0.0)
    try:
        assert watcher.process_file_after_stable(song) is True
    finally:
        watcher.executor.shutdown(wait=True)

    expected = b"the whole copy" if change == "size" else b"first copy"
    assert grants == [0, 0]  # the first grant was given back before the second request
    assert handed == [(2, expected, 1)]  # handed over once, after the second grant only
    assert pool.running == 0
    assert song.read_bytes() == expected


class TestALeftBehindFileSaysItIsTriedAgain:
    """Under the watcher's note (its list tries the file again by itself): a loose
    file left behind by the database or a failed move gets one line, and an
    archive whose set-aside may pass says the move is tried again."""

    OWNER = 7

    @classmethod
    def _ingestor(
        cls, tmp_path: Path, organize: Callable[[Path], ImportOutcome | bool]
    ) -> ingestion.Ingestor:
        return ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=tmp_path / "workspace",
                organize_function=organize,
                archives=import_archive.ArchiveUnpacker(
                    owner_id=cls.OWNER, ledger=None, limits=tiny_limits
                ),
            )
        )

    @staticmethod
    def _under_a_note(
        ingestor: Ingestor, path: Path, imported_dir: Path
    ) -> tuple[ImportOutcome, AttemptNote]:
        from app.services.import_outcome import AttemptNote, attempt_note

        note = AttemptNote()
        token = attempt_note.set(note)
        try:
            return ingestor.ingest(path, imported_dir=imported_dir), note
        finally:
            attempt_note.reset(token)

    @staticmethod
    def _operator_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
        return [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]

    @pytest.mark.parametrize(
        "error, expected",
        [
            (sqlite3.OperationalError("database is locked"), ImportOutcome.DATABASE_ERROR),
            (OSError("disk full"), ImportOutcome.MOVE_FAILED),
        ],
    )
    def test_a_loose_file_left_behind_gets_one_line_in_its_note(
        self,
        tmp_path: Path,
        caplog: pytest.LogCaptureFixture,
        error: Exception,
        expected: ImportOutcome,
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        music_path = folder / "song.mp3"
        music_path.write_bytes(b"fake")
        svc = self._ingestor(tmp_path, MagicMock(side_effect=error))

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.INFO),
        ):
            outcome, note = self._under_a_note(svc, music_path, folder / ".imported")

        assert outcome is expected
        assert note.lines == [
            f"A file in an import folder of user {self.OWNER} was not imported now "
            f"({expected.value}); it is tried again later."
        ]
        assert self._operator_lines(caplog) == []  # the watcher's list writes it, once

    def test_the_promise_of_a_later_try_is_kept_apart_from_the_note_s_other_lines(
        self, tmp_path: Path
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        music_path = folder / "song.mp3"
        music_path.write_bytes(b"fake")
        svc = self._ingestor(
            tmp_path, MagicMock(side_effect=sqlite3.OperationalError("database is locked"))
        )

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            _outcome, note = self._under_a_note(svc, music_path, folder / ".imported")

        assert note.promises == [
            f"A file in an import folder of user {self.OWNER} was not imported "
            "now (database_error); it is tried again later."
        ]
        assert note.kept_lines() == []

    def test_an_operator_line_told_as_a_promise_is_kept_in_the_promises_too(self) -> None:
        from app.services.import_outcome import AttemptNote, attempt_note, tell_operator

        note = AttemptNote()
        token = attempt_note.set(note)
        try:
            tell_operator("a diagnostic %s", 1)
            tell_operator("a promise %s", 2, promise=True)
        finally:
            attempt_note.reset(token)

        assert (note.lines, note.promises) == (["a diagnostic 1", "a promise 2"], ["a promise 2"])

    @staticmethod
    def _own_lines(note: AttemptNote) -> list[tuple[str, str]]:
        return [(own.name, line) for own, line in note.logged_lines]

    def test_a_loose_file_without_its_tool_writes_nothing_at_once(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        music_path = folder / "song.flac"
        music_path.write_bytes(b"fake")
        svc = self._ingestor(tmp_path, MagicMock())

        with (
            patch(
                "app.services.ingestion.does_music_pass_quick_check",
                side_effect=ingestion.ProbeUnavailable("ffprobe timed out"),
            ),
            caplog.at_level(logging.INFO),
        ):
            outcome, note = self._under_a_note(svc, music_path, folder / ".imported")

        assert outcome is ImportOutcome.TOOL_UNAVAILABLE
        assert caplog.records == []  # the watcher writes its lines, once while this version waits
        assert note.promises == [ingestion.TOOL_UNAVAILABLE_LINE]
        assert self._own_lines(note) == [
            (
                "app.services.ingestion",
                f"import failed: song.flac of user {self.OWNER} (tool_unavailable)",
            )
        ]

    def test_an_archive_kept_for_a_missing_tool_writes_nothing_at_once(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        archive = TestHandledArchiveIsSetAside._zip(folder / "album.zip", **{"a.mp3": "a" * 40})
        svc = self._ingestor(tmp_path, MagicMock())

        with (
            patch(
                "app.services.ingestion.does_music_pass_quick_check",
                side_effect=ingestion.ProbeUnavailable("ffprobe timed out"),
            ),
            caplog.at_level(logging.INFO),
        ):
            outcome, note = self._under_a_note(svc, archive, folder / ".imported")

        assert outcome is ImportOutcome.TOOL_UNAVAILABLE
        assert caplog.records == []
        assert self._own_lines(note) == [
            (
                "app.services.ingestion",
                f"archive kept: album.zip of user {self.OWNER} (tool_unavailable)",
            )
        ]

    def test_ffprobe_not_found_goes_into_the_note(self, caplog: pytest.LogCaptureFixture) -> None:
        from app.services.import_outcome import AttemptNote, attempt_note

        note = AttemptNote()
        token = attempt_note.set(note)
        try:
            with (
                patch("app.services.ffmpeg_runner.subprocess.Popen", side_effect=FileNotFoundError),
                caplog.at_level(logging.INFO),
                pytest.raises(ingestion.ProbeUnavailable),
            ):
                ingestion.does_music_pass_quick_check(Path("song.mp3"))
        finally:
            attempt_note.reset(token)

        assert note.lines == [
            (
                "ffprobe was not found on the server's PATH: install ffmpeg so that "
                "files can be imported."
            )
        ]
        assert caplog.records == []

    def test_ffprobe_unavailable_for_a_file_goes_into_the_note(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.import_outcome import AttemptNote, attempt_note
        from app.services.organizer import Organizer, OrganizerContext

        music_path = tmp_path / "song.flac"
        music_path.write_bytes(b"fake")
        organizer = Organizer(
            OrganizerContext(
                music_library_dir=tmp_path / "library",
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=MagicMock(),
                owner_id=self.OWNER,
            )
        )
        note = AttemptNote()
        token = attempt_note.set(note)
        try:
            with (
                patch(
                    "app.services.organizer.get_track_metadata",
                    side_effect=ingestion.ProbeUnavailable("ffprobe timed out"),
                ),
                caplog.at_level(logging.INFO),
            ):
                outcome = organizer.organize(music_path)
        finally:
            attempt_note.reset(token)

        assert outcome is ImportOutcome.TOOL_UNAVAILABLE
        assert note.lines == [f"ffprobe unavailable for song.flac of user {self.OWNER}"]
        assert caplog.records == []

    def test_a_file_with_no_readable_tags_says_so_without_an_internal_name(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.organizer import Organizer, OrganizerContext

        music_path = tmp_path / "song.flac"
        music_path.write_bytes(b"fake")
        organizer = Organizer(
            OrganizerContext(
                music_library_dir=tmp_path / "library",
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=MagicMock(),
                owner_id=self.OWNER,
            )
        )
        with (
            patch("app.services.organizer.get_track_metadata", return_value=None),
            caplog.at_level(logging.INFO),
        ):
            outcome = organizer.organize(music_path)

        assert outcome is ImportOutcome.FAILS_CHECK
        lines = [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING]
        assert lines == [
            (
                f"song.flac of user {self.OWNER} was not imported: its tags and audio details "
                "could not be read."
            )
        ]
        assert "TrackMetaData" not in lines[0]

    def test_a_file_removed_during_its_tag_read_is_a_changed_attempt_with_no_unreadable_line(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.organizer import Organizer, OrganizerContext

        music_path = tmp_path / "song.flac"
        music_path.write_bytes(b"fake")
        organizer = Organizer(
            OrganizerContext(
                music_library_dir=tmp_path / "library",
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=MagicMock(),
                owner_id=self.OWNER,
            )
        )
        with (
            patch(
                "app.services.organizer.get_track_metadata",
                side_effect=lambda **kw: music_path.unlink(),
            ),
            caplog.at_level(logging.INFO),
        ):
            outcome = organizer.organize(music_path)

        assert outcome is ImportOutcome.CHANGED
        assert [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING] == []

    def test_a_file_whose_folder_was_moved_away_during_its_tag_read_is_a_changed_attempt(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services import file_ops
        from app.services.organizer import Organizer, OrganizerContext

        folder = tmp_path / "import" / "sub"
        folder.mkdir(parents=True)
        music_path = folder / "song.flac"
        music_path.write_bytes(b"fake")
        organizer = Organizer(
            OrganizerContext(
                music_library_dir=tmp_path / "library",
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=MagicMock(),
                owner_id=self.OWNER,
            )
        )
        fd = os.open(folder, os.O_RDONLY)
        token = file_ops.opened_source.set(
            file_ops.OpenedSource(
                music_path, fd, "song.flac", must(file_identity("song.flac", dir_fd=fd))
            )
        )

        def move_the_folder_away(**kw: object) -> None:
            os.rename(folder, tmp_path / "away")

        try:
            with (
                patch(
                    "app.services.organizer.get_track_metadata", side_effect=move_the_folder_away
                ),
                caplog.at_level(logging.INFO),
            ):
                outcome = organizer.organize(music_path)
        finally:
            file_ops.opened_source.reset(token)
            os.close(fd)

        assert outcome is ImportOutcome.CHANGED
        assert [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING] == []

    def test_the_tool_unavailable_line_states_the_look_interval_the_waiting_list_uses(self) -> None:
        from app.services.waiting_work import LOOK_INTERVAL_S

        assert f"every {LOOK_INTERVAL_S // 60} minutes" in ingestion.TOOL_UNAVAILABLE_LINE

    def test_a_loose_file_refused_for_its_own_reason_gets_no_such_line(
        self, tmp_path: Path
    ) -> None:
        folder = tmp_path / "import"
        folder.mkdir()
        music_path = folder / "song.mp3"
        music_path.write_bytes(b"fake")
        svc = self._ingestor(tmp_path, MagicMock(return_value=ImportOutcome.DUPLICATE))

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            outcome, note = self._under_a_note(svc, music_path, folder / ".imported")

        assert (outcome, note.lines) == (ImportOutcome.DUPLICATE, [])

    def _refused_set_aside(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[Path, Path, Ingestor, MagicMock, ImportOutcome, AttemptNote]:
        folder = tmp_path / "import"
        archive = TestHandledArchiveIsSetAside._zip(
            folder / "album.zip", **{"a.mp3": "a", "dup.mp3": "d"}
        )
        organize = MagicMock(
            side_effect=lambda p: (
                ImportOutcome.DUPLICATE if Path(p).name == "dup.mp3" else ImportOutcome.IMPORTED
            )
        )
        real_rename = os.rename
        refused = []

        def refuse_once(src: StrOrBytesPath, dst: StrOrBytesPath, **kwargs: int | None) -> None:
            if not refused:
                refused.append(src)
                raise OSError(13, os.strerror(13))  # EACCES: it may pass
            return real_rename(src, dst, **kwargs)

        monkeypatch.setattr(ingestion.os, "rename", refuse_once)
        monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)
        svc = self._ingestor(tmp_path, organize)
        first, note = self._under_a_note(svc, archive, folder / ".imported")
        return folder, archive, svc, organize, first, note

    def test_a_set_aside_that_may_pass_says_moving_it_aside_is_tried_again(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _folder, _archive, _svc, _organize, first, note = self._refused_set_aside(
            tmp_path, monkeypatch
        )

        assert (first, note.retry) == (ImportOutcome.MOVE_FAILED, True)
        assert note.lines == [
            f"An archive in an import folder of user {self.OWNER} could not be set "
            "aside in .imported (EACCES); moving it aside is tried again later."
        ]

    def test_the_set_aside_promise_is_kept_apart_from_the_note_s_other_lines(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _folder, _archive, _svc, _organize, _first, note = self._refused_set_aside(
            tmp_path, monkeypatch
        )

        assert note.promises == [
            f"An archive in an import folder of user {self.OWNER} could not be set "
            "aside in .imported (EACCES); moving it aside is tried again later."
        ]

    def test_the_retried_set_aside_repeats_the_count_with_members_already_in_the_library(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder = tmp_path / "import"
        archive = TestHandledArchiveIsSetAside._zip(
            folder / "album.zip", **{"a.mp3": "a", "song.mp3": "s", "dup.mp3": "d"}
        )
        answers = {
            "a.mp3": ImportOutcome.ALREADY_IN,
            "song.mp3": ImportOutcome.IMPORTED,
            "dup.mp3": ImportOutcome.DUPLICATE,
        }
        organize = MagicMock(side_effect=lambda p: answers[Path(p).name])
        real_rename = os.rename
        refused = []

        def refuse_once(src: StrOrBytesPath, dst: StrOrBytesPath, **kwargs: int | None) -> None:
            if not refused:
                refused.append(src)
                raise OSError(13, os.strerror(13))
            return real_rename(src, dst, **kwargs)

        monkeypatch.setattr(ingestion.os, "rename", refuse_once)
        monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)
        svc = self._ingestor(tmp_path, organize)
        first, _ = self._under_a_note(svc, archive, folder / ".imported")
        assert first is ImportOutcome.MOVE_FAILED

        with caplog.at_level(logging.INFO):
            again, _ = self._under_a_note(svc, archive, folder / ".imported")

        assert again is ImportOutcome.IMPORTED
        assert organize.call_count == 3  # the retry only moved the file
        lines = self._operator_lines(caplog)
        assert len(lines) == 1 and "2 imported, 1 refused" in lines[0]

    def test_a_replaced_archive_is_not_moved_aside_by_the_old_ones_retry(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        folder, archive, svc, organize, first, _ = self._refused_set_aside(tmp_path, monkeypatch)
        assert first is ImportOutcome.MOVE_FAILED
        other = TestHandledArchiveIsSetAside._zip(
            folder / "other.zip", **{"x.mp3": "x" * 40, "dup.mp3": "dd"}
        )
        os.replace(other, archive)  # another file at the archive's name

        again, _ = self._under_a_note(svc, archive, folder / ".imported")

        assert again is ImportOutcome.IMPORTED
        assert organize.call_count == 4  # the new archive was unpacked and handled, not just moved
        assert zipfile.ZipFile(folder / ".imported" / "album.zip").namelist() == [
            "x.mp3",
            "dup.mp3",
        ]


class TestARerunArchiveMeetsItsOwnEarlierImports:
    """An archive kept after an interrupted import (a member's tool could not
    run) is handed in again: a member it already put in the library, byte for
    byte, counts as in, so the archive is deleted once every track is in.
    A library copy of the same audio with other bytes (other tags) still sets
    the archive aside, as before."""

    @pytest.fixture
    def rig(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Rig:
        from tests.name_clash_rig import Rig

        monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)
        return Rig(tmp_path, monkeypatch)

    @staticmethod
    def _archive(rig: Rig) -> tuple[Path, Path]:
        folder = rig.tmp / "import-folder"
        archive = TestHandledArchiveIsSetAside._zip(
            folder / "a.zip", **{"a.flac": "one|tags", "b.flac": "two|tags"}
        )
        return archive, folder / ".imported"

    @staticmethod
    def _ingest(
        rig: Rig, archive: Path, imported_dir: Path, *, unavailable: str | None = None
    ) -> tuple[ImportOutcome, AttemptNote]:
        from tests.name_clash_rig import META

        def metadata(file_path: Path) -> TrackMetaData:
            if Path(file_path).name == unavailable:
                raise ingestion.ProbeUnavailable("ffprobe did not finish")
            return META

        with (
            patch("app.services.organizer.get_track_metadata", side_effect=metadata),
            patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
        ):
            return TestALeftBehindFileSaysItIsTriedAgain._under_a_note(
                rig.ingestor, archive, imported_dir
            )

    def test_an_archive_whose_every_track_is_in_after_a_retry_is_deleted(self, rig: Rig) -> None:
        archive, imported_dir = self._archive(rig)
        first, _ = self._ingest(rig, archive, imported_dir, unavailable="b.flac")
        assert first is ImportOutcome.TOOL_UNAVAILABLE
        assert archive.exists() and rig.names() == ["a.flac"]

        again, _ = self._ingest(rig, archive, imported_dir)

        assert again is ImportOutcome.IMPORTED
        assert rig.names() == ["a.flac", "b.flac"]
        assert rig.track_names() == ["a.flac", "b.flac"]
        assert not archive.exists()
        assert not (imported_dir / "a.zip").exists()

    def test_a_library_copy_with_other_bytes_still_sets_the_archive_aside(self, rig: Rig) -> None:
        archive, imported_dir = self._archive(rig)
        rig.seed_track("a.flac", b"one|other tags")

        outcome, _ = self._ingest(rig, archive, imported_dir)

        assert outcome is ImportOutcome.IMPORTED
        assert (rig.folder / "a.flac").read_bytes() == b"one|other tags"
        assert rig.names() == ["a.flac", "b.flac"]
        assert not archive.exists()
        assert (imported_dir / "a.zip").exists()

    def test_a_loose_file_with_the_same_bytes_in_the_library_is_a_duplicate(self, rig: Rig) -> None:
        from tests.name_clash_rig import META

        rig.seed_track("a.flac", b"one|tags")
        loose = rig.source("loose", "a.flac", b"one|tags")

        with (
            patch("app.services.organizer.get_track_metadata", return_value=META),
            patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
        ):
            outcome = rig.ingestor.ingest(loose, imported_dir=loose.parent / ".imported")

        assert outcome is ImportOutcome.DUPLICATE
        assert (loose.parent / ".imported" / "a.flac").read_bytes() == b"one|tags"


class TestAnArchiveMemberIsOnDiskBeforeTheArchiveGoes:
    """An archive is deleted once its members are in the library; until then
    it is their only other copy. So each member's data is forced to disk as it
    is unpacked, and its rename into the library (the folders that name it) is
    forced to disk before its track row is committed: data flushed, renamed,
    folder flushed, row committed, archive removed."""

    def test_the_member_is_flushed_before_its_row_and_the_row_before_the_archive_is_removed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        from app.core import durable_fs
        from app.services import file_ops
        from tests.name_clash_rig import Rig

        monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)
        rig = Rig(tmp_path, monkeypatch)
        events = []

        def where(path: Path | str) -> str:
            path = Path(path)
            if rig.tmp / "workspace" in path.parents:
                return "workspace"
            return str(path.relative_to(rig.tmp))

        real_fsync_file, real_fsync_dir, real_unlink = (
            durable_fs.fsync_file,
            file_ops.fsync_dir,
            os.unlink,
        )
        real_add_track = rig.db.add_track

        def fsync_file(path: Path) -> None:
            events.append(("fsync_file", Path(path).name))
            return real_fsync_file(path)

        def fsync_dir(path: Path) -> None:
            events.append(("fsync_dir", where(path)))
            return real_fsync_dir(path)

        def add_track(track: Track, *args: object, **kwargs: object) -> bool:
            events.append(("add_track", Path(track.file_path).name))
            return real_add_track(track, *args, **kwargs)

        def unlink(path: StrOrBytesPath, **kwargs: int | None) -> None:
            if str(path).endswith("a.zip"):
                events.append(("unlink", Path(os.fsdecode(path)).name))
            return real_unlink(path, **kwargs)

        monkeypatch.setattr(durable_fs, "fsync_file", fsync_file)
        monkeypatch.setattr(file_ops, "fsync_dir", fsync_dir)
        monkeypatch.setattr(rig.db, "add_track", add_track)
        folder = tmp_path / "import-folder"
        archive = TestHandledArchiveIsSetAside._zip(folder / "a.zip", **{"a.flac": "one|tags"})
        monkeypatch.setattr(os, "unlink", unlink)

        outcome, _ = TestARerunArchiveMeetsItsOwnEarlierImports._ingest(
            rig, archive, folder / ".imported"
        )

        assert outcome is ImportOutcome.IMPORTED
        assert not archive.exists()
        assert events == [
            ("fsync_file", "a.flac"),
            ("fsync_dir", "music/owner/Artist/Album"),
            ("fsync_dir", "music/owner/Artist"),
            ("fsync_dir", "music/owner"),
            ("fsync_dir", "workspace"),
            ("add_track", "a.flac"),
            ("unlink", "a.zip"),
        ]


class TestALinkedFolderThatIsNotFollowedIsNamedOnce:
    """A symbolic link to a folder inside an import folder is never walked. The
    refusal is kept; it is named once per link instead of passing in silence or
    being called "not_audio"."""

    SENTENCE = (
        "An entry in an import folder is skipped: Album is a symbolic link; links are not "
        "followed. Move or copy the files into the import folder instead."
    )

    @staticmethod
    def _linked_album(tmp_path: Path) -> tuple[Path, Path]:
        folder = tmp_path / "import" / "sam"
        folder.mkdir(parents=True)
        other = tmp_path / "other"
        other.mkdir()
        (other / "a.flac").write_bytes(b"audio")
        (folder / "Album").symlink_to(other, target_is_directory=True)
        return folder, folder / "Album" / "a.flac"

    @staticmethod
    def _lines(caplog: pytest.LogCaptureFixture) -> list[str]:
        return [
            r.getMessage()
            for r in caplog.records
            if r.levelno >= logging.WARNING and "Album" in r.getMessage()
        ]

    def test_the_look_names_a_linked_folder_once_per_version(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.file_watcher import FileWatcher

        folder, _ = self._linked_album(tmp_path)
        watcher = FileWatcher(
            folder,
            lambda path: ImportOutcome.IMPORTED,
            pool=None,
            threads=1,
            quiet_window_s=0.0,
            poll_s=0.0,
        )
        try:
            with caplog.at_level(logging.INFO):
                watcher.look_again()
                assert self._lines(caplog) == [self.SENTENCE]
                caplog.clear()
                watcher.look_again()
                assert self._lines(caplog) == []
                # Another link at the name is a new version and is named again.
                # Made while the old link exists: ext4 reuses a freed inode at once.
                new_link = tmp_path / "new-link"
                new_link.symlink_to(tmp_path, target_is_directory=True)
                new_link.replace(folder / "Album")
                watcher.look_again()
                assert self._lines(caplog) == [self.SENTENCE]
        finally:
            watcher.executor.shutdown(wait=True)

    def test_a_file_under_a_linked_folder_is_not_called_not_audio(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder, path = self._linked_album(tmp_path)
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        svc = ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=tmp_path / "workspace",
                organize_function=organize,
                archives=import_archive.ArchiveUnpacker(
                    owner_id=None, ledger=None, limits=tiny_limits
                ),
            )
        )

        with caplog.at_level(logging.INFO):
            outcome = svc.ingest(path, imported_dir=folder / ".imported")
            again = svc.ingest(path, imported_dir=folder / ".imported")

        assert (outcome, again) == (ImportOutcome.NOT_AUDIO, ImportOutcome.NOT_AUDIO)
        assert "not_audio" not in "\n".join(r.getMessage() for r in caplog.records)
        # The user's folder is part of the name, as the look names it.
        assert self._lines(caplog) == [self.SENTENCE.replace("Album is", "sam/Album is")]
        organize.assert_not_called()

    def test_one_link_is_named_once_across_a_look_and_an_ingest(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.file_watcher import FileWatcher

        folder, path = self._linked_album(tmp_path)
        named = self.SENTENCE.replace("Album is", "sam/Album is")
        watcher = FileWatcher(
            tmp_path / "import",
            lambda p: ImportOutcome.IMPORTED,
            pool=None,
            threads=1,
            quiet_window_s=0.0,
            poll_s=0.0,
        )
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        svc = ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=tmp_path / "workspace",
                organize_function=organize,
                archives=import_archive.ArchiveUnpacker(
                    owner_id=None, ledger=None, limits=tiny_limits
                ),
            )
        )
        try:
            with caplog.at_level(logging.INFO):
                watcher.look_again()
                svc.ingest(path, imported_dir=folder / ".imported")
                watcher.look_again()
                assert self._lines(caplog) == [named]
        finally:
            watcher.executor.shutdown(wait=True)


class TestARefusedLooseFileIsSetAside:
    """A loose file refused for a reason of its own (a duplicate, or audio that
    fails the check) moves to .imported in its import folder, so the folder shows
    only what is still pending and no start hands it in again."""

    OWNER = 7

    @classmethod
    def _ingestor(
        cls, tmp_path: Path, organize: Callable[[Path], ImportOutcome | bool]
    ) -> ingestion.Ingestor:
        return ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=tmp_path / "workspace",
                organize_function=organize,
                archives=import_archive.ArchiveUnpacker(
                    owner_id=cls.OWNER, ledger=None, limits=tiny_limits
                ),
            )
        )

    @staticmethod
    def _song(tmp_path: Path) -> tuple[Path, Path]:
        folder = tmp_path / "sam"
        folder.mkdir()
        song = folder / "a.flac"
        song.write_bytes(b"a song")
        return folder, song

    @pytest.mark.parametrize(
        "passes_check, organized, expected",
        [
            (True, ImportOutcome.DUPLICATE, ImportOutcome.DUPLICATE),
            (True, ImportOutcome.FAILS_CHECK, ImportOutcome.FAILS_CHECK),
            (False, ImportOutcome.IMPORTED, ImportOutcome.FAILS_CHECK),
        ],
    )
    def test_a_refused_loose_file_moves_to_imported_and_says_so(
        self,
        tmp_path: Path,
        caplog: pytest.LogCaptureFixture,
        passes_check: bool,
        organized: ImportOutcome,
        expected: ImportOutcome,
    ) -> None:
        folder, song = self._song(tmp_path)
        imported_dir = folder / ".imported"
        svc = self._ingestor(tmp_path, MagicMock(return_value=organized))

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=passes_check),
            caplog.at_level(logging.INFO),
        ):
            outcome = svc.ingest(song, imported_dir=imported_dir)

        assert outcome is expected
        assert (imported_dir / "a.flac").read_bytes() == b"a song"
        assert not song.exists()
        lines = [r.getMessage() for r in caplog.records if r.levelno >= logging.WARNING]
        assert lines == [
            (
                f"a.flac of user {self.OWNER} was not imported ({expected.value}) and was "
                "moved to .imported/."
            )
        ]

    def test_a_loose_file_whose_folder_was_moved_away_during_its_quick_check_is_not_set_aside(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder, song = self._song(tmp_path)
        organize = MagicMock()
        svc = self._ingestor(tmp_path, organize)

        def move_the_folder_away(path: Path) -> bool:
            os.rename(folder, tmp_path / "away")
            return False

        with (
            patch(
                "app.services.ingestion.does_music_pass_quick_check",
                side_effect=move_the_folder_away,
            ),
            caplog.at_level(logging.INFO),
        ):
            outcome = svc.ingest(song, imported_dir=folder / ".imported")

        assert outcome is ImportOutcome.CHANGED
        organize.assert_not_called()
        os.rename(tmp_path / "away", folder)
        assert song.read_bytes() == b"a song"
        assert not (folder / ".imported").exists()
        lines = [r.getMessage() for r in caplog.records if r.name == ingestion.logger.name]
        assert lines == [f"import failed: a.flac of user {self.OWNER} (changed)"]
        assert not any("fails_check" in line for line in lines)

    def test_a_fresh_watcher_hands_the_moved_file_to_no_one(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        from app.services import file_watcher

        folder, song = self._song(tmp_path)
        svc = self._ingestor(tmp_path, MagicMock(return_value=ImportOutcome.DUPLICATE))
        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            svc.ingest(song, imported_dir=folder / ".imported")

        monkeypatch.setattr(file_watcher, "wait_until_ready", lambda *a, **k: True)
        on_file = MagicMock(return_value=ImportOutcome.IMPORTED)
        watcher = file_watcher.FileWatcher(
            folder, on_file, pool=None, threads=1, quiet_window_s=0.0, poll_s=0.0
        )
        try:
            watcher.scan_existing()
        finally:
            watcher.executor.shutdown(wait=True)

        assert watcher.processed == set()
        on_file.assert_not_called()

    def test_a_name_taken_in_imported_keeps_the_audio_extension_last(self, tmp_path: Path) -> None:
        folder, song = self._song(tmp_path)
        imported_dir = folder / ".imported"
        imported_dir.mkdir()
        (imported_dir / "a.flac").write_bytes(b"an earlier one")
        svc = self._ingestor(tmp_path, MagicMock(return_value=ImportOutcome.DUPLICATE))

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            svc.ingest(song, imported_dir=imported_dir)

        assert (imported_dir / "a-2.flac").read_bytes() == b"a song"
        assert (imported_dir / "a.flac").read_bytes() == b"an earlier one"

    def test_a_loose_file_that_cannot_be_set_aside_stays_with_the_import_failed_line(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        folder, song = self._song(tmp_path)
        (folder / ".imported").symlink_to(tmp_path, target_is_directory=True)
        svc = self._ingestor(tmp_path, MagicMock(return_value=ImportOutcome.DUPLICATE))

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.INFO),
        ):
            outcome = svc.ingest(song, imported_dir=folder / ".imported")

        assert outcome is ImportOutcome.DUPLICATE
        assert song.read_bytes() == b"a song"
        lines = [r.getMessage() for r in caplog.records if r.levelno >= logging.WARNING]
        assert lines == [f"import failed: a.flac of user {self.OWNER} (duplicate)"]

    def test_a_loose_file_left_for_a_passing_reason_is_not_moved(self, tmp_path: Path) -> None:
        folder, song = self._song(tmp_path)
        svc = self._ingestor(
            tmp_path, MagicMock(side_effect=sqlite3.OperationalError("database is locked"))
        )

        with patch("app.services.ingestion.does_music_pass_quick_check", return_value=True):
            outcome = svc.ingest(song, imported_dir=folder / ".imported")

        assert outcome is ImportOutcome.DATABASE_ERROR
        assert song.exists()
        assert not (folder / ".imported").exists()

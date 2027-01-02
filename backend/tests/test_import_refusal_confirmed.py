"""One refusal by ffprobe does not set a loose song aside: it answers the same way when a read
fails, so the file must read to its end and be refused again."""

import errno
import os
from pathlib import Path
from types import ModuleType
from unittest.mock import MagicMock

import pytest

from app.services import ingestion, metadata, recovery_audio
from app.services.ffmpeg_runner import CaptureResult
from app.services.file_ops import OpenedSource
from app.services.import_outcome import ImportOutcome
from app.services.organizer import Organizer, OrganizerContext
from tests.import_stand_ins import BROKEN, ImportProbes, plain_unpacker, write_import_mp3

pytestmark = pytest.mark.usefixtures("mp3_import_exact")

_REFUSED = CaptureResult(returncode=1, stdout=b"", stderr="Input/output error\n")


def _refuses_once(monkeypatch: pytest.MonkeyPatch, module: ModuleType) -> None:
    real = vars(module)["run_capture"]
    refused: list[bool] = []

    def run_capture(cmd: list[str], **kwargs: object) -> CaptureResult:
        if not refused:
            refused.append(True)
            return _REFUSED
        return real(cmd, **kwargs)

    monkeypatch.setattr(module, "run_capture", run_capture)


def _reads_fail(monkeypatch: pytest.MonkeyPatch) -> None:
    def open_(*args: object, **kwargs: object) -> None:
        raise OSError(errno.EIO, os.strerror(errno.EIO))

    monkeypatch.setattr(metadata, "open", open_, raising=False)


def _import(tmp_path: Path, song: Path) -> ImportOutcome:
    organizer = Organizer(
        OrganizerContext(
            music_library_dir=tmp_path / "library",
            should_organize_files=True,
            should_copy_files=False,
            add_to_database=lambda track: True,
        )
    )
    (tmp_path / "library").mkdir(exist_ok=True)
    ingestor = ingestion.Ingestor(
        ingestion.IngestorContext(
            workspace_dir=tmp_path / "ws",
            organize_function=organizer.organize,
            archives=plain_unpacker(),
        )
    )
    return ingestor.ingest(song, imported_dir=song.parent / ".imported")


@pytest.mark.parametrize("module", [ingestion, metadata], ids=["quick check", "organizer"])
def test_one_refusal_of_a_good_song_still_imports_it(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    mp3_import_probes: ImportProbes,
    module: ModuleType,
) -> None:
    song = write_import_mp3(tmp_path / "import" / "song.mp3")
    _refuses_once(monkeypatch, module)

    assert _import(tmp_path, song) is ImportOutcome.IMPORTED
    assert not (tmp_path / "import" / ".imported").exists()


@pytest.mark.parametrize("module", [ingestion, metadata], ids=["quick check", "organizer"])
def test_a_refused_song_that_cannot_be_read_stays_to_be_tried_again(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    mp3_import_probes: ImportProbes,
    module: ModuleType,
) -> None:
    song = write_import_mp3(tmp_path / "import" / "song.mp3")
    _refuses_once(monkeypatch, module)
    _reads_fail(monkeypatch)

    assert _import(tmp_path, song) is ImportOutcome.TOOL_UNAVAILABLE
    assert song.is_file()


def test_a_broken_song_is_probed_twice_and_set_aside(
    tmp_path: Path, mp3_import_probes: ImportProbes
) -> None:
    song = tmp_path / "import" / "song.mp3"
    song.parent.mkdir()
    song.write_bytes(BROKEN)
    os.utime(song, (0, 0))  # one that changed just now may still be arriving

    assert _import(tmp_path, song) is ImportOutcome.FAILS_CHECK
    assert [site for site, _cmd, _args in mp3_import_probes.calls] == ["ingestion", "ingestion"]
    assert (song.parent / ".imported" / "song.mp3").is_file()


def _source(folder: Path, song: Path) -> OpenedSource:
    st = os.stat(song)
    descriptor = os.open(folder, os.O_RDONLY | os.O_DIRECTORY)
    return OpenedSource(song, descriptor, song.name, (st.st_dev, st.st_ino))


def test_the_file_is_read_through_its_opened_folder(tmp_path: Path) -> None:
    song = write_import_mp3(tmp_path / "song.mp3")
    (tmp_path / "other" / "song.mp3").mkdir(parents=True)
    source = _source(tmp_path / "other", song)
    try:
        with pytest.raises(metadata.ProbeUnavailable):
            metadata.confirmed_probe(lambda: False, song, source)
    finally:
        os.close(source.folder)


def test_a_file_that_left_its_path_keeps_the_first_answer(tmp_path: Path) -> None:
    probe = MagicMock(return_value=False)

    assert metadata.confirmed_probe(probe, tmp_path / "gone.mp3") is False

    assert probe.call_count == 1


def test_recovery_knows_nothing_of_a_file_that_is_gone(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(metadata, "run_capture", lambda cmd, **kwargs: _REFUSED)

    reading = recovery_audio.read_audio(tmp_path / "gone.mp3")

    assert reading.probe == recovery_audio.PROBE_UNKNOWN

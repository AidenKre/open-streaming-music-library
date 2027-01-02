"""How many places of the shared work an archive holds, what a replaced archive
gets, and what a restart makes of an archive that was kept aside."""

import logging
import threading
import zipfile
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from unittest.mock import MagicMock

import pytest

from app.models import TrackMetaData
from app.services import audio_identity
from app.services.file_watcher import FileWatcher
from app.services.import_archive import ArchiveUnpacker
from app.services.import_outcome import ImportOutcome
from app.services.ingestion import Ingestor, IngestorContext
from app.services.pipeline import make_pipeline
from app.services.work_pool import WIDE_DECODE_SLOTS, Slot, WorkLevel, WorkPool
from tests.conftest import acquire_on_own_thread
from tests.database_fixtures import OwnedTestDatabase
from tests.owned_database import add_test_user
from tests.test_work_pool import _Clock as _PoolClock

# Reason: an autouse fixture applies by being imported.
from tests.tool_stand_ins import quick_check_passes  # noqa: F401  (autouse fixture)
from tests.upload_zip_fixtures import tiny_limits
from tests.watched_folder import replace_with_twin

OPERATOR = "app.operator"
CODECS = {".m4a": "aac", ".flac": "flac", ".mp3": "mp3"}


def _archive(tmp_path: Path, *names: str) -> Path:
    folder = tmp_path / "import-users" / "sam"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / "album.zip"
    with zipfile.ZipFile(path, "w") as z:
        for name in names:
            z.writestr(name, f"audio of {name}")
    return path


def _ingestor(
    tmp_path: Path,
    organize: Callable[[Path], ImportOutcome],
    *,
    pool: WorkPool | None = None,
    should_stop: Callable[[], bool] = lambda: False,
) -> Ingestor:
    return Ingestor(
        IngestorContext(
            workspace_dir=tmp_path / "workspace",
            organize_function=organize,
            archives=ArchiveUnpacker(owner_id=7, ledger=None, limits=tiny_limits),
            pool=pool,
            should_stop=should_stop,
        )
    )


@dataclass
class _Server:
    """The owner's real pipeline; ``added`` holds the places held as each track went in."""

    ingestor: Ingestor
    added: list[int]
    stop: threading.Event


def _server(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, pool: WorkPool
) -> _Server:
    def tags(file_path: Path) -> TrackMetaData:
        path = Path(file_path)
        return TrackMetaData(
            title=path.stem, artist="Radiohead", codec=CODECS[path.suffix], duration=1.0
        )

    monkeypatch.setattr("app.services.organizer.get_track_metadata", tags)
    monkeypatch.setattr("app.services.organizer.extract_cover_art_bytes", lambda *a, **k: None)
    monkeypatch.setattr(audio_identity, "compute_identity", lambda *a, **k: None)
    added: list[int] = []
    stop = threading.Event()
    (tmp_path / "music").mkdir()
    _, ingestor = make_pipeline(
        db.get_user(add_test_user(db, "sam")),
        database=db,
        cover_art_manager=MagicMock(),
        music_library_dir=tmp_path / "music",
        workspace_root=tmp_path / "workspace",
        on_track_added=lambda uuid_id, user_id: added.append(pool.running),
        stop_event=stop,
        pool=pool,
    )
    return _Server(ingestor, added, stop)


def _asked_places(monkeypatch: pytest.MonkeyPatch, then: Callable[[], None]) -> list[int]:
    """The places each reweigh asks for; ``then`` runs before the wait."""
    asked: list[int] = []
    real: Callable[..., bool] = Slot.reweigh

    def reweigh(slot: Slot, slots: int, **kwargs: object) -> bool:
        asked.append(slots)
        then()
        return real(slot, slots, **kwargs)

    monkeypatch.setattr(Slot, "reweigh", reweigh)
    return asked


@pytest.mark.parametrize("hard_max", [1, 12])
def test_an_archive_of_aac_songs_named_m4a_holds_one_place_to_its_end(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, hard_max: int
) -> None:
    pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
    server = _server(db, tmp_path, monkeypatch, pool)
    asked = _asked_places(monkeypatch, lambda: None)
    archive = _archive(tmp_path, "a.m4a", "b.m4a", "c.m4a")

    outcome = server.ingestor.ingest(archive, imported_dir=archive.parent / ".imported")

    assert outcome is ImportOutcome.IMPORTED
    assert (asked, server.added, pool.running) == ([], [1, 1, 1], 0)


def test_the_wide_place_is_asked_for_at_the_flac_song(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pool = WorkPool(hard_maximum=12, base_budget=12, clock=_PoolClock())
    server = _server(db, tmp_path, monkeypatch, pool)
    asked = _asked_places(monkeypatch, lambda: None)
    archive = _archive(tmp_path, "a.m4a", "b.flac", "c.m4a")

    outcome = server.ingestor.ingest(archive, imported_dir=archive.parent / ".imported")

    assert outcome is ImportOutcome.IMPORTED
    assert asked == [WIDE_DECODE_SLOTS]
    assert server.added == [1, WIDE_DECODE_SLOTS, WIDE_DECODE_SLOTS]
    assert pool.running == 0


def test_a_stop_while_the_flac_song_waits_for_the_wide_place_keeps_the_archive(
    db: OwnedTestDatabase,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    pool = WorkPool(hard_maximum=4, base_budget=4, clock=_PoolClock(), stop_poll_s=0.01)
    server = _server(db, tmp_path, monkeypatch, pool)
    asked = _asked_places(monkeypatch, server.stop.set)
    # Two places are taken: the first song fits beside them, three places do not.
    other = acquire_on_own_thread(
        pool, WorkLevel.BULK, source="upload_check", slots=2, should_stop=lambda: False
    )
    archive = _archive(tmp_path, "a.m4a", "b.flac")
    before = archive.read_bytes()

    with caplog.at_level(logging.INFO):
        outcome = server.ingestor.ingest(archive, imported_dir=archive.parent / ".imported")

    assert outcome is ImportOutcome.STOPPED
    assert (asked, server.added) == ([WIDE_DECODE_SLOTS], [3])
    assert archive.read_bytes() == before
    assert not (archive.parent / ".imported").exists()
    # A stop is no song that could not be imported.
    assert not [r for r in caplog.records if r.getMessage().startswith("Archive kept")]
    assert pool.running == 2
    other.release()
    assert pool.snapshot().finished["import_folder"] == 0


def test_a_replaced_archive_is_left_in_place_and_tried_again(tmp_path: Path) -> None:
    """Replaced by another file of the same bytes and date: once while its songs
    are copied out, once while its last song is imported. With no file left at its name
    an attempt is tried again too."""
    archive = _archive(tmp_path, "a.mp3", "b.mp3")
    imported = archive.parent / ".imported"
    swap_when: list[str] = ["copying"]
    handed: list[str] = []

    def swap(moment: str) -> None:
        if swap_when == [moment]:
            swap_when.clear()
            replace_with_twin(archive, archive.read_bytes())

    def should_stop() -> bool:
        if any((tmp_path / "workspace").glob("unpack-*")):
            swap("copying")
        return False

    def organize(path: Path) -> ImportOutcome:
        handed.append(path.name)
        if path.name == "b.mp3":
            swap("last song")
        return ImportOutcome.DUPLICATE if path.name == "a.mp3" else ImportOutcome.IMPORTED

    ingestor = _ingestor(tmp_path, organize, should_stop=should_stop)

    assert ingestor.ingest(archive, imported_dir=imported) is ImportOutcome.CHANGED
    assert (swap_when, handed) == ([], [])
    assert archive.exists() and not imported.exists()

    swap_when.append("last song")
    assert ingestor.ingest(archive, imported_dir=imported) is ImportOutcome.CHANGED
    assert (swap_when, handed) == ([], ["a.mp3", "b.mp3"])
    assert archive.exists() and not imported.exists()

    assert ingestor.ingest(archive, imported_dir=imported) is ImportOutcome.IMPORTED
    assert not archive.exists() and (imported / "album.zip").exists()
    assert ingestor.ingest(archive, imported_dir=imported) is ImportOutcome.CHANGED


def test_two_restarts_import_nothing_again_from_an_archive_with_a_song_not_imported(
    tmp_path: Path,
) -> None:
    pool = WorkPool(hard_maximum=12, base_budget=12, clock=_PoolClock())
    archive = _archive(tmp_path, "a.m4a", "b.wma")
    folder, before = archive.parent, archive.read_bytes()
    handed: list[tuple[str, int]] = []

    def organize(path: Path) -> ImportOutcome:
        handed.append((path.name, pool.running))
        return ImportOutcome.IMPORTED

    for _start in range(3):  # the first run and two restarts
        ingestor = _ingestor(tmp_path, organize, pool=pool)
        watcher = FileWatcher(
            folder,
            lambda path, ingestor=ingestor: ingestor.ingest(
                path, imported_dir=folder / ".imported"
            ),
            pool=pool,
            threads=1,
            quiet_window_s=0.0,
            poll_s=0.0,
        )
        watcher.scan_existing()
        watcher.executor.shutdown(wait=True)

    assert handed == [("a.m4a", 1)]
    assert not archive.exists()
    assert (folder / ".imported" / "album.zip").read_bytes() == before

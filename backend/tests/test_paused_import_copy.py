"""A song whose copy into an import folder pauses is not judged by its first part:
it stays in the folder until it has not changed for a minute."""

import functools
import os
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest
from watchdog.events import FileCreatedEvent, FileModifiedEvent

from app.services import file_watcher, ingestion
from app.services.file_watcher import FileWatcher
from app.services.import_outcome import ImportOutcome
from app.services.ingestion import Ingestor, IngestorContext
from app.services.waiting_work import LOOK_INTERVAL_S, WaitingWork
from tests.archive_builders import write_tar
from tests.import_startup_fixtures import _MARKER, _marker_title
from tests.manual_clock import ManualClock
from tests.name_clash_rig import Rig
from tests.rows import stored_tracks
from tests.test_file_watcher_events import _settle

CHANGED_AT = 1_700_000_000


@pytest.fixture(autouse=True)
def whole_songs_pass_the_check(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        ingestion, "does_music_pass_quick_check", lambda path: _marker_title(path) is not None
    )


def _ingestor(
    tmp_path: Path, clock: ManualClock, organize: Callable[[Path], ImportOutcome]
) -> Ingestor:
    return Ingestor(
        IngestorContext(
            workspace_dir=tmp_path / "workspace", organize_function=organize, wall_clock=clock
        )
    )


def _song(tmp_path: Path, data: bytes) -> Path:
    song = tmp_path / "import" / "song.mp3"
    song.parent.mkdir(exist_ok=True)
    song.write_bytes(data)
    os.utime(song, (CHANGED_AT, CHANGED_AT))
    return song


class _Folder:
    """An import folder watched with a waiting list, both on ``clock``."""

    def __init__(
        self, tmp_path: Path, clock: ManualClock, organize: Callable[[Path], ImportOutcome]
    ) -> None:
        ingest = functools.partial(
            _ingestor(tmp_path, clock, organize).ingest,
            imported_dir=tmp_path / "import" / ".imported",
        )
        self.attempts: list[tuple[str, ImportOutcome]] = []

        def on_file(path: Path) -> ImportOutcome:
            outcome = ingest(path)
            self.attempts.append((path.name, outcome))
            return outcome

        self.clock = clock
        self.waiting = WaitingWork(clock=clock)
        self.watcher = FileWatcher(
            tmp_path / "import",
            on_file,
            pool=None,
            threads=1,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
            waiting_work=self.waiting,
        )

    def dispatch(self, event: FileCreatedEvent | FileModifiedEvent) -> None:
        self.watcher.dispatch(event)
        _settle(self.watcher)

    def pass_time(self, seconds: float) -> None:
        self.clock.advance(seconds)
        self.waiting.pass_due(self.clock.now)
        _settle(self.watcher)

    def files(self) -> list[str]:
        root = self.watcher.import_dir
        return sorted(p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file())


@pytest.fixture
def watch(tmp_path: Path, import_marker_media: None) -> Iterator[Callable[..., _Folder]]:
    folders: list[_Folder] = []

    def make(clock: ManualClock, organize: Callable[[Path], ImportOutcome]) -> _Folder:
        folders.append(_Folder(tmp_path, clock, organize))
        return folders[-1]

    yield make
    for folder in folders:
        folder.watcher.stop_file_watcher(timeout=5)


def test_a_song_whose_copy_pauses_is_imported_once_the_rest_has_come(
    watch: Callable[..., _Folder], tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    library = Rig(tmp_path, monkeypatch)
    whole = _MARKER + b"Lucky"
    song = _song(tmp_path, b"")
    folder = watch(ManualClock(CHANGED_AT + 2), library.organizer.organize)

    # The writer keeps the file open: what it writes after a move would follow the file.
    with song.open("ab", buffering=0) as copy:
        copy.write(whole[:6])
        os.utime(song, (CHANGED_AT, CHANGED_AT))
        folder.dispatch(FileCreatedEvent(str(song)))
        assert folder.files() == ["song.mp3"]
        copy.write(whole[6:])
    folder.dispatch(FileModifiedEvent(str(song)))

    assert [t.metadata.title for t in stored_tracks(library.db)] == ["Lucky"]
    assert folder.files() == []
    assert folder.attempts == [
        ("song.mp3", ImportOutcome.STILL_ARRIVING),
        ("song.mp3", ImportOutcome.IMPORTED),
    ]


def test_the_list_tries_a_broken_song_again_but_not_an_archive_without_its_end(
    watch: Callable[..., _Folder], tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    song = _song(tmp_path, b"broken")
    archive = write_tar(song.parent / "album.tar", [("a.mp3", _MARKER + b"Airbag")])
    archive.write_bytes(archive.read_bytes()[:1024])  # its one member, and no end marker
    folder = watch(ManualClock(CHANGED_AT + 2), lambda path: ImportOutcome.IMPORTED)

    folder.dispatch(FileCreatedEvent(str(song)))
    folder.dispatch(FileCreatedEvent(str(archive)))
    folder.pass_time(LOOK_INTERVAL_S - 1)
    assert folder.attempts == [
        ("song.mp3", ImportOutcome.STILL_ARRIVING),
        ("album.tar", ImportOutcome.INCOMPLETE),
    ]
    assert [r.getMessage() for r in caplog.records if "tried again" in r.getMessage()] == [
        "A file in an import folder of user None was not imported now (still_arriving); "
        "it is tried again later."
    ]
    folder.pass_time(1)
    folder.pass_time(LOOK_INTERVAL_S)

    assert folder.attempts[2:] == [("song.mp3", ImportOutcome.FAILS_CHECK)]
    assert folder.files() == [".imported/song.mp3", "album.tar"]


@pytest.mark.parametrize(
    "data, organized",
    [(b"broken", ImportOutcome.IMPORTED), (_MARKER + b"Lucky", ImportOutcome.FAILS_CHECK)],
    ids=["the quick check refuses it", "its tags cannot be read"],
)
def test_a_refused_song_is_put_away_a_minute_after_its_last_change(
    tmp_path: Path, data: bytes, organized: ImportOutcome
) -> None:
    song = _song(tmp_path, data)
    imported_dir = song.parent / ".imported"
    clock = ManualClock()
    ingestor = _ingestor(tmp_path, clock, lambda path: organized)

    # Five seconds before its date: the computer that writes it has a clock ahead of ours.
    for age in (-5, 0, 59):
        clock.now = CHANGED_AT + age
        assert ingestor.ingest(song, imported_dir=imported_dir) is ImportOutcome.STILL_ARRIVING
        assert song.read_bytes() == data

    clock.now = CHANGED_AT + 60
    assert ingestor.ingest(song, imported_dir=imported_dir) is ImportOutcome.FAILS_CHECK
    assert (imported_dir / "song.mp3").read_bytes() == data
    assert not song.exists()


def test_only_a_date_near_the_present_keeps_a_refused_song(tmp_path: Path) -> None:
    song = _song(tmp_path, b"broken")
    imported_dir = song.parent / ".imported"
    clock = ManualClock(CHANGED_AT - 59)
    ingestor = _ingestor(tmp_path, clock, lambda path: ImportOutcome.IMPORTED)

    assert ingestor.ingest(song, imported_dir=imported_dir) is ImportOutcome.STILL_ARRIVING
    clock.now = CHANGED_AT - 3600
    assert ingestor.ingest(song, imported_dir=imported_dir) is ImportOutcome.FAILS_CHECK

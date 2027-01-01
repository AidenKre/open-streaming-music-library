"""What happens to a file in an import folder whose import failed for a reason that may
pass: it is counted as waiting, tried again after the wait and named in the log once."""

import errno
import functools
import logging
import os
import stat
from collections.abc import Callable, Iterator
from dataclasses import replace
from pathlib import Path
from typing import NoReturn
from unittest.mock import create_autospec

import pytest
from watchdog.events import FileCreatedEvent, FileDeletedEvent, FileModifiedEvent

from app.models import Track
from app.services import organizer
from app.services.import_archive import ArchiveUnpacker, default_limits
from app.services.import_outcome import ImportOutcome, attempt_note
from app.services.ingestion import Ingestor, IngestorContext
from app.services.storage_ledger import StorageLedger
from app.services.waiting_work import LOOK_INTERVAL_S
from tests.archive_builders import write_tar
from tests.manual_clock import ManualClock
from tests.name_clash_rig import META, ImportRig
from tests.sqlite_helpers import sqlite_error

# Reason: an autouse fixture applies to a module that imports its name
from tests.tool_stand_ins import quick_check_passes  # noqa: F401  (autouse fixture)
from tests.watched_folder import WatchedFolder, replace_with_twin

pytestmark = pytest.mark.usefixtures("virtual_stability")

OWNER = 7

type Watch = Callable[[Path, Callable[[Path], ImportOutcome]], WatchedFolder]


@pytest.fixture
def watch() -> Iterator[Watch]:
    folders: list[WatchedFolder] = []

    def make(import_dir: Path, ingest: Callable[[Path], ImportOutcome]) -> WatchedFolder:
        folders.append(WatchedFolder(import_dir, ingest, ManualClock()))
        return folders[-1]

    yield make
    for folder in folders:
        folder.watcher.stop_file_watcher(timeout=5)


@pytest.fixture
def import_dir(tmp_path: Path) -> Path:
    folder = tmp_path / "import"
    folder.mkdir()
    return folder


def _ingest(
    tmp_path: Path, imported: list[str], ledger: StorageLedger | None = None
) -> Callable[[Path], ImportOutcome]:
    """The real ingest of the folder ``import``; the songs it hands on go to ``imported``."""

    def organize(path: Path) -> ImportOutcome:
        imported.append(path.name)
        if path.is_relative_to(tmp_path / "import"):
            path.unlink()  # moved into the library
        return ImportOutcome.IMPORTED

    ingestor = Ingestor(
        IngestorContext(
            workspace_dir=tmp_path / "workspace",
            organize_function=organize,
            archives=ArchiveUnpacker(owner_id=OWNER, ledger=ledger, limits=default_limits),
        )
    )
    return functools.partial(ingestor.ingest, imported_dir=tmp_path / "import" / ".imported")


# What is tried again ---------------------------------------------------------


def test_an_archive_that_met_a_busy_database_is_unpacked_after_the_wait(
    watch: Watch, tmp_path: Path, import_dir: Path
) -> None:
    ledger = create_autospec(StorageLedger, instance=True)
    ledger.reserve.side_effect = [sqlite_error("database is locked"), 1]
    imported: list[str] = []
    folder = watch(import_dir, _ingest(tmp_path, imported, ledger))
    archive = write_tar(import_dir / "album.tar", [("a.mp3", b"a"), ("b.mp3", b"b")])

    folder.dispatch(FileCreatedEvent(str(archive)))
    folder.pass_time(LOOK_INTERVAL_S - 1)
    assert folder.attempts == [("album.tar", ImportOutcome.DATABASE_ERROR)]
    assert imported == []

    folder.pass_time(1)
    assert folder.attempts[1:] == [("album.tar", ImportOutcome.IMPORTED)]
    assert imported == ["a.mp3", "b.mp3"]
    assert folder.files() == []


def test_a_song_whose_folder_could_not_be_opened_for_a_moment_is_imported_after_the_wait(
    watch: Watch, tmp_path: Path, import_dir: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    imported: list[str] = []
    folder = watch(import_dir, _ingest(tmp_path, imported))
    song = import_dir / "song.mp3"
    song.write_bytes(b"audio")
    real_open = os.open
    refusals = [OSError(errno.EMFILE, "Too many open files")]

    def busy_once(path: str | Path, flags: int, *args: int, **kwargs: int | None) -> int:
        if path == import_dir and refusals:
            raise refusals.pop()
        return real_open(path, flags, *args, **kwargs)

    monkeypatch.setattr(os, "open", busy_once)

    folder.dispatch(FileCreatedEvent(str(song)))
    folder.pass_time(LOOK_INTERVAL_S - 1)
    assert folder.attempts == [("song.mp3", ImportOutcome.CHANGED)]

    folder.pass_time(1)
    assert folder.attempts[1:] == [("song.mp3", ImportOutcome.IMPORTED)]
    assert imported == ["song.mp3"]


@pytest.mark.requires_chmod_denial
def test_an_archive_waits_while_its_folder_cannot_be_written_to(
    watch: Watch, tmp_path: Path, import_dir: Path
) -> None:
    """Only the folder the archive lies in is closed: the import folder itself is not."""
    imported: list[str] = []
    folder = watch(import_dir, _ingest(tmp_path, imported))
    closed = import_dir / "Albums"
    archive = write_tar(closed / "album.tar", [("a.mp3", b"a")])
    closed.chmod(0o555)
    try:
        folder.dispatch(FileCreatedEvent(str(archive)))
        folder.pass_time(LOOK_INTERVAL_S)
        assert folder.attempts == [("album.tar", ImportOutcome.MOVE_FAILED)] * 2
        assert imported == []
        assert folder.watcher.waiting_count()[0] == 1
    finally:
        closed.chmod(0o755)

    folder.pass_time(LOOK_INTERVAL_S)
    assert folder.attempts[2:] == [("album.tar", ImportOutcome.IMPORTED)]
    assert imported == ["a.mp3"]
    assert folder.files() == []


# What counts as waiting ------------------------------------------------------


def test_the_songs_that_count_as_waiting_are_the_ones_tried_again(
    watch: Watch, import_dir: Path
) -> None:
    """One song for each outcome, and one whose reason only the operator can clear."""
    tried_again = [
        "changed",
        "database_error",
        "move_failed",
        "no_space",
        "still_arriving",
        "tool_unavailable",
        "unpack_failed",
    ]
    answers = {outcome.value: outcome for outcome in ImportOutcome}
    answers["for the operator"] = ImportOutcome.MOVE_FAILED

    def ingest(path: Path) -> ImportOutcome:
        attempt_note.get().retry = path.stem != "for the operator"
        return answers.pop(path.stem, ImportOutcome.IMPORTED)

    folder = watch(import_dir, ingest)
    counted = []
    for name in sorted(answers):
        song = import_dir / f"{name}.mp3"
        song.write_bytes(b"audio")
        before, _ = folder.watcher.waiting_count()
        folder.dispatch(FileCreatedEvent(str(song)))
        if folder.watcher.waiting_count()[0] == before + 1:
            counted.append(name)
    assert counted == tried_again

    first = len(folder.attempts)
    folder.pass_time(LOOK_INTERVAL_S)
    assert folder.attempts[first:] == [
        (f"{name}.mp3", ImportOutcome.IMPORTED) for name in tried_again
    ]
    assert folder.watcher.waiting_count() == (0, None)


# A song the database refuses -------------------------------------------------


def test_a_song_put_back_into_the_folder_is_no_new_file_but_another_at_its_name_is(
    watch: Watch, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """The events of the song's way out and back arrive while the database is still busy
    and after the attempt, as the system sends them."""
    rig = ImportRig(tmp_path, monkeypatch)
    folder = watch(rig.import_folder, rig.look_at)
    song = rig.import_folder / "song.flac"

    def refuse(track: Track) -> bool:
        assert not song.exists()
        folder.watcher.dispatch(FileDeletedEvent(str(song)))
        return False

    rig.organizer.ctx = replace(rig.organizer.ctx, add_to_database=refuse)
    song.write_bytes(b"one|1")

    folder.dispatch(FileCreatedEvent(str(song)))
    folder.dispatch(FileDeletedEvent(str(song)))
    folder.dispatch(FileCreatedEvent(str(song)))
    folder.pass_time(LOOK_INTERVAL_S - 1)
    assert folder.attempts == [("song.flac", ImportOutcome.DATABASE_ERROR)]
    assert folder.watcher.waiting_count()[0] == 1

    folder.pass_time(1)
    folder.dispatch(FileCreatedEvent(str(song)))
    assert len(folder.attempts) == 2
    assert caplog.text.count("import failed: song.flac") == 1

    replace_with_twin(song, b"two|2")
    folder.dispatch(FileCreatedEvent(str(song)))
    assert len(folder.attempts) == 3

    # A delete event while the file cannot be looked at proves nothing: it is still the same one.
    with monkeypatch.context() as unreachable:
        for look in ("stat", "lstat"):
            unreachable.setattr(os, look, _raise(OSError(errno.EIO, "I/O error")))
        folder.watcher.dispatch(FileDeletedEvent(str(song)))
    folder.dispatch(FileModifiedEvent(str(song)))
    assert len(folder.attempts) == 3


# What the log says -----------------------------------------------------------


def _raise(error: Exception) -> Callable[..., NoReturn]:
    def fail(*_args: object, **_kwargs: object) -> NoReturn:
        raise error

    return fail


def _warnings(caplog: pytest.LogCaptureFixture) -> list[str]:
    return sorted(r.getMessage() for r in caplog.records if r.levelno == logging.WARNING)


def _other_filesystem(rig: ImportRig, monkeypatch: pytest.MonkeyPatch) -> None:
    rig.root.mkdir(parents=True)
    real_stat = os.stat

    def other_device(
        path: str | Path, *, dir_fd: int | None = None, follow_symlinks: bool = True
    ) -> os.stat_result:
        found = real_stat(path, dir_fd=dir_fd, follow_symlinks=follow_symlinks)
        if path != rig.root:
            return found
        fields = list(found)
        fields[stat.ST_DEV] += 1
        return os.stat_result(fields)

    monkeypatch.setattr(os, "stat", other_device)


def _rename_refused(rig: ImportRig, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(os, "rename", _raise(OSError(errno.EROFS, "Read-only file system")))


def _not_written_through(rig: ImportRig, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(organizer, "fsync_file", _raise(OSError(errno.EIO, "I/O error")))


def _library_raises(rig: ImportRig, monkeypatch: pytest.MonkeyPatch) -> None:
    rig.ingestor.organize_function = _raise(OSError(errno.EIO, "I/O error"))


def _tracks_unreadable(rig: ImportRig, monkeypatch: pytest.MonkeyPatch) -> None:
    busy = _raise(sqlite_error("database is locked"))
    rig.organizer.ctx = replace(rig.organizer.ctx, folder_tracks=busy)
    rig.folder.mkdir(parents=True)
    (rig.folder / "song.flac").write_bytes(b"other|1")  # the name is taken: its track is asked for


def _busy_database(rig: ImportRig, monkeypatch: pytest.MonkeyPatch) -> None:
    busy = _raise(sqlite_error("database is locked"))
    rig.organizer.ctx = replace(rig.organizer.ctx, add_cover_art=busy, note_move=busy)


type Fault = Callable[[ImportRig, pytest.MonkeyPatch], None]


@pytest.mark.parametrize(
    ("fault", "outcome", "reasons"),
    [
        (
            _other_filesystem,
            "move_failed",
            [
                "could not move a file: the import folder and the music library are on "
                "different filesystems"
            ],
        ),
        (_rename_refused, "move_failed", ["could not move a file: Read-only file system"]),
        (
            _not_written_through,
            "move_failed",
            ["could not write a file through to the disk: OSError"],
        ),
        (_library_raises, "move_failed", ["import of a file raised OSError"]),
        (
            _tracks_unreadable,
            "database_error",
            ["import failed: the library's tracks could not be read: OperationalError"],
        ),
        (
            _busy_database,
            "database_error",
            [
                'Cover art of "song.flac" of user {owner} was not stored (OperationalError); the '
                "track is imported without it and its art is read again at the next start",
                "import failed: the move was not noted: OperationalError",
            ],
        ),
    ],
    ids=[
        "another filesystem",
        "a refused rename",
        "a failed write to the disk",
        "an unexpected error",
        "unreadable tracks",
        "a busy database",
    ],
)
def test_the_lines_of_a_waiting_song_are_written_once_and_again_when_it_changes(
    watch: Watch,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fault: Fault,
    outcome: str,
    reasons: list[str],
) -> None:
    rig = ImportRig(tmp_path, monkeypatch)
    meta = META.model_copy(update={"has_album_art": True})
    art = b"image" if fault is _busy_database else None
    folder = watch(rig.import_folder, functools.partial(rig.look_at, meta=meta, art=art))
    owner = rig.db.owner_id
    lines = [
        *(reason.format(owner=owner) for reason in reasons),
        f"import failed: song.flac of user {owner} ({outcome})",
        f"A file in an import folder of user {owner} was not imported now ({outcome}); "
        "it is tried again later.",
    ]
    song = rig.import_folder / "song.flac"
    song.write_bytes(b"one|1")
    fault(rig, monkeypatch)

    folder.dispatch(FileCreatedEvent(str(song)))
    folder.pass_time(LOOK_INTERVAL_S)
    folder.pass_time(LOOK_INTERVAL_S)
    assert folder.attempts == [("song.flac", ImportOutcome(outcome))] * 3
    assert _warnings(caplog) == sorted(lines)

    song.write_bytes(b"one|1, tagged")
    folder.dispatch(FileModifiedEvent(str(song)))
    assert len(folder.attempts) == 4
    assert _warnings(caplog) == sorted(lines * 2)


@pytest.mark.parametrize("held_back", [0, 1], ids=["at the first try", "at a later try"])
def test_a_waiting_archive_writes_each_line_once_when_one_of_its_songs_went_in(
    watch: Watch,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    held_back: int,
) -> None:
    """``a.mp3`` goes in without its unreadable art, at once or one try late; ``b.mp3``
    fails at every try."""
    rig = ImportRig(tmp_path, monkeypatch)
    rig.organizer.ctx = replace(rig.organizer.ctx, add_cover_art=_raise(ValueError("no image")))
    organize = rig.ingestor.organize_function
    refusals_of_a = [True] * held_back

    def organize_all_but_b(path: Path) -> ImportOutcome | bool:
        if path.name == "b.mp3" or (refusals_of_a and refusals_of_a.pop()):
            raise OSError(errno.EIO, "I/O error")
        return organize(path)

    rig.ingestor.organize_function = organize_all_but_b
    meta = META.model_copy(update={"has_album_art": True})
    folder = watch(rig.import_folder, functools.partial(rig.look_at, meta=meta, art=b"image"))
    archive = write_tar(rig.import_folder / "album.tar", [("a.mp3", b"a"), ("b.mp3", b"b")])
    owner = rig.db.owner_id

    folder.dispatch(FileCreatedEvent(str(archive)))
    folder.pass_time(LOOK_INTERVAL_S)
    folder.pass_time(LOOK_INTERVAL_S)

    assert folder.attempts == [("album.tar", ImportOutcome.MOVE_FAILED)] * 3
    kept = f"The archive album.tar of user {owner} was kept: {{}} of 2 files could not be imported."
    assert _warnings(caplog) == sorted(
        [
            f'Art of "a.mp3" of user {owner} is not an image this server can read; the track is '
            "imported without it and its art is read again at the next start",
            f"archive kept: album.tar of user {owner} (move_failed)",
            kept.format(1),
            *[kept.format(2)] * held_back,
            *["import of a file raised OSError"] * (1 + held_back),
        ]
    )

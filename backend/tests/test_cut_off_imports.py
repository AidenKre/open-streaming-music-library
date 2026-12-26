"""An import that stops between moving the file into the library and saving its track
is noted before the move, and the next start finishes it."""

import unicodedata
import zipfile
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.database import DatabaseRefused
from app.database.core import TrackPathTaken
from app.models import TrackMetaData
from app.services import organizer
from app.services.file_ops import MoveResult, OpenedSource
from app.services.import_outcome import ImportOutcome
from app.services.journal_settle import reconcile_journal
from app.services.recovery_audio import PROBE_OK, PROBE_UNKNOWN, AudioReading
from tests.crash import Crash
from tests.name_clash_rig import META, ImportRig
from tests.sqlite_helpers import sql_rows


@pytest.fixture
def rig(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> ImportRig:
    return ImportRig(tmp_path, monkeypatch)


def crash(*args: object, **kwargs: object) -> NoReturn:
    raise Crash


def refused(*args: object, **kwargs: object) -> NoReturn:
    raise DatabaseRefused("refused")


def next_start(rig: ImportRig, meta: TrackMetaData = META, probe: str = PROBE_OK) -> None:
    reading = AudioReading(probe, meta if probe == PROBE_OK else None, None)
    reconcile_journal(rig.db, rig.tmp / "music", read_audio=lambda path: reading)


def notes(rig: ImportRig) -> list[tuple]:
    return [
        (e["intent"], e["old_path"], e["new_path"], e["temp_path"])
        for e in rig.db.list_journal_entries(owner_id=rig.db.owner_id)
    ]


def note_of(path: Path) -> tuple:
    return ("relocate", None, str(path), None)


def archive_of(rig: ImportRig, *members: tuple[str, bytes]) -> Path:
    archive = rig.import_folder / "album.zip"
    with zipfile.ZipFile(archive, "w") as z:
        for name, content in members:
            z.writestr(name, content)
    return archive


def import_killed_before_its_track(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch, path: Path, meta: TrackMetaData = META
) -> None:
    with monkeypatch.context() as patched:
        patched.setattr(rig.db, "add_track", crash)
        with pytest.raises(Crash):
            rig.look_at(path, meta)


@pytest.mark.parametrize("from_archive", [False, True], ids=["loose file", "archive"])
def test_a_server_killed_after_the_move_has_the_track_after_the_next_start(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch, from_archive: bool
) -> None:
    if from_archive:
        path = archive_of(rig, ("song.flac", b"one|t"))
    else:
        path = rig.import_folder / "song.flac"
        path.write_bytes(b"one|t")
    placed = rig.folder / "song.flac"

    import_killed_before_its_track(rig, monkeypatch, path)

    assert notes(rig) == [note_of(placed)]
    assert rig.waiting() == (["album.zip"] if from_archive else [])
    next_start(rig)
    next_start(rig)
    assert rig.track_names() == ["song.flac"]
    assert notes(rig) == []
    assert placed.read_bytes() == b"one|t"


def test_a_server_killed_before_the_move_imports_the_song_once_at_the_next_start(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig.seed_track("other.flac", b"two|t")  # the library folder exists
    with monkeypatch.context() as patched:
        patched.setattr(organizer, "move_file", crash)
        with pytest.raises(Crash):
            rig.drop("song.flac", b"one|t")
    assert notes(rig) == [note_of(rig.folder / "song.flac")]

    next_start(rig)

    assert notes(rig) == []
    assert rig.track_names() == ["other.flac"]
    assert rig.look_at(rig.import_folder / "song.flac") is ImportOutcome.IMPORTED
    assert rig.track_names() == ["other.flac", "song.flac"]
    assert notes(rig) == []
    assert rig.waiting() == []


@pytest.mark.parametrize(
    ("fault", "reason"),
    [
        pytest.param("no probe", "a file could not be examined", id="no probe"),
        pytest.param(
            "folder refused",
            "the path of the file cannot be examined",
            id="folder refused",
            marks=pytest.mark.requires_chmod_denial,
        ),
        pytest.param(
            "library folder away", "the library folder is not there", id="library folder away"
        ),
    ],
)
def test_the_note_stays_while_the_file_cannot_be_examined(
    rig: ImportRig,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fault: str,
    reason: str,
) -> None:
    path = rig.import_folder / "song.flac"
    path.write_bytes(b"one|t")
    import_killed_before_its_track(rig, monkeypatch, path)
    placed = rig.folder / "song.flac"
    away = rig.tmp / "away"

    if fault == "no probe":
        next_start(rig, probe=PROBE_UNKNOWN)
    elif fault == "folder refused":
        (rig.root / "Artist").chmod(0)
        try:
            next_start(rig)
        finally:
            (rig.root / "Artist").chmod(0o755)
    else:
        rig.root.rename(away)
        next_start(rig)
        away.rename(rig.root)

    assert f"kept: {reason}" in caplog.text
    assert notes(rig) == [note_of(placed)]
    assert rig.track_names() == []
    assert placed.read_bytes() == b"one|t"
    next_start(rig)
    assert rig.track_names() == ["song.flac"]
    assert notes(rig) == []


def test_the_track_made_at_the_start_has_the_names_of_a_normal_import(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    composed = {
        "title": "Caf\u00e9",
        "artist": "Beyonc\u00e9",
        "album": "\u00c9t\u00e9",
        "album_artist": "Beyonc\u00e9",
        "genre": "Vari\u00e9t\u00e9",
        "date": "\u00e9t\u00e9 2024",
    }
    spelled_apart = META.model_copy(
        update={name: unicodedata.normalize("NFD", text) for name, text in composed.items()}
    )
    first = rig.import_folder / "a.flac"
    first.write_bytes(b"one|t")
    assert rig.look_at(first, spelled_apart) is ImportOutcome.IMPORTED
    second = rig.import_folder / "b.flac"
    second.write_bytes(b"two|t")
    import_killed_before_its_track(rig, monkeypatch, second, spelled_apart)

    next_start(rig, spelled_apart)

    stored = [{name: getattr(t.metadata, name) for name in composed} for t in rig.tracks()]
    assert stored == [composed, composed]
    assert sql_rows(rig.db, "SELECT name FROM artists") == [("Beyonc\u00e9",)]


def test_an_archive_read_again_after_such_a_start_adds_nothing_twice(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = archive_of(rig, ("a.flac", b"one|t"), ("b.flac", b"two|t"))
    real_add: Callable[..., bool] = rig.db.add_track
    added: list[object] = []

    def killed_at_the_second(*args: object, **kwargs: object) -> bool:
        if added:
            raise Crash
        added.append(args)
        return real_add(*args, **kwargs)

    with monkeypatch.context() as patched:
        patched.setattr(rig.db, "add_track", killed_at_the_second)
        with pytest.raises(Crash):
            rig.look_at(archive)

    next_start(rig)

    assert rig.track_names() == ["a.flac", "b.flac"]
    assert notes(rig) == []
    assert rig.look_at(archive) is ImportOutcome.IMPORTED
    assert rig.waiting() == []
    assert rig.track_names() == ["a.flac", "b.flac"]
    assert rig.names() == ["a.flac", "b.flac"]


def record(rig: ImportRig, monkeypatch: pytest.MonkeyPatch, calls: list[str]) -> None:
    """Note each step of an import in ``calls`` as it happens."""
    for owner, name, step in (
        (organizer, "fsync_file", "file"),
        (rig.db, "insert_journal_entries", "note"),
        (organizer, "move_file", "move"),
        (organizer, "flush_move", "folders"),
        (rig.db, "add_track", "track"),
        (rig.db, "refresh_same_audio_file", "track"),
        (organizer, "rollback_move", "back"),
        (rig.db, "delete_journal_entry", "forget"),
    ):
        real = getattr(owner, name)

        def recording(
            *args: object, _real: Callable[..., object] = real, _step: str = step, **kwargs: object
        ) -> object:
            calls.append(_step)
            return _real(*args, **kwargs)

        monkeypatch.setattr(owner, name, recording)


@pytest.mark.parametrize(
    ("lost", "steps"),
    [
        (False, ["file", "note", "move", "folders", "track"]),
        # The track is already there: nothing to note.
        (True, ["file", "move", "folders", "track"]),
    ],
    ids=["new track", "lost file"],
)
def test_a_loose_file_is_written_through_before_its_track_is_saved(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch, lost: bool, steps: list[str]
) -> None:
    if lost:
        rig.seed_track("song.flac", b"one|t").unlink()
    calls: list[str] = []
    record(rig, monkeypatch, calls)

    assert rig.drop("song.flac", b"one|t") is ImportOutcome.IMPORTED

    assert calls == steps


def test_the_note_goes_in_the_commit_of_its_track(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    real_add: Callable[..., bool] = rig.db.add_track
    noted: list[int] = []

    def looking(*args: object, **kwargs: object) -> bool:
        noted.append(len(notes(rig)))
        return real_add(*args, **kwargs)

    monkeypatch.setattr(rig.db, "add_track", looking)
    monkeypatch.setattr(rig.db, "delete_journal_entry", refused)

    assert rig.drop("song.flac", b"one|t") is ImportOutcome.IMPORTED

    assert noted == [1]
    assert notes(rig) == []


def test_a_refused_track_is_undone_before_its_note_is_taken_back(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(rig.db, "add_track", lambda *args, **kwargs: False)
    calls: list[str] = []
    record(rig, monkeypatch, calls)

    assert rig.drop("song.flac", b"one|t") is ImportOutcome.DATABASE_ERROR

    assert calls == ["file", "note", "move", "folders", "track", "back", "folders", "forget"]
    assert notes(rig) == []
    assert rig.waiting() == ["song.flac"]
    assert not (rig.folder / "song.flac").exists()


def test_a_note_that_cannot_be_taken_back_goes_at_the_next_start(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig.seed_track("other.flac", b"two|t")

    with monkeypatch.context() as patched:
        patched.setattr(rig.db, "add_track", lambda *args, **kwargs: False)
        patched.setattr(rig.db, "delete_journal_entry", refused)
        assert rig.drop("song.flac", b"one|t") is ImportOutcome.DATABASE_ERROR
    assert notes(rig) == [note_of(rig.folder / "song.flac")]

    next_start(rig)

    assert notes(rig) == []
    assert rig.track_names() == ["other.flac"]
    assert rig.waiting() == ["song.flac"]


def test_a_file_that_cannot_be_moved_back_becomes_a_track_at_the_next_start(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    with monkeypatch.context() as patched:
        patched.setattr(rig.db, "add_track", lambda *args, **kwargs: False)
        patched.setattr(organizer, "rollback_move", lambda **kwargs: False)
        assert rig.drop("song.flac", b"one|t") is ImportOutcome.DATABASE_ERROR
    assert notes(rig) == [note_of(rig.folder / "song.flac")]

    next_start(rig)

    assert rig.track_names() == ["song.flac"]
    assert notes(rig) == []


@pytest.mark.parametrize("refused_by", ["the move", "the database"])
def test_a_name_taken_by_another_import_leaves_no_note(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch, refused_by: str
) -> None:
    real_add: Callable[..., bool] = rig.db.add_track
    real_move = organizer.move_file
    real_note: Callable[..., list[int]] = rig.db.insert_journal_entries
    noted: list[object] = []
    refused: list[object] = []

    def noting(*args: object, **kwargs: object) -> list[int]:
        noted.append(args)
        return real_note(*args, **kwargs)

    def taken_once(
        file_path: Path, destination_path: Path, source: OpenedSource | None = None
    ) -> MoveResult:
        if refused:
            return real_move(file_path, destination_path, source=source)
        refused.append(destination_path)
        destination_path.parent.mkdir(parents=True)
        destination_path.write_bytes(b"two|racer")
        return MoveResult(moved=False)

    def path_taken_once(*args: object, **kwargs: object) -> bool:
        if refused:
            return real_add(*args, **kwargs)
        refused.append(args)
        raise TrackPathTaken("taken")

    monkeypatch.setattr(rig.db, "insert_journal_entries", noting)
    if refused_by == "the move":
        monkeypatch.setattr(organizer, "move_file", taken_once)
    else:
        monkeypatch.setattr(rig.db, "add_track", path_taken_once)

    assert rig.drop("song.flac", b"one|t") is ImportOutcome.IMPORTED

    assert len(noted) == 2
    assert notes(rig) == []


def test_a_move_that_cannot_be_noted_is_not_made(
    rig: ImportRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(rig.db, "insert_journal_entries", refused)

    assert rig.drop("song.flac", b"one|t") is ImportOutcome.DATABASE_ERROR

    assert rig.waiting() == ["song.flac"]
    assert not (rig.folder / "song.flac").exists()


@pytest.mark.parametrize(
    ("meanwhile", "outcome", "waiting"),
    [
        ("refused", ImportOutcome.MOVE_FAILED, ["song.flac"]),
        ("grown", ImportOutcome.CHANGED, ["song.flac"]),
        ("removed", ImportOutcome.CHANGED, []),
    ],
)
def test_a_file_that_is_not_written_through_is_not_moved(
    rig: ImportRig,
    monkeypatch: pytest.MonkeyPatch,
    meanwhile: str,
    outcome: ImportOutcome,
    waiting: list[str],
) -> None:
    def flush(path: Path) -> None:
        if meanwhile == "grown":
            with open(path, "ab") as f:
                f.write(b" and more")
            return
        if meanwhile == "removed":
            path.unlink()
        raise OSError("the disk refused the flush")

    monkeypatch.setattr(organizer, "fsync_file", flush)

    assert rig.drop("song.flac", b"one|t") is outcome

    assert rig.waiting() == waiting
    assert not (rig.folder / "song.flac").exists()
    assert rig.track_names() == []
    assert notes(rig) == []

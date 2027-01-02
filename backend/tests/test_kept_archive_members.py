"""An archive that stays in its import folder for one of its songs is unpacked again,
but its other songs are not offered to the library a second time in the same run of
the server. A restart forgets this: the archive is then read anew."""

import random
import zipfile
from collections.abc import Sequence
from pathlib import Path

import pytest

from app.services import ingestion
from app.services.import_outcome import ImportOutcome
from app.services.ingestion import Ingestor, IngestorContext
from app.services.metadata import ProbeUnavailable
from tests.import_stand_ins import plain_unpacker
from tests.import_startup_fixtures import _MARKER
from tests.name_clash_rig import Rig
from tests.rows import stored_tracks

# Reason: an autouse fixture applies to a module that imports its name
from tests.tool_stand_ins import quick_check_passes  # noqa: F401  (autouse fixture)

BUSY = ImportOutcome.DATABASE_ERROR
IMPORTED = ImportOutcome.IMPORTED
DUPLICATE = ImportOutcome.DUPLICATE


class _Organizer:
    """Answers each song, named by its bytes, with its next outcome."""

    def __init__(self, **outcomes: Sequence[ImportOutcome]) -> None:
        self.outcomes = {song: list(answers) for song, answers in outcomes.items()}
        self.asked: list[str] = []

    def __call__(self, path: Path) -> ImportOutcome:
        song = path.read_text()
        self.asked.append(song)
        return self.outcomes[song].pop(0)

    def asked_since(self) -> list[str]:
        asked, self.asked = self.asked, []
        return asked


def _zip(folder: Path, songs: dict[str, bytes]) -> Path:
    folder.mkdir(exist_ok=True)
    archive = folder / "album.zip"
    with zipfile.ZipFile(archive, "w") as z:
        for name, data in songs.items():
            z.writestr(name, data)
    return archive


def _ingestor(tmp_path: Path, organize: _Organizer) -> Ingestor:
    return Ingestor(
        IngestorContext(
            workspace_dir=tmp_path / "workspace",
            organize_function=organize,
            archives=plain_unpacker(),
        )
    )


def _ingest(ingestor: Ingestor, archive: Path) -> ImportOutcome:
    return ingestor.ingest(archive, imported_dir=archive.parent / ".imported")


@pytest.mark.usefixtures("import_marker_media")
def test_a_song_deleted_while_its_archive_waits_for_another_does_not_come_back(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    library = Rig(tmp_path, monkeypatch)
    archive = _zip(
        tmp_path / "import",
        {"1.mp3": _MARKER + b"Lucky", "2.mp3": _MARKER + b"Airbag"},
    )

    def second_song_unreadable(path: Path) -> bool:
        if path.name == "2.mp3":
            raise ProbeUnavailable("ffprobe timed out")
        return True

    with monkeypatch.context() as slow:
        slow.setattr(ingestion, "does_music_pass_quick_check", second_song_unreadable)
        assert _ingest(library.ingestor, archive) is ImportOutcome.TOOL_UNAVAILABLE
    (lucky,) = stored_tracks(library.db)
    assert lucky.metadata.title == "Lucky"
    assert library.db.delete_track(lucky.uuid_id)
    lucky.file_path.unlink()

    assert _ingest(library.ingestor, archive) is IMPORTED

    assert [t.metadata.title for t in stored_tracks(library.db)] == ["Airbag"]
    assert not archive.exists()


def test_songs_of_one_name_in_two_folders_of_an_archive_are_told_apart(tmp_path: Path) -> None:
    archive = _zip(tmp_path / "import", {"CD1/01.mp3": b"first", "CD2/01.mp3": b"second"})
    organize = _Organizer(first=[IMPORTED], second=[BUSY, IMPORTED])
    ingestor = _ingestor(tmp_path, organize)

    assert _ingest(ingestor, archive) is BUSY
    assert _ingest(ingestor, archive) is IMPORTED

    assert organize.asked == ["first", "second", "second"]
    assert not archive.exists()


def test_an_archive_is_kept_for_the_first_of_its_songs_that_waits(tmp_path: Path) -> None:
    not_moved = ImportOutcome.MOVE_FAILED
    archive = _zip(tmp_path / "import", {"a.mp3": b"a", "b.mp3": b"b"})
    organize = _Organizer(a=[BUSY, IMPORTED], b=[not_moved, not_moved, IMPORTED])
    ingestor = _ingestor(tmp_path, organize)

    assert _ingest(ingestor, archive) is BUSY
    assert _ingest(ingestor, archive) is not_moved
    assert _ingest(ingestor, archive) is IMPORTED

    assert organize.asked == ["a", "b", "a", "b", "b"]
    assert not archive.exists()


def test_a_kept_archive_is_read_anew_after_a_change_a_restart_or_its_return(
    tmp_path: Path,
) -> None:
    folder = tmp_path / "import"
    archive = _zip(folder, {"a.mp3": b"a", "b.mp3": b"b"})
    organize = _Organizer(a=[IMPORTED] * 4, b=[BUSY, BUSY, BUSY, BUSY, DUPLICATE, IMPORTED])
    ingestor = _ingestor(tmp_path, organize)

    _ingest(ingestor, archive)
    _ingest(ingestor, archive)
    assert organize.asked_since() == ["a", "b", "b"]

    _zip(folder, {"a.mp3": b"a", "b.mp3": b"b", "cover.jpg": b"another file under the name"})
    _ingest(ingestor, archive)
    assert organize.asked_since() == ["a", "b"]

    restarted = _ingestor(tmp_path, organize)
    _ingest(restarted, archive)
    assert organize.asked_since() == ["a", "b"]

    _ingest(restarted, archive)
    assert organize.asked_since() == ["b"]
    (folder / ".imported" / "album.zip").rename(archive)
    _ingest(restarted, archive)
    assert organize.asked_since() == ["a", "b"]
    assert not archive.exists()


@pytest.mark.parametrize("seed", range(12))
def test_each_song_is_offered_until_its_first_final_answer(tmp_path: Path, seed: int) -> None:
    rng = random.Random(seed)
    final = [IMPORTED, ImportOutcome.ALREADY_IN, DUPLICATE, ImportOutcome.FAILS_CHECK]
    waits = {f"s{n}": rng.randrange(5) for n in range(6)}
    ends = {song: rng.choice(final[: 2 + 2 * (seed % 2)]) for song in waits}
    archive = _zip(tmp_path / "import", {f"{s}.mp3": s.encode() for s in waits})
    organize = _Organizer(**{s: [BUSY] * waits[s] + [ends[s]] for s in waits})
    ingestor = _ingestor(tmp_path, organize)

    for attempt in range(max(waits.values()) + 1):
        assert archive.exists()
        _ingest(ingestor, archive)
        assert organize.asked_since() == [s for s in waits if waits[s] >= attempt]

    refused = {DUPLICATE, ImportOutcome.FAILS_CHECK} & set(ends.values())
    assert not archive.exists()
    assert (tmp_path / "import" / ".imported" / "album.zip").exists() is bool(refused)

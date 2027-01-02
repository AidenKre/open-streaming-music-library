"""Import-folder archive members are unpacked flat
(``<unpack>/<position>/<file name>``) instead of at their path inside the
archive (``<unpack>/Album/Disc 1/01.flac``). Pinned
here: what a person ends up with does not depend on that layout. The
organizer reads only the member's file name and its tags (``organizer.py``:
``sanitize_file_name(file_path.name)`` and ``get_track_metadata``; cover art is
the embedded picture only; there is no title/album/artist/track fallback from
folder names and no ``.cue``/``.lrc``/cover-file pickup), so the library path
and the numbering of a taken name are the same."""

import contextlib
import zipfile
from collections.abc import Iterator
from pathlib import Path
from unittest.mock import patch

import pytest

from app.database import DatabaseContext
from app.models import TrackMetaData
from app.services import ingestion
from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from app.services.import_outcome import ImportOutcome
from app.services.ingestion import Ingestor
from app.services.organizer import Organizer
from app.services.pipeline import make_pipeline
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.rows import stored_tracks
from tests.schema_fixtures import INIT_SQL

# Tags per file name.
TAGS = {
    "01 Song.flac": TrackMetaData(
        title="Song", artist="Radiohead", album="OK Computer", duration=1.0
    ),
}
# What the probe reads of a song without tags: its audio details alone.
UNTAGGED = TrackMetaData(codec="mp3", duration=1.0)


def _env(root: Path) -> tuple[OwnedTestDatabase, int, Organizer, Ingestor]:
    root.mkdir(parents=True, exist_ok=True)
    db = OwnedTestDatabase(
        DatabaseContext(database_path=root / "db.sqlite", init_sql_path=INIT_SQL)
    )
    assert db.initialize()
    manager = CoverArtManager(CoverArtContext(cover_art_dir=root / "art", database=db))
    sam = add_test_user(db, "Sam")
    organizer, ingestor = make_pipeline(
        db.get_user(sam),
        database=db,
        cover_art_manager=manager,
        music_library_dir=root / "music",
        workspace_root=root / "data" / "workspace",
    )
    return db, sam, organizer, ingestor


@contextlib.contextmanager
def _tags_by_name(names_to_tags: dict[str, TrackMetaData]) -> Iterator[None]:
    def metadata(file_path: Path) -> TrackMetaData:
        return names_to_tags.get(Path(file_path).name, UNTAGGED)

    with (
        patch("app.services.organizer.get_track_metadata", side_effect=metadata),
        patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
        patch.object(ingestion, "does_music_pass_quick_check", return_value=True),
    ):
        yield


def _library(root: Path) -> list[str]:
    music = root / "music"
    return (
        sorted(str(p.relative_to(music)) for p in music.rglob("*") if p.is_file())
        if music.exists()
        else []
    )


@pytest.mark.parametrize(
    "old_layout,new_layout,expected",
    [
        (
            "unpack-old/Album/Disc 1/01 Song.flac",
            "unpack-new/0/01 Song.flac",
            (ImportOutcome.IMPORTED, ["sam/Radiohead/OK Computer/01 Song.flac"]),
        ),
        (
            "unpack-old/untagged/x.mp3",
            "unpack-new/3/x.mp3",
            (ImportOutcome.IMPORTED, ["sam/x.mp3"]),
        ),
    ],
)
def test_the_library_result_does_not_depend_on_the_unpack_folder(
    tmp_path: Path, old_layout: str, new_layout: str, expected: tuple[ImportOutcome, list[str]]
) -> None:
    """The same member at its old place and at its new place: same outcome,
    same library path; a song without tags goes to the user's top folder."""
    results = []
    for layout, name in (("old", old_layout), ("new", new_layout)):
        root = tmp_path / layout
        _, _, organizer, _ = _env(root)
        member = root / "data" / "workspace" / name
        member.parent.mkdir(parents=True)
        member.write_bytes(b"audio bytes")
        with _tags_by_name(TAGS):
            outcome = organizer.organize(member)
        results.append((outcome, _library(root)))

    assert results[0] == results[1] == expected


def test_an_archive_imports_by_tags_and_file_names_only(tmp_path: Path) -> None:
    """Two discs of one album in two folders of the archive, a cover file and
    a cue sheet beside them, a macOS helper, and an untagged file."""
    db, sam, _, ingestor = _env(tmp_path)
    folder = tmp_path / "import-users" / "sam"
    folder.mkdir(parents=True)
    archive = folder / "album.zip"
    with zipfile.ZipFile(archive, "w") as z:
        z.writestr("OK Computer/Disc 1/01 Song.flac", b"disc one audio")
        z.writestr("OK Computer/Disc 2/01 Song.flac", b"disc two audio")
        z.writestr("OK Computer/cover.jpg", b"jpeg")
        z.writestr("OK Computer/folder.jpg", b"jpeg")
        z.writestr("OK Computer/album.cue", b"cue")
        z.writestr("OK Computer/Disc 1/01 Song.lrc", b"lyrics")
        z.writestr("__MACOSX/OK Computer/._cover.jpg", b"mac")
        z.writestr("untagged/x.mp3", b"no tags")
    seen = []
    with _tags_by_name(TAGS):  # both discs' file has the same name
        real = ingestor._ingest_member

        def member(path: Path, *, in_archive: bool = False) -> ImportOutcome:
            seen.append(path.name)
            return real(path, in_archive=in_archive)

        with patch.object(ingestor, "_ingest_member", side_effect=member):
            outcome = ingestor.ingest(archive, imported_dir=folder / ".imported")

    assert outcome is ImportOutcome.IMPORTED
    assert sorted(seen) == ["01 Song.flac", "01 Song.flac", "x.mp3"]  # audio only, by name
    # One album folder from the tags, the second disc's taken name numbered; the
    # untagged song in the user's top folder; covers, cue and lyrics never imported.
    assert _library(tmp_path) == [
        "sam/Radiohead/OK Computer/01 Song (2).flac",
        "sam/Radiohead/OK Computer/01 Song.flac",
        "sam/x.mp3",
    ]
    assert len(stored_tracks(db, owner_id=sam)) == 3
    # Every song is in the library, so the archive is deleted, not set aside.
    assert not archive.exists()
    assert not (folder / ".imported").exists()
    workspace = tmp_path / "data" / "workspace"
    assert [p for p in workspace.rglob("*") if p.is_file()] == []

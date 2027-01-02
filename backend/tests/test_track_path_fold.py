"""The folded form of a track's path is stored with the path, and no two
tracks can name one file.

``tracks.file_path_fold`` holds the path in canonical caseless form (NFD,
casefold, NFD: the comparison ``track_path_in_use`` always made, one Python call
per row). It is written in the same statement as every write of ``file_path``,
and a unique index on it makes the database itself refuse a second row naming
the same file under any spelling a caseless disk reads as one name.
``tracks.file_folder_fold`` holds the folder of the path in the same form: what
``track_identities_in_folder`` compared, also once per row.
"""

import re
import sqlite3
from collections.abc import Callable
from pathlib import Path

import pytest

from app.database import ANY_OWNER
from app.database.core import TrackPathTaken
from app.database.track_writes import AudioColumns, ConversionResult
from tests.database_fixtures import OwnedTestDatabase
from tests.rows import running_conversion_job
from tests.sqlite_helpers import sql_dicts, sql_exec, sql_rows
from tests.track_editor_fixtures import _add_track
from tests.track_paths import PATH_COLUMNS, PATH_MARKS, path_values, stale_path_rows

APP = Path(__file__).parent.parent / "app"

# One name in four spellings a caseless disk reads as the same file. The folded
# form is written out here, not computed: "É" decomposed and lower-cased, "ß"
# folded to "ss", the extension lower-cased.
NFC = "/music/owner/Élan/Straße.M4A"
NFD = "/music/owner/E\u0301lan/Straße.M4A"
UPPER = "/music/owner/ÉLAN/STRASSE.M4A"
LOWER = "/music/owner/élan/strasse.m4a"
FOLDED = "/music/owner/e\u0301lan/strasse.m4a"
FOLDED_FOLDER = "/music/owner/e\u0301lan"
SPELLINGS = [NFC, NFD, UPPER, LOWER]


def _stored(db: OwnedTestDatabase, uuid_id: str) -> dict:
    [row] = sql_dicts(
        db,
        "SELECT file_path, file_path_fold, file_folder_fold, file_size, revision"
        " FROM tracks WHERE uuid_id = ?",
        (uuid_id,),
    )
    return row


# The size of the file at the new path.
MOVED_SIZE = 7


# How each change of a track's path is reached.
def _edit_moves_it(db: OwnedTestDatabase, uuid_id: str, path: str) -> None:
    db.apply_track_metadata_edit(
        uuid_id,
        {"artist": "Moved"},
        _stored(db, uuid_id)["revision"],
        new_file_path=path,
        file_size=MOVED_SIZE,
    )


def _conversion_moves_it(db: OwnedTestDatabase, uuid_id: str, path: str) -> None:
    db.complete_conversion_job(
        running_conversion_job(db, uuid_id),
        uuid_id,
        result=ConversionResult(AudioColumns("aac", 256.0, 44100, 2), file_path=path),
        file_size=MOVED_SIZE,
    )


def _recovery_adopts_it(db: OwnedTestDatabase, uuid_id: str, path: str) -> None:
    db.refresh_track_audio_properties(
        uuid_id,
        codec="aac",
        bitrate_kbps=128.0,
        sample_rate_hz=44100,
        channels=2,
        duration=1.0,
        file_path=path,
        owner_id=db.owner_id,
        file_size=MOVED_SIZE,
    )


_Move = Callable[[OwnedTestDatabase, str, str], None]
MOVES = {
    "a tag edit's move": _edit_moves_it,
    "a conversion to another file type": _conversion_moves_it,
    "start-up recovery adopting a copy": _recovery_adopts_it,
}


@pytest.mark.parametrize("path", SPELLINGS)
def test_a_new_track_stores_the_folded_form_of_its_path(db: OwnedTestDatabase, path: str) -> None:
    track = _add_track(db, Path(path), "Song", "Élan")

    assert _stored(db, track.uuid_id)["file_path"] == path
    assert _stored(db, track.uuid_id)["file_path_fold"] == FOLDED
    assert _stored(db, track.uuid_id)["file_folder_fold"] == FOLDED_FOLDER
    assert stale_path_rows(db) == []


@pytest.mark.parametrize("move", MOVES.values(), ids=MOVES.keys())
def test_a_changed_path_stores_its_folded_form_and_its_size(
    db: OwnedTestDatabase, move: _Move
) -> None:
    track = _add_track(db, "/music/owner/Art/song.flac", "Song", "Art")
    bystander = _add_track(db, "/music/owner/Art/other.flac", "Other", "Art")

    move(db, track.uuid_id, NFC)

    assert _stored(db, track.uuid_id)["file_path"] == NFC
    assert _stored(db, track.uuid_id)["file_path_fold"] == FOLDED
    assert _stored(db, track.uuid_id)["file_folder_fold"] == FOLDED_FOLDER
    assert _stored(db, track.uuid_id)["file_size"] == MOVED_SIZE
    assert _stored(db, bystander.uuid_id)["file_path_fold"] == "/music/owner/art/other.flac"
    assert _stored(db, bystander.uuid_id)["file_folder_fold"] == "/music/owner/art"
    assert stale_path_rows(db) == []


@pytest.mark.parametrize("move", MOVES.values(), ids=MOVES.keys())
def test_a_rename_that_changes_only_the_spelling_is_not_refused(
    db: OwnedTestDatabase, move: _Move
) -> None:
    """A case-only rename (a disk that tells letter case apart) changes the
    path and not its folded form: the track's own row is no clash."""
    track = _add_track(db, LOWER, "Song", "Élan")

    move(db, track.uuid_id, UPPER)

    assert _stored(db, track.uuid_id)["file_path"] == UPPER
    assert _stored(db, track.uuid_id)["file_path_fold"] == FOLDED
    assert stale_path_rows(db) == []


@pytest.mark.parametrize("taken", SPELLINGS)
@pytest.mark.parametrize("move", MOVES.values(), ids=MOVES.keys())
def test_a_path_another_tracks_row_names_is_refused_by_the_database(
    db: OwnedTestDatabase, move: _Move, taken: str
) -> None:
    """The backstop: whatever spelling the other row uses, the statement is
    refused with ``TrackPathTaken`` and its transaction writes nothing."""
    other = _add_track(db, Path(taken), "Other", "Élan")
    track = _add_track(db, "/music/owner/Art/song.flac", "Song", "Art")
    before = sql_rows(db, "SELECT * FROM tracks ORDER BY id")
    jobs_before = sql_rows(db, "SELECT COUNT(*) FROM conversion_jobs WHERE status = 'done'")

    with pytest.raises(TrackPathTaken):
        move(db, track.uuid_id, NFC)

    assert sql_rows(db, "SELECT * FROM tracks ORDER BY id") == before
    assert sql_rows(db, "SELECT COUNT(*) FROM conversion_jobs WHERE status = 'done'") == jobs_before
    assert _stored(db, other.uuid_id)["file_path"] == taken
    assert stale_path_rows(db) == []


@pytest.mark.parametrize("taken", SPELLINGS)
def test_a_second_new_track_naming_the_same_file_is_not_added(
    db: OwnedTestDatabase, taken: str
) -> None:
    first = _add_track(db, Path(taken), "First", "Élan")
    rows = sql_rows(db, "SELECT COUNT(*) FROM tracks")

    with pytest.raises(
        sqlite3.IntegrityError, match=r"UNIQUE constraint failed: tracks.file_path_fold"
    ):
        sql_exec(
            db,
            f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, owner_id)"
            f" VALUES ('second', {PATH_MARKS}, ?)",
            (*path_values(NFC), db.owner_id),
        )

    assert sql_rows(db, "SELECT COUNT(*) FROM tracks") == rows
    assert _stored(db, first.uuid_id)["file_path"] == taken


def test_a_row_cannot_be_written_without_its_folded_path(db: OwnedTestDatabase) -> None:
    with pytest.raises(
        sqlite3.IntegrityError, match=r"NOT NULL constraint failed: tracks.file_path_fold"
    ):
        sql_exec(
            db,
            "INSERT INTO tracks (uuid_id, file_path, file_folder_fold, owner_id)"
            " VALUES ('u', ?, ?, ?)",
            (NFC, FOLDED_FOLDER, db.owner_id),
        )


def test_a_row_cannot_be_written_without_its_folded_folder(db: OwnedTestDatabase) -> None:
    with pytest.raises(
        sqlite3.IntegrityError, match=r"NOT NULL constraint failed: tracks.file_folder_fold"
    ):
        sql_exec(
            db,
            "INSERT INTO tracks (uuid_id, file_path, file_path_fold, owner_id)"
            " VALUES ('u', ?, ?, ?)",
            (NFC, FOLDED, db.owner_id),
        )


def test_another_constraint_is_not_reported_as_a_taken_path(db: OwnedTestDatabase) -> None:
    """Only the unique index on the folded path becomes ``TrackPathTaken``."""
    track = _add_track(db, "/music/owner/Art/song.flac", "Song", "Art")
    sql_exec(
        db,
        "CREATE TRIGGER no_moves BEFORE UPDATE OF file_path ON tracks"
        " BEGIN SELECT RAISE(ABORT, 'UNIQUE constraint failed: tracks.uuid_id'); END",
    )

    with pytest.raises(sqlite3.IntegrityError, match=r"tracks.uuid_id"):
        _edit_moves_it(db, track.uuid_id, NFC)


def test_a_folders_tracks_come_with_their_stored_audio_hash(db: OwnedTestDatabase) -> None:
    """One row per track directly in the folder, the identity columns the
    organizer compares, None for a track with no identity row; a track in a
    folder below, or in a folder whose name only starts alike, is not there."""
    inside = _add_track(db, "/music/owner/Art/Album/one.flac", "One", "Art", "Album")
    bare = _add_track(db, "/music/owner/ART/album/two.flac", "Two", "Art", "Album")
    _add_track(db, "/music/owner/Art/Album/Bonus/three.flac", "Three", "Art", "Album")
    _add_track(db, "/music/owner/Art/Album (Deluxe)/four.flac", "Four", "Art", "Album (Deluxe)")
    _add_track(db, "/music/owner/Art/five.flac", "Five", "Art")
    sql_exec(
        db,
        "UPDATE track_audio_identity SET exact_state = 'current', exact_kind = 'pcm_sha256',"
        " exact_digest = 'ab', sample_rate_hz = 44100, channels = 2, bits_per_sample = 16"
        " WHERE uuid_id = ?",
        (inside.uuid_id,),
    )
    sql_exec(db, "DELETE FROM track_audio_identity WHERE uuid_id = ?", (bare.uuid_id,))

    rows = sorted(
        db.track_identities_in_folder("/music/owner/Art/Album", owner_id=ANY_OWNER),
        key=lambda r: r["file_path"],
    )

    assert rows == [
        {
            "uuid_id": bare.uuid_id,
            "file_path": "/music/owner/ART/album/two.flac",
            "exact_state": None,
            "exact_kind": None,
            "exact_digest": None,
            "sample_rate_hz": None,
            "channels": None,
            "bits_per_sample": None,
            "live": 1,
        },
        {
            "uuid_id": inside.uuid_id,
            "file_path": "/music/owner/Art/Album/one.flac",
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": "ab",
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "live": 1,
        },
    ]


# --- one writer -----------------------------------------------------------------------------------

# A statement that adds a track, or one that sets the path of one.
PATH_WRITE = re.compile(
    r"\b(?:insert(?:\s+or\s+\w+)?|replace)\s+into\s+tracks\b"
    r"|\bupdate(?:\s+or\s+\w+)?\s+tracks\s+set\b(?:(?!\bwhere\b)[^\"])*?\bfile_path\s*=",
    re.IGNORECASE,
)
# The seam between two adjacent string literals of one statement.
LITERAL_SEAM = re.compile(r'"\s*f?"')


def test_only_one_file_of_the_app_changes_a_tracks_path() -> None:
    writers = {
        source.relative_to(APP).as_posix()
        for source in [*APP.rglob("*.py"), *APP.rglob("*.sql")]
        if PATH_WRITE.search(LITERAL_SEAM.sub("", source.read_text(encoding="utf-8")))
    }

    assert writers == {"database/library_writes.py"}

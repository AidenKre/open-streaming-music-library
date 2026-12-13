"""The in-transaction track delete.

``Database._delete_track_in(conn, uuid_id, *, owner_id) -> int`` runs inside
the caller's ``BEGIN IMMEDIATE``: it allocates the tombstone through
``_next_revision``, deletes metadata, track and FTS rows and prunes orphan
parents. It raises on failure and never opens or commits a transaction, so it
rolls back with its caller. An existing tombstone is never bumped again.

Every expected value is written out here or read with plain SQL, never derived
from the production statements.
"""

import sqlite3
from pathlib import Path
from typing import NoReturn

import pytest

from app.database import ANY_OWNER
from app.database.core import TrackAlreadyDeleted, TrackNotFound
from app.database.database import Database
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from tests.database_fixtures import OwnedTestDatabase
from tests.owned_database import add_test_user
from tests.pending_deletion import mark_pending_deletion
from tests.rows import must


class Boom(Exception):
    pass


def add(
    db: OwnedTestDatabase,
    tmp_path: Path,
    uuid_id: str,
    title: str,
    artist: str,
    album: str,
    owner_id: int | None = None,
    year: int | None = None,
) -> str:
    metadata = TrackMetaData(
        codec="flac",
        duration=2.0,
        bitrate_kbps=900.0,
        sample_rate_hz=44100,
        channels=2,
    )
    metadata.title = title
    metadata.artist = artist
    metadata.album = album
    metadata.year = year
    track = Track(file_path=tmp_path / f"{uuid_id}.flac", metadata=metadata)
    track.uuid_id = uuid_id
    kwargs = {} if owner_id is None else {"owner_id": owner_id}
    assert db.add_track(track=track, **kwargs)
    return uuid_id


def one(db: Database, query: str, params: tuple[object, ...] = ()) -> tuple | None:
    conn = sqlite3.connect(db.context.database_path)
    try:
        return conn.execute(query, params).fetchone()
    finally:
        conn.close()


def count(db: Database, query: str, params: tuple[object, ...] = ()) -> int:
    return must(one(db, query, params))[0]


def counter(db: Database) -> int:
    return count(db, "SELECT value FROM revision_counter WHERE id = 0")


def fts(db: Database, table: str, token: str) -> int:
    return count(db, f"SELECT count(*) FROM {table} WHERE {table} MATCH ?", (token,))


def track_present(db: Database, uuid_id: str) -> bool:
    return (
        count(db, "SELECT count(*) FROM tracks WHERE uuid_id = ?", (uuid_id,)),
        count(db, "SELECT count(*) FROM trackmetadata WHERE uuid_id = ?", (uuid_id,)),
    ) == (1, 1)


def tombstone(db: Database, uuid_id: str) -> tuple | None:
    return one(
        db,
        "SELECT revision, owner_id, deleted_at FROM track_tombstones WHERE uuid_id = ?",
        (uuid_id,),
    )


def delete_in(db: OwnedTestDatabase, uuid_id: str, owner_id: int | None = None) -> int:
    with db._connection(commit=True, immediate=True) as conn:
        return db._delete_track_in(
            conn, uuid_id, owner_id=db.owner_id if owner_id is None else owner_id
        )


@pytest.fixture
def library(db: OwnedTestDatabase, tmp_path: Path) -> OwnedTestDatabase:
    """Lonely: the only track of its artist and album. Shared1/Shared2: one
    artist and one album between them."""
    add(db, tmp_path, "lonely", "Solitude", "Hermitband", "Islandrecord")
    add(db, tmp_path, "shared1", "Firstsong", "Crowdband", "Togetheralbum")
    add(db, tmp_path, "shared2", "Secondsong", "Crowdband", "Togetheralbum")
    return db


# --- the delete ------------------------------------------------------------------


def test_it_returns_the_new_tombstone_revision_and_removes_the_track(
    library: OwnedTestDatabase,
) -> None:
    db = library
    before = counter(db)

    revision = delete_in(db, "lonely")

    assert revision == before + 1
    assert counter(db) == before + 1
    rev, owner, deleted_at = must(tombstone(db, "lonely"))
    assert (rev, owner) == (revision, db.owner_id)
    assert deleted_at > 0
    assert not track_present(db, "lonely")
    assert track_present(db, "shared1") and track_present(db, "shared2")


def test_the_last_track_of_an_artist_and_album_takes_them_and_their_search_rows(
    library: OwnedTestDatabase,
) -> None:
    db = library
    assert fts(db, "fts_tracks", "solitude") == 1
    assert fts(db, "fts_artists", "hermitband") == 1
    assert fts(db, "fts_albums", "islandrecord") == 1

    delete_in(db, "lonely")

    assert count(db, "SELECT count(*) FROM artists WHERE name = 'Hermitband'") == 0
    assert count(db, "SELECT count(*) FROM albums WHERE name = 'Islandrecord'") == 0
    assert fts(db, "fts_tracks", "solitude") == 0
    assert fts(db, "fts_artists", "hermitband") == 0
    assert fts(db, "fts_albums", "islandrecord") == 0


def test_a_shared_artist_and_album_stay_while_another_track_uses_them(
    library: OwnedTestDatabase,
) -> None:
    db = library

    delete_in(db, "shared1")

    assert count(db, "SELECT count(*) FROM artists WHERE name = 'Crowdband'") == 1
    assert count(db, "SELECT count(*) FROM albums WHERE name = 'Togetheralbum'") == 1
    assert fts(db, "fts_tracks", "firstsong") == 0
    assert fts(db, "fts_tracks", "secondsong") == 1
    assert fts(db, "fts_artists", "crowdband") == 1
    assert fts(db, "fts_albums", "togetheralbum") == 1

    delete_in(db, "shared2")

    assert count(db, "SELECT count(*) FROM artists WHERE name = 'Crowdband'") == 0
    assert count(db, "SELECT count(*) FROM albums WHERE name = 'Togetheralbum'") == 0
    assert fts(db, "fts_artists", "crowdband") == 0
    assert fts(db, "fts_albums", "togetheralbum") == 0


def test_deleting_the_newest_member_lowers_the_named_albums_year(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    add(db, tmp_path, "older", "Oldsong", "Yearband", "Yearalbum", year=2019)
    add(db, tmp_path, "newer", "Newsong", "Yearband", "Yearalbum", year=2023)
    assert one(db, "SELECT year FROM albums WHERE name = 'Yearalbum'") == (2023,)

    delete_in(db, "newer")

    assert one(db, "SELECT year FROM albums WHERE name = 'Yearalbum'") == (2019,)

    delete_in(db, "older")

    assert count(db, "SELECT count(*) FROM albums WHERE name = 'Yearalbum'") == 0


def test_deleting_the_last_dated_member_leaves_the_named_albums_year_unknown(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    add(db, tmp_path, "dated", "Datedsong", "Gapband", "Gapalbum", year=2021)
    add(db, tmp_path, "undated", "Undatedsong", "Gapband", "Gapalbum", year=None)
    assert one(db, "SELECT year FROM albums WHERE name = 'Gapalbum'") == (2021,)

    delete_in(db, "dated")

    assert count(db, "SELECT count(*) FROM albums WHERE name = 'Gapalbum'") == 1
    assert one(db, "SELECT year FROM albums WHERE name = 'Gapalbum'") == (None,)


# --- transaction ownership --------------------------------------------------------


def assert_untouched(db: Database, before: int) -> None:
    assert track_present(db, "lonely")
    assert tombstone(db, "lonely") is None
    assert counter(db) == before
    assert count(db, "SELECT count(*) FROM artists WHERE name = 'Hermitband'") == 1
    assert count(db, "SELECT count(*) FROM albums WHERE name = 'Islandrecord'") == 1
    assert fts(db, "fts_tracks", "solitude") == 1
    assert fts(db, "fts_artists", "hermitband") == 1


def test_a_failure_in_the_caller_after_the_delete_leaves_no_tombstone(
    library: OwnedTestDatabase,
) -> None:
    db = library
    before = counter(db)

    with pytest.raises(Boom), db._connection(commit=True, immediate=True) as conn:
        db._delete_track_in(conn, "lonely", owner_id=db.owner_id)
        raise Boom()

    assert_untouched(db, before)


def test_a_failure_inside_after_the_tombstone_raises_and_rolls_back_with_the_caller(
    library: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch
) -> None:
    db = library
    before = counter(db)

    def fail(conn: sqlite3.Connection, artist_id: int | None) -> NoReturn:
        raise Boom()

    monkeypatch.setattr(Database, "_orphan_gc_artist", staticmethod(fail))

    with pytest.raises(Boom):
        delete_in(db, "lonely")

    assert_untouched(db, before)


def test_it_never_commits_on_its_own(library: OwnedTestDatabase) -> None:
    db = library
    with db._connection(commit=True, immediate=True) as conn:
        db._delete_track_in(conn, "lonely", owner_id=db.owner_id)
        # Another connection still sees the last committed state.
        assert track_present(db, "lonely")
        assert tombstone(db, "lonely") is None
        conn.rollback()

    assert track_present(db, "lonely")
    assert tombstone(db, "lonely") is None


# --- not found and already deleted ------------------------------------------------


def test_an_unknown_uuid_raises_not_found_and_writes_nothing(library: OwnedTestDatabase) -> None:
    db = library
    before = counter(db)

    with pytest.raises(TrackNotFound):
        delete_in(db, "never-existed")

    assert counter(db) == before
    assert tombstone(db, "never-existed") is None


def test_another_users_track_is_not_found_and_untouched(
    library: OwnedTestDatabase, tmp_path: Path
) -> None:
    db = library
    other = add_test_user(db, "other")
    add(db, tmp_path, "theirs", "Theirsong", "Theirband", "Theiralbum", owner_id=other)
    before = counter(db)

    with pytest.raises(TrackNotFound):
        delete_in(db, "theirs")

    assert track_present(db, "theirs")
    assert tombstone(db, "theirs") is None
    assert counter(db) == before


def test_another_users_tombstone_is_not_found_like_an_unknown_uuid(
    library: OwnedTestDatabase, tmp_path: Path
) -> None:
    db = library
    other = add_test_user(db, "other")
    add(db, tmp_path, "theirs", "Theirsong", "Theirband", "Theiralbum", owner_id=other)
    their_revision = delete_in(db, "theirs", owner_id=other)
    before = counter(db)

    with pytest.raises(TrackNotFound) as raised:
        delete_in(db, "theirs")

    assert not isinstance(raised.value, TrackAlreadyDeleted)
    assert must(tombstone(db, "theirs"))[:2] == (their_revision, other)
    assert counter(db) == before


def test_an_own_tombstone_reports_already_deleted_with_its_revision_and_no_bump(
    library: OwnedTestDatabase,
) -> None:
    db = library
    first = delete_in(db, "lonely")
    stone = tombstone(db, "lonely")
    before = counter(db)

    with pytest.raises(TrackAlreadyDeleted) as raised:
        delete_in(db, "lonely")

    assert raised.value.revision == first
    assert tombstone(db, "lonely") == stone
    assert counter(db) == before


@pytest.mark.parametrize("owner", [ANY_OWNER, None, True, "1"])
def test_it_needs_a_real_owner_and_deletes_nothing_without_one(
    library: OwnedTestDatabase,
    # Reason: passes a wrong owner type on purpose to check the refusal
    owner,  # noqa: ANN001
) -> None:
    """A delete names its owner: "any owner" is for by-id reads only."""
    db = library
    before = counter(db)

    with db._connection(commit=True, immediate=True) as conn, pytest.raises(TypeError):
        db._delete_track_in(conn, "lonely", owner_id=owner)

    assert track_present(db, "lonely")
    assert counter(db) == before


# --- with the pending-deletion marker ----------------------------------------------


def test_it_deletes_a_track_whose_journal_row_exists_and_leaves_the_row(
    library: OwnedTestDatabase,
) -> None:
    db = library
    mark_pending_deletion(db.context.database_path, "lonely")

    with db._connection(commit=True, immediate=True) as conn:
        revision = db._delete_track_in(conn, "lonely", owner_id=db.owner_id)
        # The deletion worker marks its journal committed in the same transaction.
        conn.execute(
            "UPDATE deletion_journal SET stage = 'committed' WHERE uuid_id = ?", ("lonely",)
        )

    assert must(tombstone(db, "lonely"))[0] == revision
    assert not track_present(db, "lonely")
    assert one(db, "SELECT stage FROM deletion_journal WHERE uuid_id = 'lonely'") == ("committed",)

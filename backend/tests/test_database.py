import sqlite3
import threading
import unicodedata
from collections.abc import Callable, Iterator
from datetime import UTC, datetime
from pathlib import Path
from typing import Any, NoReturn, Self
from unittest.mock import patch

import pytest

from app.database import ANY_OWNER
from app.database.browse import (
    ALLOWED_METADATA_COLUMNS,
    AlbumOrderParameter,
    AlbumRowFilterParameter,
    ArtistOrderParameter,
    ArtistRowFilterParameter,
    OrderParameter,
    RowFilterParameter,
    SearchEntityType,
    SearchParameter,
    prepare_fts_query,
)
from app.database.core import TrackNotFound
from app.database.database import (
    Database,
    DatabaseContext,
)
from app.database.schema import SchemaVersionRefused
from app.database.track_writes import AudioColumns, ConversionResult
from app.database.tracks import (
    SIZE_UNCHANGED,
    ConversionJobActive,
    ConversionJobNotRunning,
    EditApplied,
    EmptyTrackEdit,
    RevisionConflict,
)
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from tests.database_fixtures import make_db
from tests.owned_database import OwnedTestDatabase
from tests.rows import must
from tests.track_removal import tombstone_uuids

# The audio columns a conversion commits in the conversion job tests.
AAC_192 = AudioColumns("aac", 192.0, 44100, 2)
MP3_128 = AudioColumns("mp3", 128.0, 44100, 2)
MP3_320 = AudioColumns("mp3", 320.0, 44100, 2)


def set_up_database(database_path: Path) -> OwnedTestDatabase:
    context = DatabaseContext(
        database_path=database_path,
        init_sql_path=Path(__file__).parent.parent / "app" / "database" / "init.sql",
    )
    return OwnedTestDatabase(context=context)


def seed_metadata() -> TrackMetaData:
    return TrackMetaData(
        codec="test",
        duration=2.0,
        bitrate_kbps=320.0,
        sample_rate_hz=44,
        channels=2,
    )


def create_track(
    path: str | Path,
    title: str,
    artist: str | None,
    album_artist: str | None = None,
) -> Track:
    metadata = seed_metadata()

    metadata.title = title
    metadata.artist = artist
    if album_artist:
        metadata.album_artist = album_artist

    return Track(file_path=Path(path), metadata=metadata)


def get_artist_id(database: OwnedTestDatabase, name: str) -> int | None:
    """Look up an artist_id by name (case-insensitive) from the artists table."""
    artists = database.get_artists(limit=1000)
    if artists is None:
        return None
    for a in artists:
        if a.name.lower() == name.lower():
            return a.id
    return None


def get_album_id(database: OwnedTestDatabase, album_name: str, artist_id: int | None) -> int | None:
    albums = database.get_albums(artist_id=artist_id, limit=1000)
    if albums is None:
        return None
    for a in albums:
        if a.name is not None and a.name.lower() == album_name.lower():
            return a.id
    return None


class TestDatabaseInitialize:
    def test_initialize__database_does_not_exist__gets_created(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        result = database.initialize()

        assert result

        assert database_path.exists()

        conn = sqlite3.connect(database_path)

        conn.row_factory = sqlite3.Row

        cur = conn.cursor()

        res = cur.execute("SELECT name FROM sqlite_master WHERE type='table';")

        db_names = [row["name"] for row in res.fetchall()]

        assert "tracks" in db_names
        assert "trackmetadata" in db_names
        assert "artists" in db_names
        assert "albums" in db_names
        assert "app_settings" in db_names

        # Both single-text-PK tables must declare NOT NULL explicitly. SQLite
        # treats a bare ``TEXT PRIMARY KEY`` as nullable (a historical quirk
        # — only INTEGER PRIMARY KEY auto-rejects NULL), so without this an
        # INSERT with NULL keys would succeed at the storage layer and only
        # break later.
        for table in ("app_settings", "auth_sessions"):
            cols = conn.execute(f"PRAGMA table_info({table})").fetchall()
            pk_cols = [c for c in cols if c["pk"] >= 1]
            assert len(pk_cols) == 1, f"{table} should have a single PK column"
            assert pk_cols[0]["notnull"] == 1, (
                f"{table}.{pk_cols[0]['name']} must be declared NOT NULL"
            )

        conn.close()

    def test_initialize__fresh_db__user_version_matches_latest_schema(self, tmp_path: Path) -> None:
        """A fresh DB already has the latest schema, so its ``user_version``
        must say so, or a later migration would re-run against it."""
        from app.database.database import Database

        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        assert database.initialize()

        conn = sqlite3.connect(database_path)
        version = conn.execute("PRAGMA user_version").fetchone()[0]
        conn.close()
        assert version == Database.LATEST_SCHEMA_VERSION

    def test_initialize__database_does_exist__does_not_overwrite(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"

        conn = sqlite3.connect(database_path)
        cur = conn.cursor()
        fake_table_str = "this_table_is_not_real"
        cur.execute(f"CREATE TABLE {fake_table_str} ('id' INTEGER PRIMARY KEY);")
        conn.commit()
        conn.close()

        database = set_up_database(database_path=database_path)
        # An unversioned file that already holds tables is refused, never initialized over.
        with pytest.raises(SchemaVersionRefused):
            database.initialize()

        conn = sqlite3.connect(database_path)
        conn.row_factory = sqlite3.Row
        cur = conn.cursor()

        res = cur.execute("SELECT name FROM sqlite_master WHERE type='table';")

        table_names = [row["name"] for row in res.fetchall()]

        assert fake_table_str in table_names

    def test_initialize__database_error__raises(self, tmp_path: Path) -> None:
        # A failed initialization is fatal; it never returns False.
        database_path = tmp_path / "database.db"

        with patch("app.database.core.sqlite3") as sqlite:
            sqlite.connect.side_effect = Exception("Database error!")

            database = set_up_database(database_path=database_path)
            with pytest.raises(Exception, match="Database error!"):
                database.initialize()

            assert not database_path.exists()


class TestDatabaseAddTrack:
    def test_add_track__empty__returns_false(self, tmp_path: Path) -> None:
        file_path = tmp_path / "fake_track"
        empty_track = Track(file_path=file_path, metadata=TrackMetaData())
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        track_added = database.add_track(track=empty_track, timeout=0.1)
        assert not track_added

        conn = sqlite3.connect(database_path)

        cur = conn.cursor()

        res = cur.execute("SELECT * FROM tracks WHERE file_path = ?;", (str(file_path),))

        found_tracks = res.fetchall()
        assert len(found_tracks) == 0

    def test_add_track__db_not_initialized__returns_false(self, tmp_path: Path) -> None:
        file_path = tmp_path / "track.mp3"
        metadata = TrackMetaData(
            codec="test",
            duration=2.0,
            bitrate_kbps=320.0,
            sample_rate_hz=44,
            channels=2,
        )

        track = Track(
            file_path=file_path,
            metadata=metadata,
        )

        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        # Never initialized, so no owner was seeded: pass one explicitly; the
        # point is the missing schema.
        track_added = database.add_track(track=track, timeout=5, owner_id=1)
        assert not track_added

        conn = sqlite3.connect(database_path)

        cur = conn.cursor()

        res = cur.execute("SELECT name FROM sqlite_master WHERE type='table';")
        tracks_added = res.fetchall()

        assert len(tracks_added) == 0

    def test_add_track__db_busy__returns_false(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        database.initialize()

        blocking_conn = sqlite3.connect(database_path)
        blocking_conn.execute("BEGIN EXCLUSIVE")

        file_path = tmp_path / "track.mp3"
        metadata = TrackMetaData(
            codec="test",
            duration=2.0,
            bitrate_kbps=320.0,
            sample_rate_hz=44,
            channels=2,
        )

        track = Track(
            file_path=file_path,
            metadata=metadata,
        )

        # The blocker holds BEGIN EXCLUSIVE across the call, so a zero wait is refused at once.
        try:
            track_added = database.add_track(track=track, timeout=0)
        finally:
            blocking_conn.close()
        assert not track_added

    def test_add_track__invalid_uuid__returns_false(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)
        database.initialize()

        file_path_1 = tmp_path / "track_1.mp4"
        file_path_2 = tmp_path / "track_2.mp4"

        metadata = TrackMetaData(
            codec="test",
            duration=2.0,
            bitrate_kbps=320.0,
            sample_rate_hz=44,
            channels=2,
        )

        track_1 = Track(
            uuid_id="a",
            file_path=file_path_1,
            metadata=metadata,
        )

        track_2 = Track(
            uuid_id="a",
            file_path=file_path_2,
            metadata=metadata,
        )

        track_1_added = database.add_track(track=track_1, timeout=1)
        track_2_added = database.add_track(track=track_2, timeout=1)

        assert track_1_added
        assert not track_2_added

    def test_add_track__caller_passes_file_hash__nothing_stores_it(self, tmp_path: Path) -> None:
        database = set_up_database(tmp_path / "database.db")
        assert database.initialize()

        track = Track(
            file_hash="stale-hash",
            file_path=tmp_path / "track.mp4",
            metadata=seed_metadata(),
        )
        assert database.add_track(track=track, timeout=1)

        conn = sqlite3.connect(tmp_path / "database.db")
        try:
            columns = [r[1] for r in conn.execute("PRAGMA table_info(tracks)")]
        finally:
            conn.close()
        assert "file_hash" not in columns
        assert database.get_track_by_uuid(track.uuid_id) is not None

    def test_get_track_by_uuid__track_exposes_no_file_hash(self, tmp_path: Path) -> None:
        database = set_up_database(tmp_path / "database.db")
        assert database.initialize()
        track = create_track(tmp_path / "track.mp4", "Title", "Artist")
        assert database.add_track(track=track, timeout=1)

        stored = database.get_track_by_uuid(track.uuid_id)

        assert stored is not None
        assert "file_hash" not in stored.model_dump()

    def test_add_track__valid_tracks__add_to_database(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)
        database.initialize()

        def execute_query(query: str) -> list[Any]:
            conn = sqlite3.connect(database_path)
            cur = conn.cursor()
            res = cur.execute(query)
            tracks = res.fetchall()
            conn.close()
            return tracks

        track_1_path = tmp_path / "track_1.mp3"
        track_2_path = tmp_path / "track_2.mp3"
        track_3_path = tmp_path / "track_3.mp3"
        track_4_path = tmp_path / "track_4.mp3"

        track_1 = create_track(track_1_path, "title_1", "artist")
        track_2 = create_track(track_2_path, "title_2", "artist")
        track_3 = create_track(track_3_path, "title_3", "artist")
        track_4 = create_track(track_4_path, "title_4", "artist")

        database.add_track(track_1, 1)

        query_result = execute_query("SELECT file_path FROM tracks;")
        assert len(query_result) == 1
        assert query_result[0] == (str(track_1_path),)

        query_result = execute_query("SELECT title FROM trackmetadata;")
        assert len(query_result) == 1
        assert query_result[0] == ("title_1",)

        database.add_track(track_2, 1)
        database.add_track(track_3, 1)
        database.add_track(track_4, 1)

        query_result = execute_query("SELECT file_path FROM tracks;")
        assert len(query_result) == 4

        assert set(query_result) == {
            (str(track_1_path),),
            (str(track_2_path),),
            (str(track_3_path),),
            (str(track_4_path),),
        }

        query_result = execute_query("SELECT title FROM trackmetadata;")
        assert len(query_result) == 4
        assert set(query_result) == {("title_1",), ("title_2",), ("title_3",), ("title_4",)}

        query_result = execute_query("SELECT name FROM artists;")
        assert len(query_result) == 1
        assert query_result[0] == ("artist",)

        # A single grouping, since no album is set
        query_result = execute_query("SELECT id, is_single_grouping FROM albums;")
        assert len(query_result) == 1
        assert query_result[0][1] == 1  # is_single_grouping

    def test_add_track__album_artist_set__uses_album_artist_for_artist_row(
        self, tmp_path: Path
    ) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "song", "feat_artist", "MainArtist")
        assert database.add_track(track=track)

        artists = database.get_artists(limit=1000)
        assert artists is not None
        artist_names = [a.name for a in artists]
        assert "MainArtist" in artist_names
        assert "feat_artist" not in artist_names

    def test_add_track__same_album_same_artist__creates_one_album_row(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        for i in range(3):
            track = create_track(tmp_path / f"t{i}.mp3", f"song_{i}", "artist")
            track.metadata.album = "TheAlbum"
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, "artist")
        assert artist_id is not None
        albums = database.get_albums(artist_id=artist_id)
        assert albums is not None
        regular = [a for a in albums if not a.is_single_grouping]
        assert len(regular) == 1
        assert regular[0].name == "TheAlbum"

    def test_add_track__no_album__creates_single_grouping(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        for i in range(3):
            track = create_track(tmp_path / f"t{i}.mp3", f"song_{i}", "artist")
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, "artist")
        assert artist_id is not None
        albums = database.get_albums(artist_id=artist_id)
        assert albums is not None
        assert len(albums) == 1
        assert albums[0].is_single_grouping is True
        assert albums[0].name is None

    def test_add_track__higher_year_track__updates_album_year(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track1 = create_track(tmp_path / "t1.mp3", "song_1", "artist")
        track1.metadata.album = "AlbumX"
        track1.metadata.year = 2015
        assert database.add_track(track=track1)

        artist_id = get_artist_id(database, "artist")
        assert artist_id is not None
        albums = must(database.get_albums(artist_id=artist_id))
        regular = [a for a in albums if not a.is_single_grouping]
        assert regular[0].year == 2015

        track2 = create_track(tmp_path / "t2.mp3", "song_2", "artist")
        track2.metadata.album = "AlbumX"
        track2.metadata.year = 2020
        assert database.add_track(track=track2)

        albums = must(database.get_albums(artist_id=artist_id))
        regular = [a for a in albums if not a.is_single_grouping]
        assert len(regular) == 1
        assert regular[0].year == 2020


class TestDatabaseDeleteTrack:
    """What deleting a track's rows does to the catalog. ``database.delete_track``
    is the test adapter's set-up helper (``tests/track_removal.py``): it runs
    the product's ``_delete_track_in``, the statements a committed deletion
    runs."""

    def test_delete_track__valid_uuid__deletes_tracks_and_trackmetadata(
        self, tmp_path: Path
    ) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)
        database.initialize()

        def execute_query(query: str, params: tuple[str, ...] = ()) -> list[Any]:
            conn = sqlite3.connect(database_path)
            cur = conn.cursor()
            res = cur.execute(query, params)
            rows = res.fetchall()
            conn.close()
            return rows

        file_path = tmp_path / "track_1.mp3"
        metadata = TrackMetaData(
            title="title",
            artist="artist",
            codec="test",
            duration=2.0,
            bitrate_kbps=320.0,
            sample_rate_hz=44,
            channels=2,
        )

        uuid_id = "test_uuid"
        track = Track(
            uuid_id=uuid_id,
            file_path=file_path,
            metadata=metadata,
        )

        track_added = database.add_track(track=track, timeout=1)
        assert track_added

        track_deleted = database.delete_track(uuid_id=uuid_id)
        assert track_deleted

        query_result = execute_query("SELECT uuid_id FROM tracks WHERE uuid_id = ?;", (uuid_id,))
        assert len(query_result) == 0

        query_result = execute_query(
            "SELECT uuid_id FROM trackmetadata WHERE uuid_id = ?;", (uuid_id,)
        )
        assert len(query_result) == 0

        query_result = execute_query("SELECT * FROM artists;")
        assert len(query_result) == 0

        query_result = execute_query("SELECT * FROM albums;")
        assert len(query_result) == 0

    def test_delete_track__last_track_for_artist__removes_orphaned_artist(
        self, tmp_path: Path
    ) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "song", "LonelyArtist")
        track.uuid_id = "lonely_uuid"
        assert database.add_track(track=track)

        artists = database.get_artists(limit=1000)
        assert artists is not None
        assert len(artists) == 1

        assert database.delete_track(uuid_id="lonely_uuid")

        artists = database.get_artists(limit=1000)
        assert artists is not None
        assert len(artists) == 0

    def test_delete_track__last_track_for_album__removes_orphaned_album(
        self, tmp_path: Path
    ) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "song", "artist")
        track.metadata.album = "LonelyAlbum"
        track.uuid_id = "lonely_album_uuid"
        assert database.add_track(track=track)

        artist_id = get_artist_id(database, "artist")
        assert artist_id is not None
        albums = database.get_albums(artist_id=artist_id)
        assert albums is not None
        assert len(albums) == 1

        assert database.delete_track(uuid_id="lonely_album_uuid")

        # Artist should also be gone (orphan cleanup)
        artists = database.get_artists(limit=1000)
        assert artists is not None
        assert len(artists) == 0

        conn = sqlite3.connect(tmp_path / "database.db")
        cur = conn.cursor()
        res = cur.execute("SELECT COUNT(*) FROM albums;")
        assert res.fetchone()[0] == 0
        conn.close()

    @pytest.mark.parametrize("album_artist", ["Compilator", "  Compilator  "])
    def test_delete_track__album_artist_track__leaves_no_fts_ghost(
        self, tmp_path: Path, album_artist: str
    ) -> None:
        """The contentless FTS delete must repeat the insert's values exactly; the
        track's FTS artist is its (stripped) album artist."""
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()
        track = create_track(tmp_path / "t.mp3", "Ghostsong", "Guestsinger")
        track.metadata.album = "Mixtape"
        track.metadata.album_artist = album_artist
        track.uuid_id = "compilation_uuid"
        assert database.add_track(track=track)

        def matches(token: str) -> list[tuple[int]]:
            conn = sqlite3.connect(tmp_path / "database.db")
            try:
                return conn.execute(
                    "SELECT rowid FROM fts_tracks WHERE fts_tracks MATCH ?", (token,)
                ).fetchall()
            finally:
                conn.close()

        assert matches("compilator")
        assert database.delete_track(uuid_id="compilation_uuid")

        for token in ("compilator", "guestsinger", "ghostsong", "mixtape"):
            assert matches(token) == [], token


class TestDatabaseTombstones:
    def test_delete_track__valid_uuid__inserts_tombstone(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "song", "artist")
        track.uuid_id = "tomb_uuid"
        assert database.add_track(track=track)

        assert database.delete_track(uuid_id="tomb_uuid")

        tombstones = tombstone_uuids(database)
        assert "tomb_uuid" in tombstones

    def test_delete_track__missing_uuid__no_tombstone(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        assert database.delete_track(uuid_id="never_existed") is False
        assert tombstone_uuids(database) == []

    def test_delete_track__re_delete__bumps_tombstone_timestamp(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        # Manually seed an old tombstone, then re-add and re-delete the same
        # uuid to verify INSERT OR REPLACE updates deleted_at.
        with database._connection(commit=True) as conn:
            conn.execute(
                "INSERT INTO track_tombstones (uuid_id, deleted_at, owner_id) VALUES (?, ?, ?)",
                ("revived_uuid", 1, database.owner_id),
            )

        track = create_track(tmp_path / "t.mp3", "song", "artist")
        track.uuid_id = "revived_uuid"
        assert database.add_track(track=track)
        assert database.delete_track(uuid_id="revived_uuid")

        with database._connection() as conn:
            row = conn.execute(
                "SELECT deleted_at FROM track_tombstones WHERE uuid_id = ?",
                ("revived_uuid",),
            ).fetchone()
            assert row is not None
            assert row[0] > 1


class TestDatabaseGetTracks:
    def test_get_tracks__db_not_initialized__raises(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        search_parameters = [SearchParameter(column="title", operator="=", value="test")]

        # Never initialized, so no owner was seeded: pass one explicitly. The
        # missing table is a database fault, so it reaches the caller.
        with pytest.raises(sqlite3.OperationalError):
            database.get_tracks(search_parameters=search_parameters, owner_id=1)

    def test_get_tracks__empty_db__returns_empty_list(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()

        search_parameters = [SearchParameter(column="title", operator="=", value="test")]

        returned_tracks = database.get_tracks(search_parameters=search_parameters)
        assert len(returned_tracks) == 0

    def test_get_tracks__invalid_columns__throws_error(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()

        with pytest.raises(ValueError):
            search_parameters = [
                SearchParameter(column="invalid_column", operator="=", value="test")
            ]
            database.get_tracks(search_parameters=search_parameters)

        with pytest.raises(ValueError):
            order_parameters = [OrderParameter(column="invalid_column")]
            database.get_tracks(order_parameters=order_parameters)

    def test_get_tracks__valid_search__returns_results(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()

        track_1_path = tmp_path / "track_1.mp3"
        track_2_path = tmp_path / "track_2.mp3"
        track_3_path = tmp_path / "track_3.mp3"
        track_4_path = tmp_path / "track_4.mp3"
        track_5_path = tmp_path / "track_5.mp3"

        track_1 = create_track(track_1_path, "title_1", "artist")
        track_2 = create_track(track_2_path, "title_2", "artist")
        track_3 = create_track(track_3_path, "title_3", "artist")
        track_4 = create_track(track_4_path, "title_4", "artist")
        track_5 = create_track(track_5_path, "title_5", "different_artist")

        assert database.add_track(track=track_1, timeout=1)
        assert database.add_track(track=track_2, timeout=1)
        assert database.add_track(track=track_3, timeout=1)
        assert database.add_track(track=track_4, timeout=1)
        assert database.add_track(track=track_5, timeout=1)

        # Searching by artist returns only the specified artists
        search_parameters = [SearchParameter(column="artist", operator="=", value="artist")]

        returned_tracks = database.get_tracks(search_parameters=search_parameters)

        assert len(returned_tracks) == 4

        titles = []
        for track in returned_tracks:
            assert track.metadata.artist == "artist"
            titles.append(track.metadata.title)

        assert len(titles) == 4

        # Artist + title search returns just the specific track
        search_parameters = [
            SearchParameter(column="artist", operator="=", value="artist"),
            SearchParameter(column="title", operator="=", value="title_1"),
        ]
        returned_tracks = database.get_tracks(search_parameters=search_parameters)

        assert len(returned_tracks) == 1

        assert returned_tracks[0].metadata.title == "title_1"

        # Empty search returns all tracks
        search_parameters = []
        returned_tracks = database.get_tracks(search_parameters=search_parameters)

        titles = []
        for track in returned_tracks:
            titles.append(track.metadata.title)

        assert len(titles) == 5

        artists = set()
        for track in returned_tracks:
            artists.add(track.metadata.artist)

        assert len(artists) == 2
        assert "artist" in artists
        assert "different_artist" in artists

    def test_get_tracks__order_by__returns_ordered_results(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()

        for i in range(5):
            track = create_track(tmp_path / f"track_{i}.mp3", f"title_{i}", "artist")
            assert database.add_track(track=track, timeout=1)

        order_by_asc = [OrderParameter(column="title", isAscending=True)]

        returned_tracks = database.get_tracks(order_parameters=order_by_asc)
        assert returned_tracks
        assert len(returned_tracks) == 5

        returned_titles = [t.metadata.title for t in returned_tracks if t.metadata.title]
        assert sorted(returned_titles) == returned_titles

        order_by_desc = [OrderParameter(column="title", isAscending=False)]

        returned_tracks = database.get_tracks(order_parameters=order_by_desc)
        assert returned_tracks
        assert len(returned_tracks) == 5

        returned_titles = [t.metadata.title for t in returned_tracks if t.metadata.title]
        assert sorted(returned_titles, reverse=True) == returned_titles

    def test_get_tracks__limit_offset__works(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()

        expected_tracks: list[Track] = []
        for i in range(5):
            track = create_track(tmp_path / f"track_{i}.mp3", f"title_{i}", "artist")
            assert database.add_track(track=track, timeout=1)
            expected_tracks.append(track)

        returned_tracks: list[Track] = []
        for i in range(5):
            returned_track = database.get_tracks(limit=1, offset=i)
            assert len(returned_track) == 1
            returned_tracks.append(returned_track[0])

        assert len(returned_tracks) == len(expected_tracks)
        returned_uuids = {t.uuid_id for t in returned_tracks}
        for track in expected_tracks:
            assert track.uuid_id in returned_uuids

    def test_get_tracks__bad_limit_offset__fails(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        for i in range(5):
            artist = f"artist_{i}"
            title = f"song_{i}"
            file_path = tmp_path / title
            track = create_track(file_path, title, artist)

            track_added = database.add_track(track=track)
            assert track_added

        with pytest.raises(ValueError):
            database.get_tracks(limit=0)

        with pytest.raises(ValueError):
            database.get_tracks(limit=-1)

        with pytest.raises(ValueError):
            database.get_tracks(limit=2000)

        with pytest.raises(ValueError):
            database.get_tracks(offset=-1)

        returned_artists = database.get_tracks(offset=1000)
        assert returned_artists is not None
        assert len(returned_artists) == 0

    def test_get_tracks__track_search_parameters__work(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()

        now = int(datetime.now(UTC).timestamp())
        expected_tracks: list[Track] = []
        for i in range(5):
            track = create_track(tmp_path / f"track_{i}.mp3", f"title_{i}", "artist")
            track.created_at = now
            assert database.add_track(track=track, timeout=1)
            expected_tracks.append(track)

        search_parameter = [SearchParameter(column="created_at", operator=">", value=str(now - 1))]

        returned_tracks = database.get_tracks(search_parameters=search_parameter)
        assert len(returned_tracks) == 5

        search_parameter = [SearchParameter(column="created_at", operator=">", value=str(now + 1))]

        returned_tracks = database.get_tracks(search_parameters=search_parameter)
        assert len(returned_tracks) == 0

    def test_get_tracks__row_filter_parameters__work(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()

        for i in range(2):
            artist = f"artist_{i}"
            for j in range(2):
                album = f"album_{i}"
                for k in range(3):
                    title = f"song_{i}_{j}_{k}"
                    file_path = tmp_path / (title + ".mp3")
                    track = create_track(path=file_path, title=title, artist=artist)
                    track.metadata.album = album
                    assert database.add_track(track=track)

        columns: list[str] = [
            "artist",
            "album",
            "disc_number",
            "track_number",
            "uuid_id",
        ]

        order_parameters = [OrderParameter(column=column, isAscending=True) for column in columns]

        returned_tracks = database.get_tracks(order_parameters=order_parameters, limit=4)

        all_returned_uuids = set()
        all_returned_uuids.update([track.uuid_id for track in returned_tracks])

        last_track = returned_tracks[-1]
        row_filter_parameters: list[RowFilterParameter] = []
        for column in columns:
            if column in ALLOWED_METADATA_COLUMNS:
                raw = getattr(last_track.metadata, column)
            else:
                raw = getattr(last_track, column)
            # An unknown disc or track number is a NULL cursor value, not "None".
            value = None if raw is None else str(raw)
            row_filter_parameters.append(RowFilterParameter(column=column, value=value))

        returned_tracks = database.get_tracks(
            order_parameters=order_parameters,
            row_filter_parameters=row_filter_parameters,
        )

        returned_uuids = [track.uuid_id for track in returned_tracks]
        assert not set(returned_uuids) & all_returned_uuids
        # The second page holds every remaining track, each once.
        assert len(returned_uuids) == len(set(returned_uuids)) == 12 - 4
        everything = database.get_tracks(order_parameters=order_parameters)
        assert all_returned_uuids | set(returned_uuids) == {t.uuid_id for t in everything}

    def test_get_tracks__artist_filter__returns_matching_tracks(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)
        database.initialize()

        track_a = create_track(tmp_path / "a.mp3", "song_a", "ArtistA")
        track_b = create_track(tmp_path / "b.mp3", "song_b", "ArtistB")
        assert database.add_track(track=track_a)
        assert database.add_track(track=track_b)

        artist_a_id = get_artist_id(database, "ArtistA")
        assert artist_a_id is not None
        results = database.get_tracks(artist_id=artist_a_id)
        assert len(results) == 1
        assert results[0].metadata.title == "song_a"

    def test_get_tracks__artist_and_album_filter__returns_matching_tracks(
        self, tmp_path: Path
    ) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)
        database.initialize()

        track_a = create_track(tmp_path / "a.mp3", "song_a", "Artist")
        track_a.metadata.album = "Album1"
        track_b = create_track(tmp_path / "b.mp3", "song_b", "Artist")
        track_b.metadata.album = "Album2"
        track_c = create_track(tmp_path / "c.mp3", "song_c", "Other")
        track_c.metadata.album = "Album1"
        assert database.add_track(track=track_a)
        assert database.add_track(track=track_b)
        assert database.add_track(track=track_c)

        artist_id = get_artist_id(database, "Artist")
        album_id = get_album_id(database, "Album1", artist_id)
        assert artist_id is not None
        assert album_id is not None
        results = database.get_tracks(artist_id=artist_id, album_id=album_id)
        assert len(results) == 1
        assert results[0].metadata.title == "song_a"

    def test_get_tracks__artist_with_null_album__returns_tracks_without_album(
        self, tmp_path: Path
    ) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)
        database.initialize()

        track_with_album = create_track(tmp_path / "a.mp3", "song_a", "Artist")
        track_with_album.metadata.album = "SomeAlbum"
        track_no_album = create_track(tmp_path / "b.mp3", "song_b", "Artist")
        assert database.add_track(track=track_with_album)
        assert database.add_track(track=track_no_album)

        # Use search parameter to filter for null album
        artist_id = get_artist_id(database, "Artist")
        assert artist_id is not None
        results = database.get_tracks(
            artist_id=artist_id,
            search_parameters=[SearchParameter(column="album", operator="=", value=None)],
        )
        assert len(results) == 1
        assert results[0].metadata.title == "song_b"

    def test_get_tracks__album_without_artist__raises_value_error(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)
        database.initialize()

        with pytest.raises(ValueError):
            database.get_tracks(album_id=1)

    def test_get_tracks__album_artist_filter__uses_album_artist(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)
        database.initialize()

        track_aa = create_track(tmp_path / "a.mp3", "song_a", "feat_artist", "MainArtist")
        track_aa.metadata.album = "TheAlbum"
        track_plain = create_track(tmp_path / "b.mp3", "song_b", "MainArtist")
        track_plain.metadata.album = "TheAlbum"
        track_other = create_track(tmp_path / "c.mp3", "song_c", "Other")
        track_other.metadata.album = "TheAlbum"
        assert database.add_track(track=track_aa)
        assert database.add_track(track=track_plain)
        assert database.add_track(track=track_other)

        artist_id = get_artist_id(database, "MainArtist")
        album_id = get_album_id(database, "TheAlbum", artist_id)
        assert artist_id is not None
        assert album_id is not None
        results = database.get_tracks(artist_id=artist_id, album_id=album_id)
        assert len(results) == 2
        titles = {r.metadata.title for r in results}
        assert titles == {"song_a", "song_b"}

    def test_get_tracks__album_artist_excludes_plain_artist(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)
        database.initialize()

        track = create_track(tmp_path / "a.mp3", "song_a", "feat_artist", "MainArtist")
        track.metadata.album = "TheAlbum"
        assert database.add_track(track=track)

        # feat_artist should not have an artist entry since album_artist takes priority
        feat_id = get_artist_id(database, "feat_artist")
        assert feat_id is None

        # Even with search parameter on raw artist field, the artist_id filter should work correctly
        main_id = get_artist_id(database, "MainArtist")
        assert main_id is not None
        search = [SearchParameter(column="artist", operator="=", value="feat_artist")]
        results = database.get_tracks(artist_id=main_id, search_parameters=search)
        assert len(results) == 1


class TestGetTracksCount:
    def test_get_tracks_count__empty_db__returns_0(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()
        assert database.get_tracks_count() == 0

    def test_get_tracks_count__non_empty_db__returns_count(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()

        for i in range(5):
            track = create_track(tmp_path / f"track_{i}.mp3", f"title_{i}", "artist")
            assert database.add_track(track=track, timeout=1)

        assert database.get_tracks_count() == 5

    def test_get_tracks_count__search_parameters__filter_count(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()

        for i in range(5):
            track = create_track(tmp_path / f"track_{i}.mp3", f"title_{i}", "artist_1")
            assert database.add_track(track=track, timeout=1)

        for i in range(5):
            track = create_track(tmp_path / f"other_{i}.mp3", f"title_{i}", "artist_2")
            assert database.add_track(track=track, timeout=1)

        expected_count = 5
        search_parameters: list[SearchParameter] = [
            SearchParameter(column="artist", operator="=", value="artist_1")
        ]

        returned_count = database.get_tracks_count(search_parameters=search_parameters)
        assert returned_count == expected_count

        search_parameters = [SearchParameter(column="artist", operator="=", value="artist_2")]

        returned_count = database.get_tracks_count(search_parameters=search_parameters)
        assert returned_count == expected_count


class TestGetArtists:
    def test_get_artists__empty_db__returns_empty(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        returned_artists = database.get_artists()
        assert returned_artists is not None
        assert len(returned_artists) == 0

    def test_get_artists__no_artists__returns_empty(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()
        for i in range(5):
            track = create_track(tmp_path / f"song_{i}.mp3", f"song_{i}", None)
            track_added = database.add_track(track=track)
            assert track_added

        returned_artists = database.get_artists()
        assert returned_artists is not None
        assert len(returned_artists) == 0

    def test_get_artists__artists_exist__returns_artists(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()
        expected_artists = set()
        for i in range(5):
            artist = f"artist_{i}"
            expected_artists.add(artist)
            for j in range(3):
                title = f"song_{j}"
                file_path = tmp_path / f"song_{i}_{j}.mp3"
                track = create_track(file_path, title, artist)
                track_added = database.add_track(track=track)
                assert track_added

        returned_artists = database.get_artists()
        assert returned_artists is not None
        returned_names = sorted([a.name for a in returned_artists])
        assert returned_names == sorted(expected_artists)

    def test_get_artists__album_artists_exist__returns_only_album_artists(
        self, tmp_path: Path
    ) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()
        expected_album_artists = set()

        # Each song has an album artist, so none of the artists here should
        # be returned. Only the album artists should be returned
        for i in range(5):
            album_artist = f"album_artist_{i}"
            expected_album_artists.add(album_artist)
            for j in range(3):
                artist = f"artist_{j}"
                title = f"song_{j}"
                file_path = tmp_path / f"song_{i}_{j}.mp3"
                track = create_track(file_path, title, artist, album_artist)
                track_added = database.add_track(track=track)
                assert track_added

        returned_artists = database.get_artists()
        assert returned_artists is not None
        returned_names = sorted([a.name for a in returned_artists])
        assert returned_names == sorted(expected_album_artists)

    def test_get_artsits__album_artists_and_artists__returns_both(self, tmp_path: Path) -> None:
        # Make sure that one "artist" is also an artist for a track on an album that
        # has an album artist
        database = make_db(tmp_path, name="database.db")
        expected_artists = set()

        for i in range(4):
            if i % 2 == 0:
                album_artist = f"album_artist_{i}"
                expected_artists.add(album_artist)
                for j in range(3):
                    artist = f"artist_{j}"
                    title = f"song_{j}"
                    file_path = f"song_{i}_{j}.mp3"
                    track = create_track(file_path, title, artist, album_artist)
                    track_added = database.add_track(track=track)
                    assert track_added
            else:
                artist = f"artist_{i}"
                expected_artists.add(artist)
                for j in range(3):
                    title = f"song_{j}"
                    file_path = tmp_path / f"song_{i}_{j}.mp3"
                    track = create_track(file_path, title, artist)
                    track_added = database.add_track(track=track)
                    assert track_added

        returned_artists = database.get_artists()
        assert returned_artists is not None
        returned_names = sorted([a.name for a in returned_artists])
        assert returned_names == sorted(expected_artists)

    def test_get_artist__no_duplicate_artists(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        album_artist = "artist"
        artist = "artist"

        track_1 = create_track(tmp_path / "track_1.mp3", "track_1", artist)
        track_2 = create_track(tmp_path / "track_2.mp3", "track_2", artist, album_artist)

        assert database.add_track(track=track_1)
        assert database.add_track(track=track_2)

        returned_artist = database.get_artists()
        assert returned_artist
        assert len(returned_artist) == 1
        assert returned_artist[0].name == "artist"

    def test_get_artist__different_casing__returns_first_artist(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        artist = "ArTiSt"
        duplicate_artists = [artist, artist.lower(), artist.upper()]

        for i, duplicate_artist in enumerate(duplicate_artists):
            title = f"song_{i}"
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, duplicate_artist)
            assert database.add_track(track=track)

        result = database.get_artists()
        assert result is not None
        assert len(result) == 1
        assert result[0].name == artist  # first inserted wins

    def test_get_artists__limit_offset__works(self, tmp_path: Path) -> None:
        database = make_db(tmp_path, name="database.db")
        expected_artists = set()

        for i in range(4):
            if i % 2 == 0:
                album_artist = f"album_artist_{i}"
                expected_artists.add(album_artist)
                for j in range(3):
                    artist = f"artist_{j * 4}"
                    title = f"song_{j}"
                    file_path = f"song_{i}_{j}.mp3"
                    track = create_track(file_path, title, artist, album_artist)
                    track_added = database.add_track(track=track)
                    assert track_added
            else:
                artist = f"artist_{i}"
                expected_artists.add(artist)
                for j in range(3):
                    title = f"song_{j}"
                    file_path = tmp_path / f"song_{i}_{j}.mp3"
                    track = create_track(file_path, title, artist)
                    track_added = database.add_track(track=track)
                    assert track_added

        returned_artists = []
        for i in range(len(expected_artists)):
            artist_list = database.get_artists(limit=1, offset=i)
            assert artist_list
            assert len(artist_list) == 1
            returned_artists.append(artist_list[0].name)

        returned_names = sorted(returned_artists)
        expected_sorted = sorted(expected_artists)
        assert len(expected_artists) == len(returned_artists)
        assert len(returned_artists) == len(set(returned_artists))
        assert expected_sorted == returned_names

    def test_get_artists__bad_limit_offset__fails(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        for i in range(5):
            artist = f"artist_{i}"
            title = f"song_{i}"
            file_path = tmp_path / title
            track = create_track(file_path, title, artist)

            track_added = database.add_track(track=track)
            assert track_added

        with pytest.raises(ValueError):
            database.get_artists(limit=0)

        with pytest.raises(ValueError):
            database.get_artists(limit=-1)

        with pytest.raises(ValueError):
            database.get_artists(limit=2000)

        with pytest.raises(ValueError):
            database.get_artists(offset=-1)

        returned_artists = database.get_artists(offset=1000)
        assert returned_artists is not None
        assert len(returned_artists) == 0

    def test_get_artists__cursor_pagination__skips_before_cursor(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        for name in ["Alice", "Bob", "Charlie"]:
            track = create_track(tmp_path / f"{name}.mp3", f"song_{name}", name)
            assert database.add_track(track=track)

        order_params = [ArtistOrderParameter(column="name", isAscending=True)]
        row_filters = [ArtistRowFilterParameter(column="name", value="Bob")]

        result = database.get_artists(
            order_parameters=order_params,
            row_filter_parameters=row_filters,
        )
        assert result is not None
        assert len(result) == 1
        assert result[0].name == "Charlie"

    def test_get_artists__cursor_pagination__across_pages(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        names = ["Alice", "Bob", "Charlie", "Dave", "Eve"]
        for name in names:
            track = create_track(tmp_path / f"{name}.mp3", f"song_{name}", name)
            assert database.add_track(track=track)

        order_params = [ArtistOrderParameter(column="name", isAscending=True)]
        all_artists = []

        # First page
        result = database.get_artists(order_parameters=order_params, limit=2)
        assert result is not None
        all_artists.extend([a.name for a in result])

        # Pages via cursor
        while len(result) == 2:
            row_filters = [ArtistRowFilterParameter(column="name", value=result[-1].name)]
            result = database.get_artists(
                order_parameters=order_params,
                row_filter_parameters=row_filters,
                limit=2,
            )
            assert result is not None
            all_artists.extend([a.name for a in result])

        assert sorted(all_artists) == sorted(names)
        assert len(all_artists) == len(names)


class TestGetArtistsCount:
    def test_get_artists_count__empty_db__returns_0(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()
        assert database.get_artists_count() == 0

    def test_get_artists_count__non_empty_db__returns_count(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path)

        assert database.initialize()

        unique_artists = set()
        unique_artists.add("artist")
        for i in range(5):
            track = create_track(tmp_path / f"track_{i}.mp3", f"title_{i}", "artist")
            assert database.add_track(track=track, timeout=1)

        assert database.get_artists_count() == len(unique_artists)

        for i in range(5):
            artist = f"artist_{i}"
            unique_artists.add(artist)
            path = tmp_path / f"new_track_{i}.mp3"
            title = f"title_{i}"

            track = create_track(path, title, artist)
            assert database.add_track(track=track)

        assert database.get_artists_count() == len(unique_artists)

        album_artist = "album_artist"
        unique_artists.add(album_artist)

        for i in range(5):
            artist = f"new_artist_{i}"
            path = f"new_new_track_{i}.mp3"
            title = f"title_{i}"

            track = create_track(path, title, artist, album_artist)
            assert database.add_track(track=track)

        assert database.get_artists_count() == len(unique_artists)

    def test_get_artists_count__duplicate_artists__returns_1(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        album_artist = "artist"
        artist = "artist"

        track_1 = create_track(tmp_path / "track_1.mp3", "track_1", artist)
        track_2 = create_track(tmp_path / "track_2.mp3", "track_2", artist, album_artist)

        assert database.add_track(track=track_1)
        assert database.add_track(track=track_2)
        assert database.get_artists_count() == 1

    def test_get_artists_count__different_casing__returns_1(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        artist = "ArTiSt"
        duplicate_artists = [artist, artist.lower(), artist.upper()]

        for i, duplicate_artist in enumerate(duplicate_artists):
            title = f"song_{i}"
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, duplicate_artist)
            assert database.add_track(track=track)

        assert database.get_artists_count() == 1

    def test_get_artists_count__with_cursor__counts_remaining(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        for name in ["Alice", "Bob", "Charlie"]:
            track = create_track(tmp_path / f"{name}.mp3", f"song_{name}", name)
            assert database.add_track(track=track)

        order_params = [ArtistOrderParameter(column="name", isAscending=True)]
        # Cursor at Bob: count rows after Bob = Charlie = 1
        row_filters = [ArtistRowFilterParameter(column="name", value="Bob")]

        count = database.get_artists_count(
            order_parameters=order_params,
            row_filter_parameters=row_filters,
        )
        assert count == 1


class TestGetAlbums:
    def test_get_albums__empty_db__returns_empty(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        # Use a non-existent artist_id
        returned_albums = database.get_albums(artist_id=99999)
        assert returned_albums is not None
        assert len(returned_albums) == 0

    def test_get_albums__no_albums__returns_singles(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        artist = "artist"
        for i in range(5):
            title = f"song_{i}"
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, artist)
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        returned_albums = database.get_albums(artist_id=artist_id)
        assert returned_albums is not None
        # 5 tracks with no album from same artist, same year (None)
        # -> 1 single grouping (artist, None)
        assert len(returned_albums) == 1
        assert returned_albums[0].is_single_grouping is True
        assert returned_albums[0].name is None

    def test_get_albums__artist_has_albums__returns_albums(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        albums = set()
        artist = "artist"
        for i in range(5):
            title = f"song_{i}"
            file_path = tmp_path / (title + ".mp3")
            album = f"album_{i}"
            track = create_track(file_path, title, artist)
            track.metadata.album = album
            albums.add(album)
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        returned_albums = database.get_albums(artist_id=artist_id)
        assert returned_albums
        regular = [a for a in returned_albums if not a.is_single_grouping]
        returned_album_names = [a.name for a in regular]
        assert sorted(albums) == sorted(a for a in returned_album_names if a is not None)

    def test_get_albums__album_artist_has_albums__returns_albums(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        albums = set()
        album_artist = "album_artist"
        for i in range(5):
            title = f"song_{i}"
            artist = f"artist_{i}"
            file_path = tmp_path / (title + ".mp3")
            album = f"album_{i}"
            track = create_track(file_path, title, artist, album_artist)
            track.metadata.album = album
            albums.add(album)
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, album_artist)
        assert artist_id is not None
        returned_albums = database.get_albums(artist_id=artist_id)
        assert returned_albums
        regular = [a for a in returned_albums if not a.is_single_grouping]
        returned_album_names = [a.name for a in regular]
        assert sorted(albums) == sorted(a for a in returned_album_names if a is not None)

    def test_get_albums__no_indpendant_artist_albums__returns_empty(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        artists = set()
        album_artist = "album_artist"
        for i in range(5):
            title = f"song_{i}"
            artist = f"artist_{i}"
            artists.add(artist)
            file_path = tmp_path / (title + ".mp3")
            album = f"album_{i}"
            track = create_track(file_path, title, artist, album_artist)
            track.metadata.album = album
            assert database.add_track(track=track)

        for artist in artists:
            artist_id = get_artist_id(database, artist)
            # When album_artist is set, the individual artists are NOT created in
            # the artists table, so artist_id should be None
            assert artist_id is None

    def test_get_albums__different_casing__returns_albums(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        artist = "ArTiSt"
        duplicate_artists = [artist, artist.lower(), artist.upper()]

        albums = set()
        for i, duplicate_artist in enumerate(duplicate_artists):
            title = f"song_{i}"
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, duplicate_artist)
            album = f"album_{i}"
            track.metadata.album = album
            albums.add(album)
            assert database.add_track(track=track)

        # All casings should resolve to the same artist_id
        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        returned_albums = database.get_albums(artist_id=artist_id)
        assert returned_albums
        regular = [a for a in returned_albums if not a.is_single_grouping]
        returned_album_names = [a.name for a in regular]
        assert sorted(albums) == sorted(a for a in returned_album_names if a is not None)

    def test_get_albums__bad_limit_offset__fails(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        artist = "artist"
        for i in range(5):
            album = f"album_{i}"
            title = f"song_{i}"
            file_path = tmp_path / title
            track = create_track(file_path, title, artist)
            track.metadata.album = album

            assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None

        with pytest.raises(ValueError):
            database.get_albums(artist_id=artist_id, limit=0)

        with pytest.raises(ValueError):
            database.get_albums(artist_id=artist_id, limit=-1)

        with pytest.raises(ValueError):
            database.get_albums(artist_id=artist_id, limit=2000)

        with pytest.raises(ValueError):
            database.get_albums(artist_id=artist_id, offset=-1)

        returned_albums = database.get_albums(artist_id=artist_id, offset=1000)
        assert returned_albums is not None
        assert len(returned_albums) == 0

    def test_get_albums__limit_offset__works(self, tmp_path: Path) -> None:
        database = make_db(tmp_path, name="database.db")

        artist = "artist"
        album_artist = "album_artist"
        expected_albums = set()
        for i in range(6):
            if i % 2 == 0:
                for j in range(3):
                    title = f"song_{i}_{j}"
                    file_path = tmp_path / (title + ".mp3")
                    album = f"album_{i}_{j}"
                    expected_albums.add(album)
                    track = create_track(file_path, title, artist)
                    track.metadata.album = album
                    assert database.add_track(track=track)
            else:
                # These albums should not be returned from "artist" since
                # they have an album artist
                for j in range(3):
                    title = f"song_{i}_{j}"
                    file_path = tmp_path / (title + ".mp3")
                    album = f"album_{i}_{j}"
                    track = create_track(file_path, title, artist, album_artist)
                    track.metadata.album = album
                    assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None

        total_returned_album_names = []
        for offset in range(len(expected_albums)):
            returned_albums = database.get_albums(artist_id=artist_id, limit=1, offset=offset)
            assert returned_albums
            assert len(returned_albums) == 1
            total_returned_album_names.append(returned_albums[0].name)

        # One page past the last album is empty.
        assert not database.get_albums(artist_id=artist_id, limit=1, offset=len(expected_albums))

        # Filter out single groupings (None album names) for comparison
        regular_names = [n for n in total_returned_album_names if n is not None]
        assert sorted(expected_albums) == sorted(regular_names)

    def test_get_albums__no_artist__returns_all_albums(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        all_albums = set()

        # Albums with artist set
        for i in range(3):
            title = f"song_a_{i}"
            file_path = tmp_path / (title + ".mp3")
            album = f"artist_album_{i}"
            all_albums.add(album)
            track = create_track(file_path, title, f"artist_{i}")
            track.metadata.album = album
            assert database.add_track(track=track)

        # Albums with album_artist set
        for i in range(2):
            title = f"song_aa_{i}"
            file_path = tmp_path / (title + ".mp3")
            album = f"album_artist_album_{i}"
            all_albums.add(album)
            track = create_track(file_path, title, f"feat_{i}", "album_artist")
            track.metadata.album = album
            assert database.add_track(track=track)

        returned_albums = database.get_albums(artist_id=None)
        assert returned_albums is not None
        regular = [a for a in returned_albums if not a.is_single_grouping]
        returned_album_names = [a.name for a in regular]
        assert sorted(all_albums) == sorted(a for a in returned_album_names if a is not None)

    def test_get_albums__no_artist__pagination_works(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        all_albums = set()
        for i in range(5):
            title = f"song_{i}"
            file_path = tmp_path / (title + ".mp3")
            album = f"album_{i}"
            all_albums.add(album)
            track = create_track(file_path, title, f"artist_{i}")
            track.metadata.album = album
            assert database.add_track(track=track)

        total_returned_names = []
        offset = 0
        while True:
            returned = database.get_albums(artist_id=None, limit=2, offset=offset)
            assert returned is not None
            if not returned:
                break
            total_returned_names.extend([a.name for a in returned])
            offset += 2

        regular_names = [n for n in total_returned_names if n is not None]
        assert sorted(all_albums) == sorted(regular_names)

    def test_get_albums__order_by_alphabetical__returns_sorted(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        albums_to_insert = ["Zebra", "apple", "Mango", "banana", "Cherry"]
        for i, album in enumerate(albums_to_insert):
            title = f"song_{i}"
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, f"artist_{i}")
            track.metadata.album = album
            assert database.add_track(track=track)

        returned_albums = database.get_albums(
            artist_id=None,
            order_parameters=[
                AlbumOrderParameter("is_single_grouping", True),
                AlbumOrderParameter("name", True, nullsLast=True),
            ],
        )
        assert returned_albums is not None
        regular = [a for a in returned_albums if not a.is_single_grouping]
        returned_album_names = [a.name for a in regular]
        expected_order = sorted(albums_to_insert, key=str.lower)
        assert returned_album_names == expected_order

    def test_get_albums__order_by_year__returns_year_sorted(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        artist = "artist"
        # Insert in non-chronological order
        album_years = [("Late Album", 2022), ("Early Album", 2018), ("Mid Album", 2020)]
        for i, (album, year) in enumerate(album_years):
            title = f"song_{i}"
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, artist)
            track.metadata.album = album
            track.metadata.year = year
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        returned_albums = database.get_albums(
            artist_id=artist_id,
            order_parameters=[
                AlbumOrderParameter("is_single_grouping", True),
                AlbumOrderParameter("year", True, nullsLast=True),
            ],
        )
        assert returned_albums is not None
        regular = [a for a in returned_albums if not a.is_single_grouping]
        returned_album_names = [a.name for a in regular]
        assert returned_album_names == ["Early Album", "Mid Album", "Late Album"]

    def test_get_albums__no_artist__returns_correct_artists(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        # Track with plain artist (no album_artist)
        track1 = create_track(tmp_path / "s1.mp3", "song_1", "Artist A")
        track1.metadata.album = "Album X"
        assert database.add_track(track=track1)

        # Track with album_artist
        track2 = create_track(tmp_path / "s2.mp3", "song_2", "feat_artist", "Album Artist B")
        track2.metadata.album = "Album Y"
        assert database.add_track(track=track2)

        returned_albums = database.get_albums(artist_id=None)
        assert returned_albums is not None
        regular = [a for a in returned_albums if not a.is_single_grouping]
        assert len(regular) == 2

        album_map = {a.name: a.artist for a in regular}
        assert album_map["Album X"] == "Artist A"
        assert album_map["Album Y"] == "Album Artist B"

    def test_get_albums__same_album_different_artists__returns_both(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        track1 = create_track(tmp_path / "s1.mp3", "song_1", "Artist A")
        track1.metadata.album = "Greatest Hits"
        assert database.add_track(track=track1)

        track2 = create_track(tmp_path / "s2.mp3", "song_2", "Artist B")
        track2.metadata.album = "Greatest Hits"
        assert database.add_track(track=track2)

        returned_albums = database.get_albums(artist_id=None)
        assert returned_albums is not None
        regular = [a for a in returned_albums if not a.is_single_grouping]
        assert len(regular) == 2

        artists = {a.artist for a in regular}
        assert artists == {"Artist A", "Artist B"}
        assert all(a.name == "Greatest Hits" for a in regular)

    def test_get_albums__with_artist__returns_artist_field(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        artist = "Artist A"
        track = create_track(tmp_path / "s1.mp3", "song_1", artist)
        track.metadata.album = "My Album"
        assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        returned_albums = database.get_albums(artist_id=artist_id)
        assert returned_albums is not None
        regular = [a for a in returned_albums if not a.is_single_grouping]
        assert len(regular) == 1
        assert regular[0].name == "My Album"
        assert regular[0].artist == artist
        assert regular[0].id is not None
        assert regular[0].artist_id == artist_id

    # --- Singles and grouping behavior ---

    def test_get_albums__singles_included_with_artist(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        artist = "artist"
        # Insert tracks with no album -> should produce single groupings
        for i in range(3):
            title = f"single_{i}"
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, artist)
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        returned_albums = database.get_albums(artist_id=artist_id)
        assert returned_albums is not None
        singles = [a for a in returned_albums if a.is_single_grouping]
        assert len(singles) == 1
        assert singles[0].name is None
        assert singles[0].is_single_grouping is True

    def test_get_albums__singles_included_without_artist(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        # Insert tracks with no album for different artists
        for i in range(3):
            title = f"single_{i}"
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, f"artist_{i}")
            assert database.add_track(track=track)

        returned_albums = database.get_albums(artist_id=None)
        assert returned_albums is not None
        singles = [a for a in returned_albums if a.is_single_grouping]
        # 3 different artists, each with no album, same year (None)
        # -> 3 single groupings
        assert len(singles) == 3

    def test_get_albums__singles_sort_last(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        artist = "artist"
        # Insert a regular album
        track1 = create_track(tmp_path / "s1.mp3", "album_song", artist)
        track1.metadata.album = "Real Album"
        track1.metadata.year = 2020
        assert database.add_track(track=track1)

        # Insert a single (no album)
        track2 = create_track(tmp_path / "s2.mp3", "single_song", artist)
        assert database.add_track(track=track2)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        returned_albums = database.get_albums(
            artist_id=artist_id,
            order_parameters=[
                AlbumOrderParameter("is_single_grouping", True),
                AlbumOrderParameter("year", True, nullsLast=True),
            ],
        )
        assert returned_albums is not None
        assert len(returned_albums) == 2
        # Regular album first, single last
        assert returned_albums[0].is_single_grouping is False
        assert returned_albums[0].name == "Real Album"
        assert returned_albums[1].is_single_grouping is True

    def test_get_albums__singles_grouped_by_artist_year(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        artist = "artist"
        # Two singles from same artist but different years -> two groupings
        track1 = create_track(tmp_path / "s1.mp3", "single_2020", artist)
        track1.metadata.year = 2020
        assert database.add_track(track=track1)

        track2 = create_track(tmp_path / "s2.mp3", "single_2021", artist)
        track2.metadata.year = 2021
        assert database.add_track(track=track2)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        returned_albums = database.get_albums(artist_id=artist_id)
        assert returned_albums is not None
        singles = [a for a in returned_albums if a.is_single_grouping]
        assert len(singles) == 2
        years = {s.year for s in singles}
        assert years == {2020, 2021}

    def test_get_albums__same_album_same_artist_different_years__merged_entry(
        self, tmp_path: Path
    ) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        artist = "artist"
        # Same album name, same artist, different years -> 1 entry with max year
        track1 = create_track(tmp_path / "s1.mp3", "song_1", artist)
        track1.metadata.album = "Greatest Hits"
        track1.metadata.year = 2010
        assert database.add_track(track=track1)

        track2 = create_track(tmp_path / "s2.mp3", "song_2", artist)
        track2.metadata.album = "Greatest Hits"
        track2.metadata.year = 2020
        assert database.add_track(track=track2)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        returned_albums = database.get_albums(artist_id=artist_id)
        assert returned_albums is not None
        regular = [a for a in returned_albums if not a.is_single_grouping]
        assert len(regular) == 1
        assert regular[0].year == 2020

    def test_get_albums__same_album_same_artist_same_year__one_entry(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        artist = "artist"
        # Two tracks, same album, same artist, same year -> 1 entry
        for i in range(2):
            track = create_track(tmp_path / f"s{i}.mp3", f"song_{i}", artist)
            track.metadata.album = "Greatest Hits"
            track.metadata.year = 2020
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        returned_albums = database.get_albums(artist_id=artist_id)
        assert returned_albums is not None
        regular = [a for a in returned_albums if not a.is_single_grouping]
        assert len(regular) == 1
        assert regular[0].name == "Greatest Hits"
        assert regular[0].year == 2020

    def test_get_albums__null_year_sorts_last(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        artist = "artist"
        # Album with year
        track1 = create_track(tmp_path / "s1.mp3", "song_1", artist)
        track1.metadata.album = "Album With Year"
        track1.metadata.year = 2020
        assert database.add_track(track=track1)

        # Album without year
        track2 = create_track(tmp_path / "s2.mp3", "song_2", artist)
        track2.metadata.album = "Album No Year"
        assert database.add_track(track=track2)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        returned_albums = database.get_albums(
            artist_id=artist_id,
            order_parameters=[
                AlbumOrderParameter("is_single_grouping", True),
                AlbumOrderParameter("year", True, nullsLast=True),
            ],
        )
        assert returned_albums is not None
        regular = [a for a in returned_albums if not a.is_single_grouping]
        assert len(regular) == 2
        assert regular[0].name == "Album With Year"
        assert regular[0].year == 2020
        assert regular[1].name == "Album No Year"
        assert regular[1].year is None

    def test_get_albums__ordered_by_artist_ignoring_case(self, tmp_path: Path) -> None:
        # An album always has an artist (albums join their artist), so this
        # checks the artist order the nulls-last option keeps.
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        # One artist in lower case: the order is by artist name, ignoring case.
        track2 = create_track(tmp_path / "s2.mp3", "song_2", "Artist B")
        track2.metadata.album = "Album A"
        assert database.add_track(track=track2)
        track1 = create_track(tmp_path / "s1.mp3", "song_1", "artist a")
        track1.metadata.album = "Album B"
        assert database.add_track(track=track1)

        def artists(ascending: bool) -> list[str | None]:
            returned_albums = must(
                database.get_albums(
                    artist_id=None,
                    order_parameters=[
                        AlbumOrderParameter("is_single_grouping", True),
                        AlbumOrderParameter("artist", ascending, nullsLast=True),
                    ],
                )
            )
            return [a.artist for a in returned_albums if not a.is_single_grouping]

        assert artists(True) == ["artist a", "Artist B"]
        assert artists(False) == ["Artist B", "artist a"]

    def test_get_albums__cursor_pagination(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        artist = "artist"
        # Insert albums with distinct years for deterministic ordering
        album_data = [
            ("Album A", 2018),
            ("Album B", 2019),
            ("Album C", 2020),
        ]
        for i, (album, year) in enumerate(album_data):
            track = create_track(tmp_path / f"s{i}.mp3", f"song_{i}", artist)
            track.metadata.album = album
            track.metadata.year = year
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None

        order_params = [
            AlbumOrderParameter("is_single_grouping", True),
            AlbumOrderParameter("year", True, nullsLast=True),
            AlbumOrderParameter("name", True, nullsLast=True),
        ]

        # Get first page
        all_results = []
        page = database.get_albums(artist_id=artist_id, order_parameters=order_params, limit=1)
        assert page is not None
        assert len(page) == 1
        all_results.extend(page)

        # Paginate one-at-a-time using cursor
        while page:
            last = page[-1]
            row_filters = [
                AlbumRowFilterParameter(
                    "is_single_grouping",
                    str(int(last.is_single_grouping)),
                ),
                AlbumRowFilterParameter(
                    "year",
                    str(last.year) if last.year is not None else None,
                ),
                AlbumRowFilterParameter(
                    "name",
                    last.name,
                ),
            ]
            page = database.get_albums(
                artist_id=artist_id,
                order_parameters=order_params,
                row_filter_parameters=row_filters,
                limit=1,
            )
            assert page is not None
            if page:
                all_results.extend(page)

        regular = [a for a in all_results if not a.is_single_grouping]
        assert [a.name for a in regular] == ["Album A", "Album B", "Album C"]

    def test_get_albums__cursor_pagination_across_singles(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        artist = "artist"
        # Regular album
        track1 = create_track(tmp_path / "s1.mp3", "album_song", artist)
        track1.metadata.album = "Real Album"
        track1.metadata.year = 2020
        assert database.add_track(track=track1)

        # Single (no album)
        track2 = create_track(tmp_path / "s2.mp3", "single_song", artist)
        track2.metadata.year = 2021
        assert database.add_track(track=track2)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None

        order_params = [
            AlbumOrderParameter("is_single_grouping", True),
            AlbumOrderParameter("year", True, nullsLast=True),
            AlbumOrderParameter("name", True, nullsLast=True),
        ]

        # First page: should get the regular album
        all_results = []
        page = database.get_albums(artist_id=artist_id, order_parameters=order_params, limit=1)
        assert page is not None
        assert len(page) == 1
        all_results.extend(page)

        # Second page via cursor: should get the single
        last = page[-1]
        row_filters = [
            AlbumRowFilterParameter(
                "is_single_grouping",
                str(int(last.is_single_grouping)),
            ),
            AlbumRowFilterParameter(
                "year",
                str(last.year) if last.year is not None else None,
            ),
            AlbumRowFilterParameter(
                "name",
                last.name,
            ),
        ]
        page = database.get_albums(
            artist_id=artist_id,
            order_parameters=order_params,
            row_filter_parameters=row_filters,
            limit=1,
        )
        assert page is not None
        assert len(page) == 1
        all_results.extend(page)

        assert len(all_results) == 2
        assert all_results[0].is_single_grouping is False
        assert all_results[0].name == "Real Album"
        assert all_results[1].is_single_grouping is True


class TestGetAlbumsCount:
    def test_get_albums_count__missing_artist__returns_0(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        album_count = database.get_albums_count(artist_id=99999)
        assert album_count == 0

    def test_get_albums_count__no_albums__returns_1_single(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        artist = "artist"
        for i in range(3):
            title = f"song_{i}"
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, artist)
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        album_count = database.get_albums_count(artist_id=artist_id)
        # 3 tracks with no album, same artist, same year (None)
        # -> 1 single grouping
        assert album_count == 1

    def test_get_albums_count__albums__returns_count(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        expected_albums = set()
        artist = "artist"
        for i in range(3):
            title = f"song_{i}"
            album = f"album_{i}"
            expected_albums.add(album)
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, artist)
            track.metadata.album = album
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        album_count = database.get_albums_count(artist_id=artist_id)
        assert album_count == len(expected_albums)

    def test_get_albums_count__different_casing__excludes_none(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        artist = "ArTiSt"
        duplicate_artists = [artist, artist.lower(), artist.upper()]

        albums = set()
        for i, duplicate_artist in enumerate(duplicate_artists):
            title = f"song_{i}"
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, duplicate_artist)
            album = f"album_{i}"
            track.metadata.album = album
            albums.add(album)
            assert database.add_track(track=track)

        # All casings resolve to same artist_id
        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        album_count = database.get_albums_count(artist_id=artist_id)
        assert album_count
        assert len(albums) == album_count

    def test_get_albums_count__artist_albums__returns_count(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        expected_artist_albums = set()
        empty_artists = set()
        album_artist = "album_artist"
        for i in range(3):
            artist = f"artist_{i}"
            empty_artists.add(artist)
            title = f"song_{i}"
            album = f"album_{i}"
            expected_artist_albums.add(album)
            file_path = tmp_path / (title + ".mp3")
            track = create_track(file_path, title, artist, album_artist)
            track.metadata.album = album
            assert database.add_track(track=track)

        album_artist_id = get_artist_id(database, album_artist)
        assert album_artist_id is not None
        album_count = database.get_albums_count(artist_id=album_artist_id)
        assert album_count == len(expected_artist_albums)

        # Check that the individual artists do not have any albums
        # (they don't exist in artists table since album_artist takes priority)
        for artist in empty_artists:
            artist_id = get_artist_id(database, artist)
            assert artist_id is None

        # Add some albums to one of the empty artists, to ensure that counts
        # are correct
        artist = next(iter(empty_artists))
        expected_albums = set()
        for i in range(3):
            title = f"new_song_{i}"
            file_path = tmp_path / (title + ".mp3")
            album = f"new_album_{i}"
            expected_albums.add(album)
            track = create_track(file_path, title, artist)
            track.metadata.album = album
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        album_count = database.get_albums_count(artist_id=artist_id)
        assert album_count == len(expected_albums)

    def test_get_albums_count__no_artist__returns_total_count(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        all_albums = set()

        # Albums with artist
        for i in range(3):
            title = f"song_a_{i}"
            file_path = tmp_path / (title + ".mp3")
            album = f"artist_album_{i}"
            all_albums.add(album)
            track = create_track(file_path, title, f"artist_{i}")
            track.metadata.album = album
            assert database.add_track(track=track)

        # Albums with album_artist
        for i in range(2):
            title = f"song_aa_{i}"
            file_path = tmp_path / (title + ".mp3")
            album = f"album_artist_album_{i}"
            all_albums.add(album)
            track = create_track(file_path, title, f"feat_{i}", "album_artist")
            track.metadata.album = album
            assert database.add_track(track=track)

        album_count = database.get_albums_count(artist_id=None)
        assert album_count == len(all_albums)

    def test_get_albums_count__with_cursor__counts_remaining(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        artist = "artist"
        album_data = [
            ("Album A", 2018),
            ("Album B", 2019),
            ("Album C", 2020),
        ]
        for i, (album, year) in enumerate(album_data):
            track = create_track(tmp_path / f"s{i}.mp3", f"song_{i}", artist)
            track.metadata.album = album
            track.metadata.year = year
            assert database.add_track(track=track)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None

        order_params = [
            AlbumOrderParameter("is_single_grouping", True),
            AlbumOrderParameter("year", True, nullsLast=True),
        ]

        # Count with cursor past first album (year=2018)
        row_filters = [
            AlbumRowFilterParameter("is_single_grouping", "0"),
            AlbumRowFilterParameter("year", "2018"),
        ]
        count = database.get_albums_count(
            artist_id=artist_id,
            order_parameters=order_params,
            row_filter_parameters=row_filters,
        )
        assert count == 2  # Album B (2019) and Album C (2020)

    def test_get_albums_count__includes_singles(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        database.initialize()

        artist = "artist"
        # Regular album
        track1 = create_track(tmp_path / "s1.mp3", "album_song", artist)
        track1.metadata.album = "Real Album"
        track1.metadata.year = 2020
        assert database.add_track(track=track1)

        # Single (no album)
        track2 = create_track(tmp_path / "s2.mp3", "single_song", artist)
        assert database.add_track(track=track2)

        artist_id = get_artist_id(database, artist)
        assert artist_id is not None
        album_count = database.get_albums_count(artist_id=artist_id)
        # 1 regular album + 1 single grouping = 2
        assert album_count == 2


class TestGetSearchResults:
    def test_search_by_track_title__returns_matching_tracks(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "Bohemian Rhapsody", "Queen")
        track.metadata.album = "A Night at the Opera"
        assert database.add_track(track=track)

        results = database.get_search_results("Bohemian", return_types=SearchEntityType.TRACKS)
        assert len(results.tracks) == 1
        assert results.tracks[0].metadata.title == "Bohemian Rhapsody"
        assert len(results.artists) == 0
        assert len(results.albums) == 0

    def test_search_by_artist_name__returns_matching_artists(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "Some Song", "Radiohead")
        assert database.add_track(track=track)

        results = database.get_search_results("Radiohead", return_types=SearchEntityType.ARTISTS)
        assert len(results.artists) == 1
        assert results.artists[0].name == "Radiohead"
        assert len(results.tracks) == 0
        assert len(results.albums) == 0

    def test_search_by_album_name__returns_matching_albums(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "Song", "Artist")
        track.metadata.album = "Dark Side of the Moon"
        assert database.add_track(track=track)

        results = database.get_search_results("Dark Side", return_types=SearchEntityType.ALBUMS)
        assert len(results.albums) == 1
        assert results.albums[0].name == "Dark Side of the Moon"
        assert len(results.tracks) == 0
        assert len(results.artists) == 0

    def test_search_title_and_artist__matches_track(self, tmp_path: Path) -> None:
        """Searching 'title artist' should match the track via multi-field FTS."""
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "Creep", "Radiohead")
        assert database.add_track(track=track)

        # Other track that should not match
        other = create_track(tmp_path / "o.mp3", "OtherSong", "OtherArtist")
        assert database.add_track(track=other)

        results = database.get_search_results(
            "Creep Radiohead", return_types=SearchEntityType.TRACKS
        )
        assert len(results.tracks) == 1
        titles = {t.metadata.title for t in results.tracks}
        assert "Creep" in titles

    def test_search_album_and_artist__matches_album(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "Song", "PinkFloyd")
        track.metadata.album = "TheWall"
        assert database.add_track(track=track)

        results = database.get_search_results(
            "TheWall PinkFloyd", return_types=SearchEntityType.ALBUMS
        )
        assert len(results.albums) >= 1
        album_names = {a.name for a in results.albums}
        assert "TheWall" in album_names

    def test_get_search_results__prefix_query__matches_prefix(self, tmp_path: Path) -> None:
        """Prefix matching: 'art' should match 'artist'."""
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "Song", "ArtistName")
        assert database.add_track(track=track)

        results = database.get_search_results("Art", return_types=SearchEntityType.ARTISTS)
        assert len(results.artists) >= 1
        assert any(a.name == "ArtistName" for a in results.artists)

    def test_get_search_results__type_tracks_only__returns_only_tracks(
        self, tmp_path: Path
    ) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "TestSong", "TestArtist")
        track.metadata.album = "TestAlbum"
        assert database.add_track(track=track)

        results = database.get_search_results("Test", return_types=SearchEntityType.TRACKS)
        assert len(results.tracks) >= 1
        assert len(results.artists) == 0
        assert len(results.albums) == 0

    def test_get_search_results__type_artists_only__returns_only_artists(
        self, tmp_path: Path
    ) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "TestSong", "TestArtist")
        track.metadata.album = "TestAlbum"
        assert database.add_track(track=track)

        results = database.get_search_results("Test", return_types=SearchEntityType.ARTISTS)
        assert len(results.tracks) == 0
        assert len(results.artists) >= 1
        assert len(results.albums) == 0

    def test_get_search_results__type_albums_only__returns_only_albums(
        self, tmp_path: Path
    ) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "TestSong", "TestArtist")
        track.metadata.album = "TestAlbum"
        assert database.add_track(track=track)

        results = database.get_search_results("Test", return_types=SearchEntityType.ALBUMS)
        assert len(results.tracks) == 0
        assert len(results.artists) == 0
        assert len(results.albums) >= 1

    def test_get_search_results__type_combination__returns_matching_types(
        self, tmp_path: Path
    ) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "TestSong", "TestArtist")
        track.metadata.album = "TestAlbum"
        assert database.add_track(track=track)

        results = database.get_search_results(
            "Test",
            return_types=SearchEntityType.TRACKS | SearchEntityType.ARTISTS,
        )
        assert len(results.tracks) >= 1
        assert len(results.artists) >= 1
        assert len(results.albums) == 0

    def test_get_search_results__all_types__returns_all(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "TestSong", "TestArtist")
        track.metadata.album = "TestAlbum"
        assert database.add_track(track=track)

        results = database.get_search_results(
            "Test",
            return_types=SearchEntityType.TRACKS
            | SearchEntityType.ARTISTS
            | SearchEntityType.ALBUMS,
        )
        assert len(results.tracks) >= 1
        assert len(results.artists) >= 1
        assert len(results.albums) >= 1

    def test_search_empty_query__returns_empty(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "Song", "Artist")
        assert database.add_track(track=track)

        results = database.get_search_results("")
        assert len(results.tracks) == 0
        assert len(results.artists) == 0
        assert len(results.albums) == 0

    def test_search_no_matches__returns_empty(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "Song", "Artist")
        assert database.add_track(track=track)

        results = database.get_search_results("zzzznonexistent")
        assert len(results.tracks) == 0
        assert len(results.artists) == 0
        assert len(results.albums) == 0

    def test_search_after_delete__no_longer_returns_track(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "UniqueTitle", "UniqueArtist")
        track.uuid_id = "search_delete_uuid"
        assert database.add_track(track=track)

        results = database.get_search_results("UniqueTitle")
        assert len(results.tracks) == 1

        assert database.delete_track(uuid_id="search_delete_uuid")

        results = database.get_search_results("UniqueTitle")
        assert len(results.tracks) == 0

    def test_search_after_delete_all_tracks__no_longer_returns_artist(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "Song", "OrphanArtist")
        track.uuid_id = "orphan_uuid"
        assert database.add_track(track=track)

        results = database.get_search_results("OrphanArtist", return_types=SearchEntityType.ARTISTS)
        assert len(results.artists) == 1

        assert database.delete_track(uuid_id="orphan_uuid")

        results = database.get_search_results("OrphanArtist", return_types=SearchEntityType.ARTISTS)
        assert len(results.artists) == 0

    def test_search_special_characters__does_not_crash(self, tmp_path: Path) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "Normal Song", "Normal Artist")
        assert database.add_track(track=track)
        quoted = create_track(tmp_path / "q.mp3", 'Don\'t "Stop" (Live)', "Quoted Artist")
        assert database.add_track(track=quoted)
        operators = create_track(tmp_path / "o.mp3", "test:value a*b", "Operator Artist")
        assert database.add_track(track=operators)

        special_queries = [
            '"quotes"',
            "it's",
            "test & test",
            "hello (world)",
            'a"b',
            "a*b",
            "a OR b",
            "test:value",
            "---",
            "   ",
        ]

        for query in special_queries:
            # A query the full-text engine rejects raises, so a failure here
            # shows a query was not escaped.
            database.get_search_results(query)
        assert [t.metadata.title for t in database.get_search_results("Normal").tracks] == [
            "Normal Song"
        ]
        # Quotes, apostrophes and brackets in a query still find the track.
        for query in ['"Stop', '"stop"', "don't", "(live)"]:
            found = database.get_search_results(query).tracks
            assert [t.metadata.title for t in found] == ['Don\'t "Stop" (Live)'], query
        # So do the engine's own operators: a column filter and a prefix star.
        for query in ["test:value", "a*b"]:
            found = database.get_search_results(query).tracks
            assert [t.metadata.title for t in found] == ["test:value a*b"], query

    def test_get_search_results__after_album_orphan_cleanup__album_not_in_results(
        self, tmp_path: Path
    ) -> None:
        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        track = create_track(tmp_path / "t.mp3", "song", "CleanupArtist")
        track.metadata.album = "CleanupAlbum"
        track.uuid_id = "cleanup_uuid"
        assert database.add_track(track=track)

        results = database.get_search_results("CleanupAlbum", return_types=SearchEntityType.ALBUMS)
        assert len(results.albums) == 1

        assert database.delete_track(uuid_id="cleanup_uuid")

        results = database.get_search_results("CleanupAlbum", return_types=SearchEntityType.ALBUMS)
        assert len(results.albums) == 0


class _LockedQueryConnection:
    """A connection whose every query fails the way a locked database does."""

    def cursor(self) -> Self:
        return self

    def execute(self, *args: object, **kwargs: object) -> NoReturn:
        raise sqlite3.OperationalError("database is locked")


class TestCatalogReadsRaiseDatabaseErrors:
    """The seven reads behind the browse routes let a database error reach the
    caller; an empty answer would read as "nothing in the library"."""

    @pytest.mark.parametrize(
        "call",
        [
            lambda db: db.get_tracks(),
            lambda db: db.get_tracks_count(),
            lambda db: db.get_artists(),
            lambda db: db.get_artists_count(),
            lambda db: db.get_albums(),
            lambda db: db.get_albums_count(),
            lambda db: db.get_search_results("song"),
        ],
        ids=[
            "get_tracks",
            "get_tracks_count",
            "get_artists",
            "get_artists_count",
            "get_albums",
            "get_albums_count",
            "get_search_results",
        ],
    )
    def test_read__query_fails__raises_the_database_error(
        self,
        tmp_path: Path,
        monkeypatch: pytest.MonkeyPatch,
        call: Callable[[OwnedTestDatabase], object],
    ) -> None:
        from contextlib import contextmanager

        database = set_up_database(database_path=tmp_path / "database.db")
        assert database.initialize()

        @contextmanager
        def locked_connection(**kwargs: object) -> Iterator[_LockedQueryConnection]:
            yield _LockedQueryConnection()

        monkeypatch.setattr(database, "_connection", locked_connection)

        with pytest.raises(sqlite3.OperationalError, match="locked"):
            call(database)


class TestPrepareFtsQuery:
    def test_prepare_fts_query__empty_string__returns_empty(self) -> None:
        assert prepare_fts_query("") == ""

    def test_prepare_fts_query__whitespace_only__returns_empty(self) -> None:
        assert prepare_fts_query("   ") == ""

    def test_prepare_fts_query__single_word__returns_quoted_prefix(self) -> None:
        assert prepare_fts_query("hello") == '"hello"*'

    def test_prepare_fts_query__multiple_words__returns_space_joined(self) -> None:
        assert prepare_fts_query("hello world") == '"hello"* "world"*'

    def test_prepare_fts_query__double_quotes__escapes_correctly(self) -> None:
        assert prepare_fts_query('say "hi"') == '"say"* """hi"""*'


class TestRevisionAllocation:
    def _revision_of(self, database_path: Path, uuid_id: str) -> int:
        conn = sqlite3.connect(database_path)
        row = conn.execute("SELECT revision FROM tracks WHERE uuid_id = ?", (uuid_id,)).fetchone()
        conn.close()
        return row[0]

    def _tombstone_revision(self, database_path: Path, uuid_id: str) -> int:
        conn = sqlite3.connect(database_path)
        row = conn.execute(
            "SELECT revision FROM track_tombstones WHERE uuid_id = ?", (uuid_id,)
        ).fetchone()
        conn.close()
        return row[0]

    def _counter(self, database_path: Path) -> int:
        conn = sqlite3.connect(database_path)
        row = conn.execute("SELECT value FROM revision_counter WHERE id = 0").fetchone()
        conn.close()
        return row[0]

    def test_add_track__allocates_increasing_revisions(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        a = create_track("/a", "A", "Artist")
        b = create_track("/b", "B", "Artist")
        database.add_track(a)
        database.add_track(b)

        rev_a = self._revision_of(database_path, a.uuid_id)
        rev_b = self._revision_of(database_path, b.uuid_id)
        assert rev_a >= 1
        assert rev_b > rev_a
        assert self._counter(database_path) == rev_b

        hydrated = database.get_tracks(
            search_parameters=[SearchParameter(column="uuid_id", operator="=", value=a.uuid_id)]
        )
        assert hydrated[0].revision == rev_a

    def test_update_cover_art__bumps_revision(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        track = create_track("/a", "A", "Artist")
        database.add_track(track)
        rev_before = self._revision_of(database_path, track.uuid_id)

        cover_id = database.insert_cover_art(
            sha256="s", phash="p", phash_prefix="pp", file_path="/c.png"
        )
        assert database.update_track_cover_art_id(track.uuid_id, cover_id)

        rev_after = self._revision_of(database_path, track.uuid_id)
        assert rev_after > rev_before

    def test_delete_track__tombstone_revision_exceeds_track(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        track = create_track("/a", "A", "Artist")
        database.add_track(track)
        track_rev = self._revision_of(database_path, track.uuid_id)

        assert database.delete_track(track.uuid_id)
        tomb_rev = self._tombstone_revision(database_path, track.uuid_id)
        assert tomb_rev > track_rev

    def test_readd_after_delete__clears_tombstone_and_outranks_it(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        track = create_track("/a", "A", "Artist")
        database.add_track(track)
        database.delete_track(track.uuid_id)
        tomb_rev = self._tombstone_revision(database_path, track.uuid_id)

        readded = create_track("/a", "A", "Artist")
        readded.uuid_id = track.uuid_id
        database.add_track(readded)

        # Tombstone gone, live row out-revisions the prior delete.
        conn = sqlite3.connect(database_path)
        remaining = conn.execute(
            "SELECT COUNT(*) FROM track_tombstones WHERE uuid_id = ?",
            (track.uuid_id,),
        ).fetchone()[0]
        conn.close()
        assert remaining == 0
        assert self._revision_of(database_path, track.uuid_id) > tomb_rev

    def test_delete_cover_art__referenced_art_is_kept_and_the_track_untouched(
        self, tmp_path: Path
    ) -> None:
        # Release is global: art any track references is never removed.
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        track = create_track("/a", "A", "Artist")
        database.add_track(track)
        cover_id = database.insert_cover_art(
            sha256="s", phash="p", phash_prefix="pp", file_path="/c.png"
        )
        assert database.update_track_cover_art_id(track.uuid_id, cover_id)
        rev_before = self._revision_of(database_path, track.uuid_id)

        assert database.delete_cover_art(cover_id, owner_id=ANY_OWNER) is False

        assert database.get_cover_art_by_id(cover_id) is not None
        assert self._revision_of(database_path, track.uuid_id) == rev_before
        assert must(database.get_track_by_uuid(track.uuid_id)).metadata.cover_art_id == cover_id

    def test_interleaved_writes__strictly_increasing(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        a = create_track("/a", "A", "Artist")
        b = create_track("/b", "B", "Artist")
        database.add_track(a)
        cover_id = database.insert_cover_art(
            sha256="s", phash="p", phash_prefix="pp", file_path="/c.png"
        )
        database.update_track_cover_art_id(a.uuid_id, cover_id)
        database.add_track(b)
        database.delete_track(a.uuid_id)

        # The counter only ever advanced, one step per write.
        assert self._counter(database_path) == 4


class TestDatabaseCoverArtCrud:
    def test_insert_and_get_by_id(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        cover_art_id = database.insert_cover_art(
            sha256="abc123", phash="0123456789abcdef", phash_prefix="0123", file_path="/tmp/art.png"
        )

        result = database.get_cover_art_by_id(cover_art_id)

        assert result is not None
        assert result.id == cover_art_id
        assert result.sha256 == "abc123"
        assert result.phash == "0123456789abcdef"
        assert result.phash_prefix == "0123"

    def test_get_by_id__nonexistent__returns_none(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        result = database.get_cover_art_by_id(999)

        assert result is None

    def test_get_by_sha256__found(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        database.insert_cover_art(
            sha256="unique_hash",
            phash="abcdef0123456789",
            phash_prefix="abcd",
            file_path="/tmp/a.png",
        )

        result = database.get_cover_art_by_sha256("unique_hash")

        assert result is not None
        assert result.sha256 == "unique_hash"

    def test_get_by_sha256__not_found__returns_none(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        result = database.get_cover_art_by_sha256("nonexistent")

        assert result is None

    def test_delete__existing__returns_true(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        cover_art_id = database.insert_cover_art(
            sha256="del_me", phash="1111222233334444", phash_prefix="1111", file_path="/tmp/del.png"
        )

        result = database.delete_cover_art(cover_art_id, owner_id=ANY_OWNER)

        assert result is True
        assert database.get_cover_art_by_id(cover_art_id) is None

    def test_delete__nonexistent__returns_false(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        result = database.delete_cover_art(999, owner_id=ANY_OWNER)

        assert result is False

    @pytest.mark.parametrize("owner", [1, None])
    def test_delete__only_accepts_any_owner(
        self,
        tmp_path: Path,
        # Reason: passes a wrong owner type on purpose to check the refusal
        owner,  # noqa: ANN001
    ) -> None:
        # The reference check spans every owner; a per-owner check would strip
        # art another user's track still shows.
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()
        cover_art_id = database.insert_cover_art(
            sha256="x", phash="1111222233334444", phash_prefix="1111", file_path="/tmp/x.png"
        )

        with pytest.raises(TypeError):
            database.delete_cover_art(cover_art_id, owner_id=owner)
        assert database.get_cover_art_by_id(cover_art_id) is not None

    def test_insert_duplicate_sha256__raises_error(self, tmp_path: Path) -> None:
        database_path = tmp_path / "database.db"
        database = set_up_database(database_path=database_path)
        database.initialize()

        database.insert_cover_art(
            sha256="dup", phash="aaaa", phash_prefix="aa", file_path="/tmp/1.png"
        )

        with pytest.raises(sqlite3.IntegrityError):
            database.insert_cover_art(
                sha256="dup", phash="bbbb", phash_prefix="bb", file_path="/tmp/2.png"
            )


class TestUpdateTrackMetadata:
    def _db(self, tmp_path: Path) -> OwnedTestDatabase:
        database = set_up_database(tmp_path / "database.db")
        assert database.initialize()
        return database

    def _add(
        self,
        database: OwnedTestDatabase,
        path: Path,
        title: str,
        artist: str,
        album: str | None = None,
        album_artist: str | None = None,
        year: int | None = None,
    ) -> Track:
        metadata = seed_metadata()
        metadata.title = title
        metadata.artist = artist
        if album:
            metadata.album = album
        if album_artist:
            metadata.album_artist = album_artist
        if year is not None:
            metadata.year = year
        track = Track(file_path=path, metadata=metadata)
        assert database.add_track(track)
        return track

    def _meta_row(self, database: OwnedTestDatabase, uuid_id: str) -> sqlite3.Row | None:
        with database._connection() as conn:
            return conn.execute(
                "SELECT artist_id, album_id, artist, album, title "
                "FROM trackmetadata WHERE uuid_id = ?",
                (uuid_id,),
            ).fetchone()

    def test_edit_artist__old_artist_kept_when_other_tracks_use_it(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        t1 = self._add(database, tmp_path / "a.mp3", "s1", "ArtistA")
        self._add(database, tmp_path / "b.mp3", "s2", "ArtistA")

        database.apply_track_metadata_edit(
            t1.uuid_id, {"artist": "ArtistB"}, t1.revision, file_size=SIZE_UNCHANGED
        )

        assert get_artist_id(database, "ArtistA") is not None  # t2 still holds it
        b_id = get_artist_id(database, "ArtistB")
        assert b_id is not None
        assert {t.uuid_id for t in database.get_tracks(artist_id=b_id)} == {t1.uuid_id}

    def test_edit_artist__into_existing_artist__reuses_row_and_orphans_old(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        t1 = self._add(database, tmp_path / "a.mp3", "s1", "ArtA")
        t2 = self._add(database, tmp_path / "b.mp3", "s2", "ArtB")

        database.apply_track_metadata_edit(
            t1.uuid_id, {"artist": "ArtB"}, t1.revision, file_size=SIZE_UNCHANGED
        )

        assert get_artist_id(database, "ArtA") is None  # was t1's only artist
        b_id = get_artist_id(database, "ArtB")
        assert {t.uuid_id for t in database.get_tracks(artist_id=b_id)} == {
            t1.uuid_id,
            t2.uuid_id,
        }

    def test_edit_album__orphans_old_named_album(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        t1 = self._add(database, tmp_path / "a.mp3", "s1", "Art", album="AlbumX")

        database.apply_track_metadata_edit(
            t1.uuid_id, {"album": "AlbumY"}, t1.revision, file_size=SIZE_UNCHANGED
        )

        art_id = get_artist_id(database, "Art")
        names = {a.name for a in must(database.get_albums(artist_id=art_id))}
        assert "AlbumX" not in names
        assert "AlbumY" in names

    def test_clear_artist__nulls_both_ids_and_orphans_parents(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        t1 = self._add(database, tmp_path / "a.mp3", "s1", "SoloArt", album="AlbX")

        database.apply_track_metadata_edit(
            t1.uuid_id, {"artist": ""}, t1.revision, file_size=SIZE_UNCHANGED
        )

        row = must(self._meta_row(database, t1.uuid_id))
        assert row["artist_id"] is None
        assert row["album_id"] is None
        assert get_artist_id(database, "SoloArt") is None

    def test_single_grouping_year_move__is_an_identity_move(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        t1 = self._add(database, tmp_path / "a.mp3", "s1", "Art", year=2000)
        art_id = get_artist_id(database, "Art")

        database.apply_track_metadata_edit(
            t1.uuid_id, {"year": 2001}, t1.revision, file_size=SIZE_UNCHANGED
        )

        albums = must(database.get_albums(artist_id=art_id))
        assert len(albums) == 1
        assert albums[0].is_single_grouping
        assert albums[0].year == 2001

    def test_edit__nfc_normalizes_artist_for_dedup(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        composed = "Café"  # é as one codepoint
        decomposed = "Café"  # e + combining acute (canonically equal)
        self._add(database, tmp_path / "a.mp3", "s1", composed)
        t2 = self._add(database, tmp_path / "b.mp3", "s2", "Other")

        database.apply_track_metadata_edit(
            t2.uuid_id, {"artist": decomposed}, t2.revision, file_size=SIZE_UNCHANGED
        )

        cafe = [
            a
            for a in must(database.get_artists(limit=1000))
            if unicodedata.normalize("NFC", a.name) == composed
        ]
        assert len(cafe) == 1  # both tracks collapsed onto one artist row

    def test_apply_edit__year_only__derives_date_in_spine(self, tmp_path: Path) -> None:
        # The temporal invariant (date canonical, year derived) lives in the
        # spine itself, not the PATCH orchestrator — a direct spine caller
        # (conversion, bulk edit) must get consistent columns too.
        database = self._db(tmp_path)
        t1 = self._add(database, tmp_path / "a.mp3", "s1", "Art")

        database.apply_track_metadata_edit(
            t1.uuid_id, {"year": 2020}, t1.revision, file_size=SIZE_UNCHANGED
        )

        meta = database.get_tracks()[0].metadata
        assert meta.year == 2020
        assert meta.date == "2020"

    def test_edit__bumps_revision(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        t1 = self._add(database, tmp_path / "a.mp3", "s1", "Art")

        new_rev = database.apply_track_metadata_edit(
            t1.uuid_id,
            {"title": "renamed"},
            t1.revision,
            file_size=SIZE_UNCHANGED,
        ).revision

        assert new_rev > t1.revision

    def test_apply_edit__stale_base_revision__raises_conflict(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        t1 = self._add(database, tmp_path / "a.mp3", "s1", "Art")

        with pytest.raises(RevisionConflict):
            database.apply_track_metadata_edit(
                t1.uuid_id,
                {"title": "x"},
                t1.revision + 999,
                file_size=SIZE_UNCHANGED,
            )

    def test_apply_edit__missing_uuid__raises_not_found(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        with pytest.raises(TrackNotFound):
            database.apply_track_metadata_edit(
                "does-not-exist", {"title": "x"}, 1, file_size=SIZE_UNCHANGED
            )

    def test_apply_edit__album_artist_carries_identity__not_an_empty_edit(
        self, tmp_path: Path
    ) -> None:
        # effective_artist() prefers album_artist over artist, so a compilation
        # track whose album_artist survives the edit keeps its full library
        # identity (artist row, single-grouping album, FTS). The empty-edit
        # guard must therefore consider album_artist: clearing title + artist +
        # album on a 'Various Artists' track is a legitimate edit, not a blank.
        database = self._db(tmp_path)
        t1 = self._add(
            database,
            tmp_path / "a.mp3",
            "s1",
            "TrackArt",
            album="Comp",
            album_artist="Various Artists",
        )

        new_rev = database.apply_track_metadata_edit(
            t1.uuid_id,
            {"title": "", "artist": "", "album": ""},
            t1.revision,
            file_size=SIZE_UNCHANGED,
        ).revision

        assert new_rev > t1.revision
        row = must(self._meta_row(database, t1.uuid_id))
        # Still identified by album_artist → the artist FK must survive.
        assert row["artist_id"] is not None
        assert get_artist_id(database, "Various Artists") == row["artist_id"]

    def test_apply_edit__blanks_whole_track__raises_empty(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        t1 = self._add(database, tmp_path / "a.mp3", "s1", "Art", album="Alb")

        with pytest.raises(EmptyTrackEdit):
            database.apply_track_metadata_edit(
                t1.uuid_id,
                {"title": "", "artist": "", "album": ""},
                t1.revision,
                file_size=SIZE_UNCHANGED,
            )


class TestApplyTrackMetadataEditConcurrency:
    def _db(self, tmp_path: Path) -> OwnedTestDatabase:
        database = set_up_database(tmp_path / "database.db")
        assert database.initialize()
        return database

    def _add(self, database: OwnedTestDatabase, path: Path, title: str, artist: str) -> Track:
        metadata = seed_metadata()
        metadata.title = title
        metadata.artist = artist
        track = Track(file_path=path, metadata=metadata)
        assert database.add_track(track)
        return track

    def test_apply_track_metadata_edit__concurrent_calls__second_gets_conflict(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.mp3", "T", "Artist")
        base_rev = track.revision

        # Deterministic, no time.sleep: pause thread A at the exact vulnerable
        # point -- after its own revision check has already passed but before
        # it writes -- and only release it once thread B has genuinely begun
        # its own call. The .wait()/.join() timeouts below are safety bounds
        # against a hang if something is broken; the test's correctness never
        # depends on their duration.
        a_paused = threading.Event()
        b_started = threading.Event()
        release_a = threading.Event()

        original_bump = Database._bump_track_revision

        def paused_bump(conn: sqlite3.Connection, uuid_id: str) -> int:
            a_paused.set()
            assert release_a.wait(timeout=5), "test held A paused too long"
            return original_bump(conn, uuid_id)

        # _bump_track_revision is a staticmethod; wrap the replacement the
        # same way so `self._bump_track_revision(conn, uuid_id)` doesn't bind
        # `self` in as an extra leading positional argument.
        monkeypatch.setattr(Database, "_bump_track_revision", staticmethod(paused_bump))

        results = {}

        def call_a() -> None:
            try:
                results["A"] = database.apply_track_metadata_edit(
                    track.uuid_id,
                    {"title": "TitleA"},
                    base_rev,
                    file_size=SIZE_UNCHANGED,
                )
            except RevisionConflict as e:
                results["A"] = e

        def call_b() -> None:
            b_started.set()
            try:
                results["B"] = database.apply_track_metadata_edit(
                    track.uuid_id,
                    {"title": "TitleB"},
                    base_rev,
                    file_size=SIZE_UNCHANGED,
                )
            except RevisionConflict as e:
                results["B"] = e

        t_a = threading.Thread(target=call_a)
        t_b = threading.Thread(target=call_b)
        t_a.start()
        try:
            assert a_paused.wait(timeout=5), "A never reached its paused write step"

            # While A holds its edit, another caller cannot even read the
            # revision: its transaction asks for A's write lock, is refused at
            # once (no wait) and never reaches the write. Without the up-front
            # lock it would read the old revision, pass the check and get there.
            reached_write = []
            original_write: Callable[..., int] = Database._update_track_metadata

            def recording_write(self: Database, *args: object, **kwargs: object) -> int:
                reached_write.append(threading.current_thread())
                return original_write(self, *args, **kwargs)

            monkeypatch.setattr(Database, "_update_track_metadata", recording_write)
            with pytest.raises(sqlite3.OperationalError):
                database.apply_track_metadata_edit(
                    track.uuid_id,
                    {"title": "TitleC"},
                    base_rev,
                    timeout=0,
                    file_size=SIZE_UNCHANGED,
                )
            assert threading.current_thread() not in reached_write

            t_b.start()
            assert b_started.wait(timeout=5), "B's thread never started"
        finally:
            release_a.set()
            t_a.join(timeout=5)
            if t_b.ident is not None:
                t_b.join(timeout=5)
        assert not t_a.is_alive() and not t_b.is_alive()

        successes = [v for v in results.values() if isinstance(v, EditApplied)]
        conflicts = [v for v in results.values() if isinstance(v, RevisionConflict)]
        assert len(successes) == 1
        assert len(conflicts) == 1


class TestConversionJobs:
    def _db(self, tmp_path: Path) -> OwnedTestDatabase:
        database = set_up_database(tmp_path / "database.db")
        assert database.initialize()
        return database

    def _add(self, database: OwnedTestDatabase, path: Path) -> Track:
        track = create_track(path, "s1", "Artist")
        assert database.add_track(track)
        return track

    def test_insert_conversion_job__starts_queued(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.flac")

        job_id = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)

        job = must(database.get_conversion_job(job_id))
        assert job["status"] == "queued"
        assert job["uuid_id"] == track.uuid_id
        assert job["target_codec"] == "aac"
        assert job["target_container"] == "m4a"
        assert job["target_bitrate"] == 192

    def test_get_conversion_job__missing_id__returns_none(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        assert database.get_conversion_job(999) is None

    def test_mark_conversion_job_running__from_queued__succeeds_once(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.flac")
        job_id = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)

        assert database.mark_conversion_job_running(job_id) is True
        assert must(database.get_conversion_job(job_id))["status"] == "running"
        # Second attempt loses the race -- already running, not queued.
        assert database.mark_conversion_job_running(job_id) is False

    def test_mark_conversion_job_failed__queued_or_running__never_terminal(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.flac")

        # Queued: a worker that dies before claiming the job must still be
        # able to fail it, or the uuid is stuck "active" (409) forever.
        queued = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)
        assert database.mark_conversion_job_failed(queued, "boom") is True
        assert must(database.get_conversion_job(queued))["status"] == "failed"

        running = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)
        database.mark_conversion_job_running(running)
        assert database.mark_conversion_job_failed(running, "boom") is True
        job = must(database.get_conversion_job(running))
        assert job["status"] == "failed"
        assert job["error_text"] == "boom"

        cancelled = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)
        database.mark_conversion_job_cancelled(cancelled)
        assert database.mark_conversion_job_failed(cancelled, "boom") is False
        assert must(database.get_conversion_job(cancelled))["status"] == "cancelled"
        assert database.mark_conversion_job_failed(running, "again") is False
        assert must(database.get_conversion_job(running))["error_text"] == "boom"

    def test_mark_conversion_job_cancelled__from_queued_or_running__succeeds(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.flac")

        queued_job = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)
        assert database.mark_conversion_job_cancelled(queued_job) is True
        assert must(database.get_conversion_job(queued_job))["status"] == "cancelled"

        running_job = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)
        database.mark_conversion_job_running(running_job)
        assert database.mark_conversion_job_cancelled(running_job) is True
        assert must(database.get_conversion_job(running_job))["status"] == "cancelled"

    def test_mark_conversion_job_cancelled__already_terminal__returns_false(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.flac")
        job_id = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)
        database.mark_conversion_job_cancelled(job_id)

        assert database.mark_conversion_job_cancelled(job_id) is False

    def test_complete_conversion_job__writes_intrinsic_fields_and_bumps_revision(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.flac")
        job_id = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)
        database.mark_conversion_job_running(job_id)

        result = ConversionResult(AAC_192, file_path=str(tmp_path / "a.m4a"))
        new_revision, journal_id = database.complete_conversion_job(
            job_id, track.uuid_id, result=result, file_size=None
        )

        assert journal_id is None
        assert database.list_journal_entries() == []
        assert new_revision > track.revision
        assert must(database.get_conversion_job(job_id))["status"] == "done"
        updated = must(database.get_track_by_uuid(track.uuid_id))
        assert updated.metadata.codec == "aac"
        assert updated.metadata.bitrate_kbps == 192.0
        assert updated.metadata.sample_rate_hz == 44100
        assert updated.metadata.channels == 2
        assert str(updated.file_path) == str(tmp_path / "a.m4a")
        assert updated.revision == new_revision

    def test_complete_conversion_job__no_file_path__leaves_path_unchanged(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.mp3")
        job_id = database.insert_conversion_job(track.uuid_id, "mp3", "mp3", 320)
        database.mark_conversion_job_running(job_id)

        database.complete_conversion_job(
            job_id, track.uuid_id, result=ConversionResult(MP3_320), file_size=None
        )

        updated = must(database.get_track_by_uuid(track.uuid_id))
        assert str(updated.file_path) == str(tmp_path / "a.mp3")

    @pytest.mark.parametrize("terminal", ["cancelled", "queued", "failed"])
    def test_complete_conversion_job__job_not_running__raises_and_rolls_back(
        self, tmp_path: Path, terminal: str
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.flac")
        job_id = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)
        if terminal != "queued":
            database.mark_conversion_job_running(job_id)
        if terminal == "cancelled":
            database.mark_conversion_job_cancelled(job_id)
        elif terminal == "failed":
            database.mark_conversion_job_failed(job_id, "boom")
        before = must(database.get_track_by_uuid(track.uuid_id))

        with pytest.raises(ConversionJobNotRunning):
            result = ConversionResult(
                AAC_192,
                file_path=str(tmp_path / "a.m4a"),
                inplace_journal=(str(tmp_path / "a.flac"), str(tmp_path / "t.m4a")),
            )
            database.complete_conversion_job(job_id, track.uuid_id, result=result, file_size=None)

        # Rolled back: status, track codec/path/revision and journal untouched.
        assert must(database.get_conversion_job(job_id))["status"] == terminal
        after = must(database.get_track_by_uuid(track.uuid_id))
        assert after.metadata.codec == before.metadata.codec
        assert str(after.file_path) == str(before.file_path)
        assert after.revision == before.revision
        assert database.list_journal_entries() == []

    def test_complete_conversion_job__inplace_journal__written_in_same_commit(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.mp3")
        job_id = database.insert_conversion_job(track.uuid_id, "mp3", "mp3", 128)
        database.mark_conversion_job_running(job_id)
        old_path, temp_path = str(tmp_path / "a.mp3"), str(tmp_path / "s" / "x.tagged.mp3")

        result = ConversionResult(MP3_128, inplace_journal=(old_path, temp_path))
        revision, journal_id = database.complete_conversion_job(
            job_id, track.uuid_id, result=result, file_size=None
        )

        entries = database.list_journal_entries()
        assert [e["id"] for e in entries] == [journal_id]
        assert entries[0]["intent"] == "convert"
        assert entries[0]["uuid_id"] == track.uuid_id
        assert entries[0]["old_path"] == old_path
        assert entries[0]["new_path"] is None
        assert entries[0]["temp_path"] == temp_path
        assert must(database.get_track_by_uuid(track.uuid_id)).revision == revision

    def test_complete_conversion_job__journal_insert_fails__whole_commit_rolls_back(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.mp3")
        job_id = database.insert_conversion_job(track.uuid_id, "mp3", "mp3", 128)
        database.mark_conversion_job_running(job_id)
        before = must(database.get_track_by_uuid(track.uuid_id))
        with database._connection(commit=True) as conn:
            conn.execute("DROP TABLE edit_journal")

        with pytest.raises(sqlite3.OperationalError):
            journal = (str(tmp_path / "a.mp3"), str(tmp_path / "t.mp3"))
            result = ConversionResult(MP3_128, inplace_journal=journal)
            database.complete_conversion_job(job_id, track.uuid_id, result=result, file_size=None)

        assert must(database.get_conversion_job(job_id))["status"] == "running"
        assert must(database.get_track_by_uuid(track.uuid_id)).revision == before.revision

    def test_insert_conversion_job__records_base_revision(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.flac")
        job_id = database.insert_conversion_job(
            track.uuid_id, "aac", "m4a", 192, base_revision=track.revision
        )
        assert must(database.get_conversion_job(job_id))["base_revision"] == track.revision

    @pytest.mark.parametrize("active_status", ["queued", "running"])
    def test_insert_conversion_job__active_job_for_uuid__raises(
        self, tmp_path: Path, active_status: str
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.flac")
        other = self._add(database, tmp_path / "b.flac")
        first = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)
        if active_status == "running":
            database.mark_conversion_job_running(first)

        with pytest.raises(ConversionJobActive) as exc_info:
            database.insert_conversion_job(track.uuid_id, "mp3", "mp3", 320)

        assert exc_info.value.job_id == first
        assert exc_info.value.uuid_id == track.uuid_id
        # Only the one uuid is blocked.
        database.insert_conversion_job(other.uuid_id, "mp3", "mp3", 320)
        assert len(database.list_conversion_jobs(uuid_id=track.uuid_id)[0]) == 1

    @pytest.mark.parametrize("terminal", ["done", "failed", "cancelled"])
    def test_insert_conversion_job__previous_job_terminal__allowed(
        self, tmp_path: Path, terminal: str
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.flac")
        first = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)
        if terminal == "cancelled":
            database.mark_conversion_job_cancelled(first)
        else:
            database.mark_conversion_job_running(first)
            if terminal == "failed":
                database.mark_conversion_job_failed(first, "boom")
            else:
                database.complete_conversion_job(
                    first, track.uuid_id, result=ConversionResult(AAC_192), file_size=None
                )

        second = database.insert_conversion_job(track.uuid_id, "mp3", "mp3", 320)
        assert second != first

    def test_list_conversion_jobs_with_status__returns_only_that_status_oldest_first(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        tracks = [self._add(database, tmp_path / f"{n}.flac") for n in "abcd"]
        queued_1 = database.insert_conversion_job(tracks[0].uuid_id, "aac", "m4a", 192)
        running = database.insert_conversion_job(tracks[1].uuid_id, "flac", "flac", None)
        queued_2 = database.insert_conversion_job(tracks[2].uuid_id, "mp3", "mp3", 320)
        cancelled = database.insert_conversion_job(tracks[3].uuid_id, "mp3", "mp3", 320)
        database.mark_conversion_job_running(running)
        database.mark_conversion_job_cancelled(cancelled)

        assert [j["id"] for j in database.list_conversion_jobs_with_status("running")] == [running]
        assert [j["id"] for j in database.list_conversion_jobs_with_status("queued")] == [
            queued_1,
            queued_2,
        ]
        assert database.list_conversion_jobs_with_status("done") == []
        assert "base_revision" in database.list_conversion_jobs_with_status("queued")[0]

    def test_apply_conversion_result__unknown_uuid__raises_track_not_found(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        with pytest.raises(TrackNotFound), database._connection(commit=True) as conn:
            database._apply_conversion_result(conn, "no-such-uuid", AAC_192, file_size=None)

    def test_conversion_jobs_table__is_created_at_latest_schema_version(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        with database._connection() as conn:
            # Table must actually exist and be queryable, not just declared.
            conn.execute("SELECT * FROM conversion_jobs LIMIT 0")
            columns = [r[1] for r in conn.execute("PRAGMA table_info(conversion_jobs)")]
            assert columns[-2:] == ["base_revision", "owner_id"]

    def test_list_conversion_jobs__filters_by_uuid_and_status(self, tmp_path: Path) -> None:
        database = self._db(tmp_path)
        track_a = self._add(database, tmp_path / "a.flac")
        track_b = self._add(database, tmp_path / "b.flac")
        track_c = self._add(database, tmp_path / "c.flac")
        job_a1 = database.insert_conversion_job(track_a.uuid_id, "aac", "m4a", 192)
        database.mark_conversion_job_cancelled(job_a1)  # frees track_a for a 2nd job
        job_a2 = database.insert_conversion_job(track_a.uuid_id, "mp3", "mp3", 320)
        job_b1 = database.insert_conversion_job(track_b.uuid_id, "flac", "flac", None)
        job_c1 = database.insert_conversion_job(track_c.uuid_id, "aac", "m4a", 256)
        database.mark_conversion_job_running(job_a2)

        by_uuid, _ = database.list_conversion_jobs(uuid_id=track_a.uuid_id)
        assert {j["id"] for j in by_uuid} == {job_a1, job_a2}

        by_status, _ = database.list_conversion_jobs(statuses=["running"])
        assert {j["id"] for j in by_status} == {job_a2}

        by_statuses, _ = database.list_conversion_jobs(statuses=["queued", "running"])
        assert [j["id"] for j in by_statuses] == [job_a2, job_b1, job_c1]

        combined, _ = database.list_conversion_jobs(
            uuid_id=track_a.uuid_id, statuses=["cancelled", "done"]
        )
        assert [j["id"] for j in combined] == [job_a1]

        # An empty list means "no status filter", same as None.
        unfiltered, _ = database.list_conversion_jobs(statuses=[])
        assert len(unfiltered) == 4

        all_jobs, cursor = database.list_conversion_jobs()
        assert {j["id"] for j in all_jobs} == {job_a1, job_a2, job_b1, job_c1}
        assert cursor is None

    def test_list_conversion_jobs__pagination__cursor_advances_until_exhausted(
        self, tmp_path: Path
    ) -> None:
        database = self._db(tmp_path)
        track = self._add(database, tmp_path / "a.flac")
        job_ids = []
        for _ in range(5):
            job_id = database.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)
            database.mark_conversion_job_cancelled(job_id)
            job_ids.append(job_id)

        page1, cursor1 = database.list_conversion_jobs(after_id=0, limit=2)
        assert [j["id"] for j in page1] == job_ids[0:2]
        assert cursor1 == job_ids[1]

        page2, cursor2 = database.list_conversion_jobs(after_id=cursor1, limit=2)
        assert [j["id"] for j in page2] == job_ids[2:4]
        assert cursor2 == job_ids[3]

        page3, cursor3 = database.list_conversion_jobs(after_id=cursor2, limit=2)
        assert [j["id"] for j in page3] == job_ids[4:5]
        assert cursor3 is None

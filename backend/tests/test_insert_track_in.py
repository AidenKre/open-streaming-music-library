"""``_insert_track_in(conn, ...)``, the transaction-aware insertion helper;
``add_track`` is the wrapper with the same bool contract.

``stat`` is required and taken before the transaction by every caller, so
uploads never store NULL ``stat_*``. The helper runs on the caller's
connection: it never opens, commits or closes one, raises instead of
swallowing, and stores exactly the ``stat`` it is given. Rows are read back
with plain SQL."""

import inspect
import os
import sqlite3
from pathlib import Path

import pytest

from app.database.database import Database
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services import audio_identity
from app.services.audio_identity import (
    AudioIdentity,
    ExactAudioHash,
    FingerprintIdentity,
    StatSnapshot,
)
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql

DIGEST = "ab" * 32
STAT = (4321, 1_700_000_000_123_456_789, 98765)


def _identity() -> AudioIdentity:
    return AudioIdentity(
        exact=ExactAudioHash("pcm_sha256", DIGEST, 44100, 2, 16),
        tool_versions="ffmpeg 8.1",
        computed_at=1700,
    )


def _track(path: Path, *, title: str = "Airbag", identity: AudioIdentity | None = None) -> Track:
    track = Track(
        file_path=path,
        metadata=TrackMetaData(
            title=title,
            artist="Radiohead",
            album="OK Computer",
            codec="flac",
            duration=287.5,
            bitrate_kbps=900.0,
            sample_rate_hz=44100,
            channels=2,
        ),
    )
    track.audio_identity = identity if identity is not None else _identity()
    return track


def _master(tmp_path: Path, name: str = "a.flac", content: bytes = b"audio bytes") -> Path:
    path = tmp_path / "lib" / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(content)
    return path


def _stat_of(db: OwnedTestDatabase, uuid_id: str) -> tuple[int | None, ...] | None:
    rows = sql(
        db,
        "SELECT stat_size, stat_mtime_ns, stat_inode FROM track_audio_identity WHERE uuid_id = ?",
        (uuid_id,),
    )
    return None if not rows else tuple(rows[0].values())


def test_the_helper_stores_exactly_the_stat_it_is_given_not_the_files(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    master = _master(tmp_path)
    track = _track(master)

    with db._connection(commit=True) as conn:
        db._insert_track_in(
            conn,
            track,
            owner_id=db.owner_id,
            fingerprinter_present=False,
            stat=STAT,
            file_size=4321,
        )

    assert _stat_of(db, track.uuid_id) == STAT
    real = os.stat(master)
    assert (real.st_size, real.st_mtime_ns, real.st_ino) != STAT  # the file's own stat was not used


def test_the_helper_inserts_the_track_its_metadata_search_row_and_identity(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    track = _track(_master(tmp_path))

    with db._connection(commit=True) as conn:
        revision = db._insert_track_in(
            conn,
            track,
            owner_id=db.owner_id,
            fingerprinter_present=False,
            stat=STAT,
            file_size=4321,
        )

    [row] = sql(
        db, "SELECT owner_id, file_path, revision FROM tracks WHERE uuid_id = ?", (track.uuid_id,)
    )
    assert row == {"owner_id": db.owner_id, "file_path": str(track.file_path), "revision": revision}
    assert revision > 0
    [meta] = sql(
        db, "SELECT title, codec, duration FROM trackmetadata WHERE uuid_id = ?", (track.uuid_id,)
    )
    assert meta == {"title": "Airbag", "codec": "flac", "duration": 287.5}
    # fts_tracks is contentless: find the row by matching each column.
    [track_id] = [
        r["id"] for r in sql(db, "SELECT id FROM tracks WHERE uuid_id = ?", (track.uuid_id,))
    ]
    for query in ("title:airbag", "artist_name:radiohead", 'album_name:"ok computer"'):
        hits = sql(db, "SELECT rowid FROM fts_tracks WHERE fts_tracks MATCH ?", (query,))
        assert [h["rowid"] for h in hits] == [track_id], query
    [ident] = sql(
        db,
        "SELECT exact_state, exact_digest FROM track_audio_identity WHERE uuid_id = ?",
        (track.uuid_id,),
    )
    assert ident == {"exact_state": "current", "exact_digest": DIGEST}


def test_adding_a_track_leaves_another_users_tombstone_alone(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    """A re-added track clears its own tombstone (the delete would otherwise be
    sent to clients again); a tombstone another user holds for the same id is
    that user's, and stays."""
    from tests.owned_database import add_test_user

    other = add_test_user(db, "other")
    track = _track(_master(tmp_path))
    sql(
        db,
        "INSERT INTO track_tombstones (uuid_id, deleted_at, revision, owner_id) "
        "VALUES (?, 0, 1, ?)",
        (track.uuid_id, other),
    )

    with db._connection(commit=True) as conn:
        db._insert_track_in(
            conn,
            track,
            owner_id=db.owner_id,
            fingerprinter_present=False,
            stat=STAT,
            file_size=4321,
        )

    assert sql(db, "SELECT owner_id FROM track_tombstones WHERE uuid_id = ?", (track.uuid_id,)) == [
        {"owner_id": other}
    ]


def test_adding_a_track_clears_its_owners_own_tombstone(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    track = _track(_master(tmp_path))
    sql(
        db,
        "INSERT INTO track_tombstones (uuid_id, deleted_at, revision, owner_id) "
        "VALUES (?, 0, 1, ?)",
        (track.uuid_id, db.owner_id),
    )

    with db._connection(commit=True) as conn:
        db._insert_track_in(
            conn,
            track,
            owner_id=db.owner_id,
            fingerprinter_present=False,
            stat=STAT,
            file_size=4321,
        )

    assert (
        sql(db, "SELECT owner_id FROM track_tombstones WHERE uuid_id = ?", (track.uuid_id,)) == []
    )


def test_a_none_stat_is_stored_as_unknown_never_zero(db: OwnedTestDatabase, tmp_path: Path) -> None:
    track = _track(_master(tmp_path))

    with db._connection(commit=True) as conn:
        db._insert_track_in(
            conn,
            track,
            owner_id=db.owner_id,
            fingerprinter_present=False,
            stat=None,
            file_size=None,
        )

    assert _stat_of(db, track.uuid_id) == (None, None, None)


def test_stat_is_a_required_keyword() -> None:
    params = inspect.signature(Database._insert_track_in).parameters
    for name in ("owner_id", "fingerprinter_present", "stat", "file_size"):
        assert params[name].kind is inspect.Parameter.KEYWORD_ONLY, name
        assert params[name].default is inspect.Parameter.empty, name


def test_the_helper_leaves_the_transaction_to_its_caller(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    """It never commits: the caller's rollback leaves no row behind."""
    track = _track(_master(tmp_path))

    conn = sqlite3.connect(db.context.database_path)
    try:
        conn.row_factory = sqlite3.Row  # what Database._connection sets
        conn.execute("PRAGMA foreign_keys = ON")
        conn.execute("BEGIN IMMEDIATE")
        db._insert_track_in(
            conn,
            track,
            owner_id=db.owner_id,
            fingerprinter_present=False,
            stat=STAT,
            file_size=4321,
        )
        assert conn.in_transaction
        conn.rollback()
    finally:
        conn.close()

    assert sql(db, "SELECT uuid_id FROM tracks") == []
    assert sql(db, "SELECT uuid_id FROM track_audio_identity") == []


def test_the_helper_raises_where_add_track_answers_false(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    """A malformed carried print raises out of the helper; through
    add_track the same failure is ``False`` with nothing stored."""
    bad = AudioIdentity(
        exact=ExactAudioHash("pcm_sha256", DIGEST, 44100, 2, 16),
        tool_versions="ffmpeg 8.1",
        computed_at=1700,
        fingerprint=FingerprintIdentity("current", "fpcalc", "chromaprint-2", -1.0, (1, 2, 3)),
    )
    first = _track(_master(tmp_path, "a.flac"), identity=bad)
    with pytest.raises(ValueError), db._connection(commit=True) as conn:
        db._insert_track_in(
            conn,
            first,
            owner_id=db.owner_id,
            fingerprinter_present=True,
            stat=STAT,
            file_size=4321,
        )
    assert sql(db, "SELECT uuid_id FROM tracks") == []

    second = _track(_master(tmp_path, "b.flac"), identity=bad)
    assert db.add_track(second, fingerprinter_present=True) is False
    assert sql(db, "SELECT uuid_id FROM tracks") == []


def test_add_track_still_stores_the_masters_stat(db: OwnedTestDatabase, tmp_path: Path) -> None:
    master = _master(tmp_path)
    track = _track(master)

    assert db.add_track(track) is True

    st = os.stat(master)
    assert _stat_of(db, track.uuid_id) == (st.st_size, st.st_mtime_ns, st.st_ino)


def test_add_track_takes_the_stat_before_it_holds_the_write_lock(
    db: OwnedTestDatabase, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The stat is taken before the transaction. Proof: while it is taken,
    another connection can still start a write transaction."""
    master = _master(tmp_path)
    track = _track(master)
    real = audio_identity.stat_snapshot
    seen = []

    def probing_stat(path: str | Path) -> StatSnapshot | None:
        other = sqlite3.connect(db.context.database_path, timeout=0)
        try:
            other.execute("BEGIN IMMEDIATE")
            other.rollback()
            seen.append("free")
        except sqlite3.OperationalError:
            seen.append("locked")
        finally:
            other.close()
        return real(path)

    monkeypatch.setattr(audio_identity, "stat_snapshot", probing_stat)

    assert db.add_track(track) is True
    assert seen == ["free"]

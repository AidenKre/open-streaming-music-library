"""Owned rows are written with their owner.

Owned inserts take a required keyword-only ``owner_id`` with no default
(omitting it is a ``TypeError``). Rows derived from an existing owned row
(a tombstone, an edit's artist and album) take that row's owner. These tests
only check what is stored.
"""

import sqlite3
from pathlib import Path

import pytest

from app.database.database import Database
from app.database.track_writes import AudioColumns, ConversionResult, JournalRow
from app.database.tracks import SIZE_UNCHANGED
from app.models import Track, TrackMetaData
from app.models.history import HistoryEvent
from tests.conftest import AppClient
from tests.database_fixtures import make_db, plain_database
from tests.rows import must
from tests.sqlite_helpers import sql_rows
from tests.track_removal import delete_track


@pytest.fixture
def db(tmp_path: Path) -> Database:
    return plain_database(tmp_path)


def _user(db: Database, name: str) -> int:
    conn = sqlite3.connect(db.context.database_path)
    try:
        uid = conn.execute(
            "INSERT INTO users (username, username_key, password_hash, library_folder, "
            "created_at) VALUES (?, ?, 'h', ?, 1)",
            (name, name.lower(), name.lower()),
        ).lastrowid
        conn.commit()
        return must(uid)
    finally:
        conn.close()


def _track(title: str = "Airbag", artist: str = "Radiohead", album: str = "OK Computer") -> Track:
    return Track(
        file_path=Path(f"/music/{title}.flac"),
        metadata=TrackMetaData(
            title=title,
            artist=artist,
            album=album,
            codec="flac",
            duration=1.0,
            bitrate_kbps=900.0,
            sample_rate_hz=44100,
            channels=2,
        ),
    )


def test_add_track_requires_an_owner(db: Database) -> None:
    with pytest.raises(TypeError):
        # Reason: the call leaves the owner out on purpose.
        db.add_track(_track())  # pyright: ignore[reportCallIssue]


def test_add_track_stores_the_owner_on_the_track_and_its_parents(db: Database) -> None:
    sam = _user(db, "Sam")
    track = _track()

    assert db.add_track(track, owner_id=sam)

    assert sql_rows(db, "SELECT owner_id FROM tracks WHERE uuid_id = ?", (track.uuid_id,)) == [
        (sam,)
    ]
    assert sql_rows(db, "SELECT name, owner_id FROM artists") == [("Radiohead", sam)]
    assert must(db.get_track_by_uuid(track.uuid_id, owner_id=sam)).owner_id == sam


def test_two_owners_get_their_own_artist_and_album(db: Database) -> None:
    sam, alex = _user(db, "Sam"), _user(db, "Alex")

    assert db.add_track(_track("Airbag"), owner_id=sam)
    assert db.add_track(_track("Lucky", artist="RADIOHEAD"), owner_id=alex)
    assert db.add_track(_track("Karma Police"), owner_id=sam)

    artists = sql_rows(db, "SELECT owner_id, name_lower FROM artists ORDER BY owner_id")
    assert artists == sorted([(sam, "radiohead"), (alex, "radiohead")])
    albums = sql_rows(
        db,
        "SELECT ar.owner_id, al.name_lower FROM albums al "
        "JOIN artists ar ON ar.id = al.artist_id ORDER BY ar.owner_id",
    )
    assert albums == sorted([(sam, "ok computer"), (alex, "ok computer")])
    # Each track links to its own owner's parents.
    links = sql_rows(
        db,
        "SELECT t.owner_id, ar.owner_id FROM tracks t "
        "JOIN trackmetadata tm ON tm.uuid_id = t.uuid_id "
        "JOIN artists ar ON ar.id = tm.artist_id",
    )
    assert all(track_owner == artist_owner for track_owner, artist_owner in links)
    assert len(links) == 3


def test_an_edit_links_parents_of_the_tracks_own_owner(db: Database) -> None:
    sam, alex = _user(db, "Sam"), _user(db, "Alex")
    assert db.add_track(_track("Airbag", artist="Radiohead"), owner_id=sam)
    alex_track = _track("Song", artist="Someone Else", album="Other")
    assert db.add_track(alex_track, owner_id=alex)
    revision = must(db.get_track_by_uuid(alex_track.uuid_id, owner_id=alex)).revision

    db.apply_track_metadata_edit(
        alex_track.uuid_id,
        {"artist": "Radiohead", "album": "OK Computer"},
        revision,
        owner_id=alex,
        file_size=SIZE_UNCHANGED,
    )

    [(artist_owner, album_artist_owner)] = sql_rows(
        db,
        "SELECT ar.owner_id, al_ar.owner_id FROM trackmetadata tm "
        "JOIN artists ar ON ar.id = tm.artist_id "
        "JOIN albums al ON al.id = tm.album_id "
        "JOIN artists al_ar ON al_ar.id = al.artist_id WHERE tm.uuid_id = ?",
        (alex_track.uuid_id,),
    )
    assert (artist_owner, album_artist_owner) == (alex, alex)
    assert sorted(
        sql_rows(db, "SELECT owner_id FROM artists WHERE name_lower = 'radiohead'")
    ) == sorted([(sam,), (alex,)])


def test_a_tombstone_keeps_the_deleted_tracks_owner(tmp_path: Path) -> None:
    db = make_db(tmp_path)
    sam = _user(db, "Sam")
    track = _track()
    assert db.add_track(track, owner_id=sam)

    assert delete_track(db, track.uuid_id, owner_id=sam)

    assert sql_rows(
        db, "SELECT owner_id FROM track_tombstones WHERE uuid_id = ?", (track.uuid_id,)
    ) == [(sam,)]


# ── conversion jobs and the edit journal ────────────────────────────────────


def _owned_track(db: Database, owner: int) -> Track:
    track = _track()
    assert db.add_track(track, owner_id=owner)
    return must(db.get_track_by_uuid(track.uuid_id, owner_id=owner))


def test_conversion_jobs_require_and_store_an_owner(db: Database) -> None:
    sam = _user(db, "Sam")
    track = _owned_track(db, sam)
    with pytest.raises(TypeError):
        # Reason: the call leaves the owner out on purpose.
        db.insert_conversion_job(track.uuid_id, "aac", "m4a", 192)  # pyright: ignore[reportCallIssue]

    job_id = db.insert_conversion_job(track.uuid_id, "aac", "m4a", 192, owner_id=sam)

    assert sql_rows(db, "SELECT owner_id FROM conversion_jobs WHERE id = ?", (job_id,)) == [(sam,)]
    assert must(db.get_conversion_job(job_id, owner_id=sam))["owner_id"] == sam
    assert [j["owner_id"] for j in db.list_conversion_jobs_with_status("queued", owner_id=sam)] == [
        sam
    ]


def test_journal_entries_require_and_store_an_owner(db: Database) -> None:
    sam = _user(db, "Sam")
    track = _owned_track(db, sam)
    with pytest.raises(TypeError):
        # Reason: the call leaves the owner out on purpose.
        db.insert_journal_entries(  # pyright: ignore[reportCallIssue]
            [JournalRow("inplace", track.uuid_id, old_path="/a", temp_path="/t")]
        )

    entry = db.insert_journal_entries(
        [JournalRow("inplace", track.uuid_id, old_path="/a", temp_path="/t")], owner_id=sam
    )[0]

    assert sql_rows(db, "SELECT owner_id FROM edit_journal WHERE id = ?", (entry,)) == [(sam,)]
    assert [e["owner_id"] for e in db.list_journal_entries(owner_id=sam)] == [sam]


def test_an_inplace_conversion_journal_row_takes_the_jobs_owner(db: Database) -> None:
    sam = _user(db, "Sam")
    track = _owned_track(db, sam)
    job_id = db.insert_conversion_job(track.uuid_id, "aac", "m4a", 192, owner_id=sam)
    assert db.mark_conversion_job_running(job_id, owner_id=sam)

    journal = (str(track.file_path), "/staging/t.m4a")
    _, entry = db.complete_conversion_job(
        job_id,
        track.uuid_id,
        result=ConversionResult(AudioColumns("aac", 192.0, 44100, 2), inplace_journal=journal),
        owner_id=sam,
        file_size=None,
    )

    assert sql_rows(db, "SELECT owner_id FROM edit_journal WHERE id = ?", (entry,)) == [(sam,)]


# ── history ─────────────────────────────────────────────────────────────────


def _history_event(event_uuid: str = "00000000-0000-4000-8000-000000000001") -> HistoryEvent:
    from app.models.history import HistoryEvent

    return HistoryEvent.model_validate(
        {
            "event_uuid": event_uuid,
            "kind": "play",
            "entity_type": "track",
            "entity_ref": "t-1",
            "occurred_at": 1_800_000_000_000,
            "seconds_played": 12.5,
            "track_length": 200.0,
        }
    )


def test_history_inserts_require_and_store_an_owner(db: Database) -> None:
    sam = _user(db, "Sam")
    with pytest.raises(TypeError):
        # Reason: the call leaves the owner out on purpose.
        db.insert_history_events([_history_event()])  # pyright: ignore[reportCallIssue]

    db.insert_history_events([_history_event()], owner_id=sam)

    assert sql_rows(db, "SELECT owner_id, typeof(owner_id) FROM history_events") == [
        (sam, "integer")
    ]


def test_history_hooks_see_the_owner_of_each_new_event(db: Database) -> None:
    from app.services.history_hooks import register_history_hook, unregister_history_hook

    sam = _user(db, "Sam")
    seen = []
    register_history_hook("owner-probe", lambda conn, events: seen.extend(events))
    try:
        db.insert_history_events([_history_event()], owner_id=sam)
    finally:
        unregister_history_hook("owner-probe")

    assert [event["owner_id"] for event in seen] == [sam]


def test_posted_history_belongs_to_the_master_admin(app_client: AppClient) -> None:
    event = _history_event().model_dump()
    response = app_client.post("/history", json={"events": [event]})
    assert response.status_code == 200, response.text

    path = app_client.app.state.database.context.database_path
    conn = sqlite3.connect(path)
    try:
        owners = conn.execute("SELECT owner_id FROM history_events").fetchall()
    finally:
        conn.close()
    assert owners == [(app_client.app.state.admin_user_id,)]

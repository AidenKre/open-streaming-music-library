"""Helpers for the scrobble-outbox subscriber tests: catalog tracks
with exact tag values, listens posted through the real ``POST /history`` and
the outbox rows read back in plain SQL.

``outbox_rig`` opens a started app (``tests/lastfm_routes.open_rig``) and
re-installs the subscriber with the rig's fixed wall clock, so the server
clock is ``rig.wall``."""

import contextlib
import json
import sqlite3
import uuid
from collections.abc import Iterator, Mapping
from pathlib import Path
from typing import Any

import httpx
import pytest

from app.models import Track, TrackMetaData
from app.models.history import HistoryEvent
from app.services import history_hooks
from app.services.lastfm_outbox import HOOK_NAME, install_scrobble_outbox, uninstall_scrobble_outbox
from tests.database_fixtures import make_db
from tests.lastfm_routes import OpenAppClient, Rig, admin_id, open_rig, rows, seed_connection
from tests.lastfm_sender_rig import DatabaseRig, SenderRig, make_rig
from tests.sqlite_helpers import sql_exec

OCCURRED_AT = 1_799_999_000_000  # 1_000 s before the rig's wall clock
TIMESTAMP = 1_799_999_000

OUTBOX_COLUMNS = (
    "event_uuid",
    "owner_id",
    "payload",
    "listened_at_s",
    "status",
    "result_code",
    "attempts",
    "alone",
    "created_at",
    "done_at",
)


@contextlib.contextmanager
def outbox_rig(open_app_client: OpenAppClient, server_state: str = "running") -> Iterator[Rig]:
    with open_rig(open_app_client, server_state) as rig:
        install_scrobble_outbox(rig.state, now_ms=rig.wall)
        yield rig


@contextlib.contextmanager
def direct_outbox_rig(tmp_path: Path) -> Iterator[SenderRig]:
    """A sender rig over a held database with the subscriber installed on the
    rig's fixed wall clock; listens go in through the database (no HTTP). The
    rig never starts its sender. The hook, the rig's client and the database
    are released on exit, also after a failure."""
    assert HOOK_NAME not in history_hooks._hooks, (
        "a subscriber from an earlier app is still registered"
    )
    db = make_db(tmp_path, held=True)
    try:
        rig = make_rig(tmp_path, db=db)
        try:
            install_scrobble_outbox(rig.state, now_ms=rig.wall)
            yield rig
        finally:
            uninstall_scrobble_outbox()
            rig.client.close()
    finally:
        db.close()


@pytest.fixture(scope="module")
def direct_matrix(tmp_path_factory: pytest.TempPathFactory) -> Iterator[SenderRig]:
    """One direct rig for a module of matrix cases, with one opted-in owner;
    ``queue_direct`` clears the rows between cases."""
    with direct_outbox_rig(tmp_path_factory.mktemp("lastfm-matrix")) as rig:
        seed_connection(rig, rig.db.owner_id, opted_in=True)
        yield rig


def insert_listens(rig: DatabaseRig, events: list[dict[str, Any]], *, owner: int) -> list[str]:
    """Store ``events`` (dicts of ``listen``) for ``owner`` through the database,
    as ``POST /history`` does after its validation."""
    return rig.db.insert_history_events([HistoryEvent(**event) for event in events], owner_id=owner)


def add_catalog_track(rig: DatabaseRig, folder: Path, owner: int, **tags: str | None) -> str:
    """A track of ``owner`` through the real ``add_track``, then its four
    Last.fm-relevant tags set to exactly the given values (None, "", spaces
    and all). Defaults: a real song with every tag present."""
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f"{uuid.uuid4().hex}.flac"
    path.write_bytes(b"not really flac")
    track = Track(
        file_path=path,
        metadata=TrackMetaData(
            codec="flac",
            duration=284.0,
            bitrate_kbps=900.0,
            sample_rate_hz=44100,
            channels=2,
            title="Airbag",
            artist="Radiohead",
            album="OK Computer",
        ),
    )
    assert rig.db.add_track(track, owner_id=owner)
    values = {
        "title": "Airbag",
        "artist": "Radiohead",
        "album": "OK Computer",
        "album_artist": None,
    }
    values.update(tags)
    conn = sqlite3.connect(rig.db.context.database_path)
    try:
        conn.execute(
            "UPDATE trackmetadata SET title = ?, artist = ?, album = ?, album_artist = "
            "? WHERE uuid_id = ?",
            (
                values["title"],
                values["artist"],
                values["album"],
                values["album_artist"],
                track.uuid_id,
            ),
        )
        conn.commit()
    finally:
        conn.close()
    return track.uuid_id


def listen(track_uuid: str, occurred_at: int, **overrides: object) -> dict:
    """A qualifying Last.fm listen by default: 200 of 284 seconds played."""
    event = {
        "event_uuid": str(uuid.uuid4()),
        "kind": "play",
        "entity_type": "track",
        "entity_ref": track_uuid,
        "occurred_at": occurred_at,
        "seconds_played": 200.0,
        "track_length": 284.0,
    }
    event.update(overrides)
    return event


def post(rig: Rig, events: list[dict], headers: dict[str, str] | None = None) -> httpx.Response:
    response = rig.client.post("/history", json={"events": events}, headers=headers)
    assert response.status_code == 200, response.text
    return response


def outbox(rig: DatabaseRig, owner: int | None = None) -> list[dict]:
    sql = f"SELECT {', '.join(OUTBOX_COLUMNS)} FROM scrobble_outbox"
    params = ()
    if owner is not None:
        sql += " WHERE owner_id = ?"
        params = (owner,)
    found = [
        dict(zip(OUTBOX_COLUMNS, row, strict=False))
        for row in rows(rig, sql + " ORDER BY created_at, event_uuid", params)
    ]
    for row in found:
        row["payload"] = json.loads(row["payload"])
    return found


def history_uuids(rig: DatabaseRig) -> set[str]:
    return {uid for (uid,) in rows(rig, "SELECT event_uuid FROM history_events")}


def hook_failures(rig: DatabaseRig) -> list:
    return rows(rig, "SELECT subscriber, event_uuid FROM history_hook_failures")


def queue(
    open_app_client: OpenAppClient,
    tmp_path: Path,
    *,
    tags: Mapping[str, str | None] | None = None,
    occurred_at: int = OCCURRED_AT,
    **event: object,
) -> dict[str, Any] | None:
    """Posts one listen of a fresh track with ``tags``; returns its payload, or
    None when no row was made (the history row is always stored)."""
    with outbox_rig(open_app_client) as rig:
        owner = admin_id(rig)
        seed_connection(rig, owner, opted_in=True)
        track = add_catalog_track(rig, tmp_path / "m", owner, **(tags or {}))
        sent = listen(track, occurred_at, **event)

        post(rig, [sent])

        assert sent["event_uuid"] in history_uuids(rig)
        found = outbox(rig)
        assert len(found) <= 1
        return found[0]["payload"] if found else None


def queue_direct(
    rig: SenderRig,
    tmp_path: Path,
    *,
    tags: Mapping[str, str | None] | None = None,
    occurred_at: int = OCCURRED_AT,
    **event: object,
) -> dict[str, Any] | None:
    """``queue`` without HTTP, on a ``direct_matrix`` rig: clears the last case's
    rows, stores one listen of a fresh track with ``tags`` for the rig's owner and
    returns the one outbox payload, or None when no row was made (the history row
    is always stored)."""
    for table in ("scrobble_outbox", "history_events", "history_hook_failures"):
        sql_exec(rig.db, f"DELETE FROM {table}")
    owner = rig.db.owner_id
    track = add_catalog_track(rig, tmp_path / "m", owner, **(tags or {}))
    sent = listen(track, occurred_at, **event)

    insert_listens(rig, [sent], owner=owner)

    assert sent["event_uuid"] in history_uuids(rig)
    found = outbox(rig)
    assert len(found) <= 1
    return found[0]["payload"] if found else None

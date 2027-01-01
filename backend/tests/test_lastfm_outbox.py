"""The ``lastfm_scrobble_outbox`` subscriber on the history-insert hook.

- It is registered whenever the server is not ``off`` (running, stopped at
  startup, stopped at run time all queue) and is gone when it is ``off``.
- It runs inside ``POST /history``'s own transaction: a history failure after
  the outbox write rolls both back; a replayed duplicate creates nothing;
  events stored before opt-in are never backfilled.
- One row per new event that passes, in order: the owner has ``opted_in = 1``
  and ``needs_reconnect = 0``; ``kind = 'play'`` and ``entity_type = 'track'``;
  the track is in the owner's catalog (``live_tracks``: not another user's, not
  pending deletion).
- The row: ``status 'pending'``, no result code, no attempts, not ``alone``,
  ``created_at`` the server clock, no ``done_at``, ``listened_at_s =
  occurred_at // 1000`` and a frozen payload in Last.fm's names.

Expected values here are written out by hand, never computed by the code under
test."""

import sqlite3
import time
from collections.abc import Iterator
from pathlib import Path
from typing import Any, NoReturn, TypedDict, Unpack

import pytest

from app.services import history_hooks
from tests.conftest import ConfigureApp, OpenAppClient
from tests.lastfm_clean_env import clean_lastfm_env  # noqa: F401
from tests.lastfm_fake import ok_scrobbles, scrobble_result
from tests.lastfm_outbox_helpers import (
    add_catalog_track,
    direct_outbox_rig,
    history_uuids,
    hook_failures,
    insert_listens,
    listen,
    outbox,
    outbox_rig,
    post,
)
from tests.lastfm_routes import (
    BASE,
    SeedRig,
    admin_id,
    clean_env,
    open_rig,
    seed_connection,
    seed_token,
)
from tests.lastfm_sender_rig import SenderRig, execute, sent
from tests.owned_database import add_test_user
from tests.pending_deletion import mark_pending_deletion
from tests.rows import must
from tests.track_removal import delete_track


class _ConnectionOptions(TypedDict, total=False):
    account: str
    session_key: str
    needs_reconnect: bool


@pytest.fixture
def rig(tmp_path: Path) -> Iterator[SenderRig]:
    """A rig over a held database with the subscriber installed; no HTTP."""
    with direct_outbox_rig(tmp_path) as rig:
        yield rig


def _opted_in(rig: SeedRig, owner: int, **kwargs: Unpack[_ConnectionOptions]) -> str:
    return seed_connection(rig, owner, opted_in=True, **kwargs)


# ── the row ──────────────────────────────────────────────────────────────────


def test_a_qualifying_listen_is_queued_with_its_row_and_frozen_payload(
    rig: SenderRig, tmp_path: Path
) -> None:
    owner = rig.db.owner_id
    _opted_in(rig, owner)
    track = add_catalog_track(rig, tmp_path / "m", owner)
    occurred_at = rig.wall.ms - 300_123  # 1_799_999_699_877 ms
    event = listen(track, occurred_at)

    insert_listens(rig, [event], owner=owner)

    assert outbox(rig) == [
        {
            "event_uuid": event["event_uuid"],
            "owner_id": owner,
            "payload": {
                "artist": "Radiohead",
                "track": "Airbag",
                "timestamp": 1_799_999_699,
                "album": "OK Computer",
                "duration": 284,
            },
            "listened_at_s": 1_799_999_699,
            "status": "pending",
            "result_code": None,
            "attempts": 0,
            "alone": 0,
            "created_at": rig.wall.ms,
            "done_at": None,
        }
    ]
    assert hook_failures(rig) == []


def test_every_field_the_hook_writes_is_a_field_the_sender_sends(
    rig: SenderRig, tmp_path: Path
) -> None:
    """One play with every optional field and one with none reach Last.fm as stored."""
    owner = rig.db.owner_id
    _opted_in(rig, owner)
    full = add_catalog_track(rig, tmp_path / "m", owner, album_artist="Thom Yorke")
    bare = add_catalog_track(rig, tmp_path / "n", owner, album=None)
    plays = [
        listen(full, 1_799_999_000_000),
        listen(bare, 1_799_999_500_000, seconds_played=240.0, track_length=None),
    ]
    insert_listens(rig, plays, owner=owner)
    rig.wall.advance_s(61)
    rig.fake.queue(
        ok_scrobbles(2, 0, [scrobble_result(1_799_999_000), scrobble_result(1_799_999_500)])
    )

    rig.sender.run_pass()

    assert [request.fields for request in sent(rig)] == [
        [
            {
                "artist": "Radiohead",
                "track": "Airbag",
                "timestamp": "1799999000",
                "album": "OK Computer",
                "albumArtist": "Thom Yorke",
                "duration": "284",
            },
            {"artist": "Radiohead", "track": "Airbag", "timestamp": "1799999500"},
        ]
    ]


def test_listened_at_is_the_listen_start_in_whole_unix_seconds(
    rig: SenderRig, tmp_path: Path
) -> None:
    owner = rig.db.owner_id
    _opted_in(rig, owner)
    track = add_catalog_track(rig, tmp_path / "m", owner)
    events = [listen(track, ms) for ms in (1_700_000_000_000, 1_700_000_000_999, 1_700_000_001_000)]

    insert_listens(rig, events, owner=owner)

    got = {
        row["event_uuid"]: (row["listened_at_s"], row["payload"]["timestamp"])
        for row in outbox(rig)
    }
    assert got == {
        events[0]["event_uuid"]: (1_700_000_000, 1_700_000_000),
        events[1]["event_uuid"]: (1_700_000_000, 1_700_000_000),
        events[2]["event_uuid"]: (1_700_000_001, 1_700_000_001),
    }


def test_each_new_event_of_a_batch_gets_its_own_row(rig: SenderRig, tmp_path: Path) -> None:
    owner = rig.db.owner_id
    _opted_in(rig, owner)
    track = add_catalog_track(rig, tmp_path / "m", owner)
    events = [listen(track, rig.wall.ms - 1_000_000 + i * 1000) for i in range(5)]

    insert_listens(rig, events, owner=owner)

    assert sorted(row["event_uuid"] for row in outbox(rig)) == sorted(
        e["event_uuid"] for e in events
    )


def test_a_later_rename_does_not_change_a_queued_payload(rig: SenderRig, tmp_path: Path) -> None:
    owner = rig.db.owner_id
    _opted_in(rig, owner)
    track = add_catalog_track(rig, tmp_path / "m", owner)
    insert_listens(rig, [listen(track, rig.wall.ms - 300_000)], owner=owner)
    [before] = outbox(rig)

    execute(
        rig,
        "UPDATE trackmetadata SET title = 'Renamed', artist = 'Someone' WHERE uuid_id = ?",
        (track,),
    )

    assert outbox(rig) == [before]


# ── registration per server state ────────────────────────────────────────────


def _now_ms() -> int:
    return time.time_ns() // 1_000_000


@pytest.mark.parametrize(("server_state", "queued"), [("off", 0), ("running", 1), ("stopped", 1)])
def test_the_startup_subscriber_queues_unless_the_server_is_off(
    open_app_client: OpenAppClient, tmp_path: Path, server_state: str, queued: int
) -> None:
    # No re-install here: the subscriber as startup registered it, with the real clock.
    with open_rig(open_app_client, server_state) as rig:
        owner = admin_id(rig)
        _opted_in(rig, owner)
        track = add_catalog_track(rig, tmp_path / "m", owner)

        post(rig, [listen(track, _now_ms() - 300_000)])

        assert len(outbox(rig)) == queued
        assert hook_failures(rig) == []


def test_listens_keep_queuing_after_a_run_time_stop(
    open_app_client: OpenAppClient, tmp_path: Path
) -> None:
    with outbox_rig(open_app_client) as rig:
        owner = admin_id(rig)
        _opted_in(rig, owner)
        track = add_catalog_track(rig, tmp_path / "m", owner)
        rig.state.stop("a fixed test cause")

        post(rig, [listen(track, rig.wall.ms - 300_000)])

        assert len(outbox(rig)) == 1


def test_an_off_server_after_a_running_one_has_no_subscriber_left(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # The same data directory restarted with Last.fm switched off: the running
    # app's row is still there; the off app adds none for the still opted-in user.
    with open_rig(open_app_client, "running") as rig:
        owner = admin_id(rig)
        _opted_in(rig, owner)
        track = add_catalog_track(rig, tmp_path / "m", owner)
        post(rig, [listen(track, _now_ms() - 300_000)])
        [first] = outbox(rig)  # control: it was registered
    clean_env(monkeypatch)  # the running app's LASTFM_* variables would otherwise stay set
    with open_rig(open_app_client, "off") as rig:
        assert rig.state.service.value == "off"
        assert rig.db.get_lastfm_connection(owner_id=owner)["opted_in"] is True

        post(rig, [listen(track, _now_ms() - 200_000)])

        assert outbox(rig) == [first]
        assert hook_failures(rig) == []


# ── opted in and not needing a reconnect ─────────────────────────────────────


@pytest.mark.parametrize(
    "setup", ["never_connected", "awaiting_authorization", "not_opted_in", "needs_reconnect"]
)
def test_only_an_opted_in_owner_without_needs_reconnect_gets_rows(
    rig: SenderRig, tmp_path: Path, setup: str
) -> None:
    owner = rig.db.owner_id
    if setup == "awaiting_authorization":
        seed_token(rig, owner)
    elif setup == "not_opted_in":
        seed_connection(rig, owner)
    elif setup == "needs_reconnect":
        seed_connection(rig, owner, opted_in=True, needs_reconnect=True)
    track = add_catalog_track(rig, tmp_path / "m", owner)
    bea = add_test_user(rig.db, "bea")  # control: an opted-in user in the same server
    _opted_in(rig, bea, account="beta")
    beas_track = add_catalog_track(rig, tmp_path / "b", bea)
    mine = listen(track, rig.wall.ms - 300_000)
    beas = listen(beas_track, rig.wall.ms - 300_000)

    insert_listens(rig, [mine], owner=owner)
    insert_listens(rig, [beas], owner=bea)

    assert [(row["event_uuid"], row["owner_id"]) for row in outbox(rig)] == [
        (beas["event_uuid"], bea)
    ]
    assert {mine["event_uuid"], beas["event_uuid"]} <= history_uuids(rig)


def test_listens_stored_before_opt_in_are_never_backfilled(
    open_app_client: OpenAppClient, tmp_path: Path
) -> None:
    with outbox_rig(open_app_client) as rig:
        owner = admin_id(rig)
        connection_id = seed_connection(rig, owner)
        track = add_catalog_track(rig, tmp_path / "m", owner)
        before = listen(track, rig.wall.ms - 600_000)
        post(rig, [before])
        assert (
            rig.client.post(f"{BASE}/enable", json={"connection_id": connection_id}).status_code
            == 200
        )
        after = listen(track, rig.wall.ms - 300_000)

        post(rig, [before, after])  # the earlier one is now a replayed duplicate

        assert [row["event_uuid"] for row in outbox(rig)] == [after["event_uuid"]]


# ── plays of tracks only ─────────────────────────────────────────────────────


@pytest.mark.parametrize(
    ("kind", "entity_type"), [("skip", "track"), ("play", "album"), ("Play", "track")]
)
def test_only_track_plays_are_queued(
    rig: SenderRig, tmp_path: Path, kind: str, entity_type: str
) -> None:
    owner = rig.db.owner_id
    _opted_in(rig, owner)
    track = add_catalog_track(rig, tmp_path / "m", owner)
    other = listen(track, rig.wall.ms - 300_000, kind=kind, entity_type=entity_type)
    play = listen(track, rig.wall.ms - 200_000)

    insert_listens(rig, [other, play], owner=owner)

    assert [row["event_uuid"] for row in outbox(rig)] == [play["event_uuid"]]
    assert {other["event_uuid"], play["event_uuid"]} <= history_uuids(rig)


# ── the track is in the owner's catalog ──────────────────────────────────────


def test_a_track_that_is_not_in_the_owners_catalog_is_not_queued(
    rig: SenderRig, tmp_path: Path
) -> None:
    owner = rig.db.owner_id
    _opted_in(rig, owner)
    mine = add_catalog_track(rig, tmp_path / "m", owner)
    bea = add_test_user(rig.db, "bea")
    beas_track = add_catalog_track(rig, tmp_path / "b", bea)
    pending = add_catalog_track(rig, tmp_path / "p", owner)
    mark_pending_deletion(rig.db.context.database_path, pending)
    events = {
        "unknown": listen("a1000000-0000-4000-8000-0000000000aa", rig.wall.ms - 500_000),
        "foreign": listen(beas_track, rig.wall.ms - 400_000),
        "pending_deletion": listen(pending, rig.wall.ms - 300_000),
        "control": listen(mine, rig.wall.ms - 200_000),
    }

    insert_listens(rig, list(events.values()), owner=owner)

    assert [row["event_uuid"] for row in outbox(rig)] == [events["control"]["event_uuid"]]
    assert {e["event_uuid"] for e in events.values()} <= history_uuids(rig)
    assert hook_failures(rig) == []


def test_a_deleted_track_is_not_queued(rig: SenderRig, tmp_path: Path) -> None:
    owner = rig.db.owner_id
    _opted_in(rig, owner)
    gone = add_catalog_track(rig, tmp_path / "g", owner)
    kept = add_catalog_track(rig, tmp_path / "k", owner)
    assert delete_track(rig.db, gone, owner_id=owner)
    events = [listen(gone, rig.wall.ms - 300_000), listen(kept, rig.wall.ms - 200_000)]

    insert_listens(rig, events, owner=owner)

    assert [row["event_uuid"] for row in outbox(rig)] == [events[1]["event_uuid"]]


# ── one transaction with the history insert ──────────────────────────────────


def test_a_history_failure_after_the_outbox_write_rolls_both_back(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    with outbox_rig(open_app_client) as rig:
        owner = admin_id(rig)
        _opted_in(rig, owner)
        track = add_catalog_track(rig, tmp_path / "m", owner)
        seen_inside = []
        real = history_hooks.on_history_events_inserted

        def then_fail(conn: sqlite3.Connection, new_events: list[dict[str, Any]]) -> NoReturn:
            real(conn, new_events)
            seen_inside.append(conn.execute("SELECT count(*) FROM scrobble_outbox").fetchone()[0])
            raise sqlite3.OperationalError("the history insert fails after the hooks ran")

        monkeypatch.setattr(history_hooks, "on_history_events_inserted", then_fail)
        event = listen(track, rig.wall.ms - 300_000)

        with pytest.raises(
            sqlite3.OperationalError, match="the history insert fails after the hooks ran"
        ):
            rig.client.post("/history", json={"events": [event]})

        assert seen_inside == [1], "the outbox row was written inside the history transaction"
        assert outbox(rig) == []
        assert event["event_uuid"] not in history_uuids(rig)


def test_a_replayed_duplicate_creates_nothing(rig: SenderRig, tmp_path: Path) -> None:
    owner = rig.db.owner_id
    _opted_in(rig, owner)
    track = add_catalog_track(rig, tmp_path / "m", owner)
    first = listen(track, rig.wall.ms - 300_000)
    insert_listens(rig, [first], owner=owner)
    [row] = outbox(rig)
    rig.wall.ms += 60_000

    insert_listens(rig, [first], owner=owner)
    insert_listens(rig, [first, first], owner=owner)

    assert outbox(rig) == [row]
    assert hook_failures(rig) == []


# ── the process-wide hook never outlives its app ─────────────────────────────


def test_r1_a_failed_startup_leaves_no_subscriber_registered(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch
) -> None:
    from fastapi.testclient import TestClient

    from app.services.lastfm_outbox import HOOK_NAME
    from tests.lastfm_secrets import valid_env

    main = configure_app(env=valid_env())

    def boom() -> NoReturn:
        raise RuntimeError("startup fails after the Last.fm state was built")

    monkeypatch.setattr(main, "_startup_locked", boom)
    with pytest.raises(RuntimeError), TestClient(main.app):
        pass

    assert HOOK_NAME not in history_hooks._hooks


def test_r1_a_failing_client_close_at_shutdown_still_removes_the_subscriber(
    open_app_client: OpenAppClient,
) -> None:
    from app.services.lastfm_outbox import HOOK_NAME

    def boom() -> NoReturn:
        raise RuntimeError("closing the Last.fm client fails")

    with pytest.raises(RuntimeError), open_rig(open_app_client) as rig:
        assert HOOK_NAME in history_hooks._hooks  # control
        must(rig.accounts.client).close = boom

    assert HOOK_NAME not in history_hooks._hooks

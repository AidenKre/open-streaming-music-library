"""The sender never loses an answered outcome and never resends rows whose
answer it knows; a row the client refuses locally is settled ``failed``
instead of blocking the queue; a row that turned 14 days old while the sender
waited is not sent.

A write that cannot get SQLite's write lock (another writer holding it longer
than the busy timeout) is modelled by making the database method raise the
error SQLite raises then, so nothing waits in real time."""

import logging

import pytest

from app.services.lastfm_sender import MAX_AGE_S
from tests.lastfm_fake import failed, ok_scrobbles, scrobble_result
from tests.lastfm_sender_rig import (
    NOW_S,
    WALL_MS,
    SenderRig,
    connect_user,
    execute,
    queue_row,
    row,
    sent,
)
from tests.rows import must
from tests.sqlite_helpers import sqlite_error

T1, T2, T3 = NOW_S - 300, NOW_S - 200, NOW_S - 100


def _lock_held(
    monkeypatch: pytest.MonkeyPatch,
    rig: SenderRig,
    method: str,
    *,
    times: int,
    owner: int | None = None,
) -> dict[str, int]:
    """The next ``times`` calls of ``rig.db.<method>`` (for ``owner`` when given)
    fail as SQLite does when another writer holds the lock; later calls go through."""
    real = getattr(rig.db, method)
    failures = {"left": times}

    def flaky(*args: object, **kwargs: object) -> object:
        if failures["left"] > 0 and (owner is None or kwargs.get("owner_id") == owner):
            failures["left"] -= 1
            raise sqlite_error("database is locked")
        return real(*args, **kwargs)

    monkeypatch.setattr(rig.db, method, flaky)
    return failures


def _status(rig: SenderRig, uuids: list[str]) -> list[tuple[str, str | None]]:
    return [(must(row(rig, u))["status"], must(row(rig, u))["result_code"]) for u in uuids]


# ── an answered outcome is never lost and never resent ──────────────────────


def test_an_accepted_batch_whose_settle_write_fails_is_settled_later_and_never_resent(
    rig: SenderRig, ana: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    uuids = [queue_row(rig, ana, listened_at_s=t) for t in (T1, T2, T3)]
    rig.fake.queue(ok_scrobbles(3, 0, [scrobble_result(t) for t in (T1, T2, T3)]))
    _lock_held(monkeypatch, rig, "settle_lastfm_rows", times=1)

    rig.sender.run_pass()
    assert _status(rig, uuids) == [("pending", None)] * 3  # the write did not land

    rig.wall.advance_s(30)
    rig.sender.run_pass()

    assert len(rig.fake.requests) == 1
    assert _status(rig, uuids) == [("sent", None)] * 3
    assert {must(row(rig, u))["done_at"] for u in uuids} == {WALL_MS}  # the time of the answer


def test_while_the_write_keeps_failing_that_user_is_not_served_again(
    rig: SenderRig, ana: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    uuids = [queue_row(rig, ana, listened_at_s=t) for t in (T1, T2)]
    rig.fake.queue(ok_scrobbles(2, 1, [scrobble_result(T1), scrobble_result(T2, 1)]))
    _lock_held(monkeypatch, rig, "settle_lastfm_rows", times=3)

    for _ in range(3):
        rig.sender.run_pass()
    assert len(rig.fake.requests) == 1
    assert _status(rig, uuids) == [("pending", None)] * 2

    rig.sender.run_pass()

    assert len(rig.fake.requests) == 1
    assert _status(rig, uuids) == [("sent", None), ("ignored", "1")]


def test_a_rejected_batch_whose_alone_marks_fail_is_never_resent_as_a_batch(
    rig: SenderRig, ana: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    uuids = [queue_row(rig, ana, listened_at_s=t) for t in (T1, T2, T3)]
    rig.fake.queue(failed(13))
    _lock_held(monkeypatch, rig, "mark_lastfm_alone", times=1)

    rig.sender.run_pass()
    rig.fake.queue(ok_scrobbles(1, 0, [scrobble_result(T1)]))
    rig.sender.run_pass()

    assert [s.timestamps for s in sent(rig)] == [[T1, T2, T3], [T1]]
    assert [must(row(rig, u))["alone"] for u in uuids] == [1, 1, 1]
    assert _status(rig, uuids) == [("sent", None), ("pending", None), ("pending", None)]


def test_a_row_rejected_alone_whose_write_fails_is_failed_later_and_never_resent(
    rig: SenderRig, ana: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    alone = queue_row(rig, ana, listened_at_s=T1, alone=True)
    rig.fake.queue(failed(13))
    _lock_held(monkeypatch, rig, "settle_lastfm_rows", times=1)

    rig.sender.run_pass()
    rig.sender.run_pass()

    assert len(rig.fake.requests) == 1
    assert _status(rig, [alone]) == [("failed", "13")]


def test_other_users_are_still_served_while_one_users_outcome_waits(
    rig: SenderRig, ana: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    ben = connect_user(rig, "ben")
    ana_row = queue_row(rig, ana, listened_at_s=T1)
    queue_row(rig, ben, listened_at_s=T1)
    rig.fake.queue(
        ok_scrobbles(1, 0, [scrobble_result(T1)]), ok_scrobbles(1, 0, [scrobble_result(T1)])
    )
    lock = _lock_held(monkeypatch, rig, "settle_lastfm_rows", times=99, owner=ana)

    rig.sender.run_pass()
    later = queue_row(rig, ben, listened_at_s=T2)
    rig.fake.queue(ok_scrobbles(1, 0, [scrobble_result(T2)]))
    rig.sender.run_pass()

    assert len(rig.fake.requests) == 3
    assert sent(rig)[2].timestamps == [T2]
    assert _status(rig, [later]) == [("sent", None)]
    assert _status(rig, [ana_row]) == [("pending", None)]

    lock["left"] = 0
    rig.sender.run_pass()

    assert len(rig.fake.requests) == 3
    assert _status(rig, [ana_row]) == [("sent", None)]


# ── a row the client refuses locally is failed, the rest is sent ────────────


def test_a_row_the_client_refuses_is_failed_and_the_rest_of_the_batch_is_sent(
    rig: SenderRig, ana: int
) -> None:
    first = queue_row(rig, ana, listened_at_s=T1)
    refused = queue_row(rig, ana, listened_at_s=T2, extra={"mbid": "not-a-scrobble-field"})
    last = queue_row(rig, ana, listened_at_s=T3)
    rig.fake.queue(ok_scrobbles(2, 0, [scrobble_result(T1), scrobble_result(T3)]))

    rig.sender.run_pass()

    assert [s.timestamps for s in sent(rig)] == [[T1, T3]]
    assert _status(rig, [first, refused, last]) == [
        ("sent", None),
        ("failed", "invalid_row"),
        ("sent", None),
    ]
    assert must(row(rig, refused))["done_at"] == WALL_MS


def test_a_row_that_is_not_valid_text_is_failed_and_does_not_block_the_queue(
    rig: SenderRig, ana: int
) -> None:
    refused = "a0000000-0000-4000-8000-000000000001"
    execute(
        rig,
        "INSERT INTO scrobble_outbox (event_uuid, owner_id, payload, listened_at_s, created_at)"
        " VALUES (?, ?, ?, ?, ?)",
        (
            refused,
            ana,
            f'{{"artist": "A", "track": "\\ud800", "timestamp": {T1}}}',
            T1,
            WALL_MS - 61_000,
        ),
    )
    good = queue_row(rig, ana, listened_at_s=T2)
    rig.fake.queue(ok_scrobbles(1, 0, [scrobble_result(T2)]))

    rig.sender.run_pass()

    assert [s.timestamps for s in sent(rig)] == [[T2]]
    assert _status(rig, [refused, good]) == [("failed", "invalid_row"), ("sent", None)]


def test_a_refused_row_alone_sends_nothing_and_is_not_a_rejection(rig: SenderRig, ana: int) -> None:
    refused = queue_row(rig, ana, listened_at_s=T1, alone=True, extra={"mbid": "x"})

    rig.sender.run_pass()

    assert rig.fake.requests == []
    assert _status(rig, [refused]) == [("failed", "invalid_row")]
    assert rig.state.is_running
    assert rig.sender.run_pass() is False


# ── the 14-day limit holds when the request goes out ────────────────────────


def test_a_row_that_turns_14_days_old_while_the_sender_waits_is_not_sent(
    rig: SenderRig, ana: int
) -> None:
    aging = queue_row(rig, ana, listened_at_s=NOW_S - MAX_AGE_S + 100)
    young = queue_row(rig, ana, listened_at_s=T1)
    rig.gate_clock.on_wait.append(lambda _timeout: rig.wall.advance_s(200))
    rig.fake.queue(ok_scrobbles(1, 0, [scrobble_result(T1)]))

    rig.sender.run_pass()

    assert [s.timestamps for s in sent(rig)] == [[T1]]
    assert _status(rig, [young]) == [("sent", None)]
    rig.gate_clock.on_wait.clear()
    rig.sender.run_pass()
    assert _status(rig, [aging]) == [("dropped", "too_old")]


def test_a_row_sent_alone_that_turns_14_days_old_while_the_sender_waits_is_not_sent(
    rig: SenderRig, ana: int
) -> None:
    aging = queue_row(rig, ana, listened_at_s=NOW_S - MAX_AGE_S + 100, alone=True)
    rig.gate_clock.on_wait.append(lambda _timeout: rig.wall.advance_s(200))

    rig.sender.run_pass()

    assert rig.fake.requests == []
    rig.gate_clock.on_wait.clear()
    rig.sender.run_pass()
    assert _status(rig, [aging]) == [("dropped", "too_old")]
    assert rig.fake.requests == []


def test_a_refused_listen_whose_write_fails_does_not_stop_the_send_beside_it(
    rig: SenderRig, ana: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    """In one pass a row is refused (its write fails) and the next row is sent
    and recorded; the refused outcome is written on the next pass, and nothing
    is sent twice."""
    refused = queue_row(rig, ana, listened_at_s=T1, extra={"mbid": "x"})
    good = queue_row(rig, ana, listened_at_s=T2)
    rig.fake.queue(ok_scrobbles(1, 0, [scrobble_result(T2)]))
    failures = _lock_held(monkeypatch, rig, "settle_lastfm_rows", times=1)

    rig.sender.run_pass()

    assert failures["left"] == 0
    assert [s.timestamps for s in sent(rig)] == [[T2]]
    assert _status(rig, [refused, good]) == [("pending", None), ("sent", None)]
    rig.sender.run_pass()
    assert _status(rig, [refused, good]) == [("failed", "invalid_row"), ("sent", None)]
    assert len(rig.fake.requests) == 1


def test_a_kept_outcome_is_written_when_the_sender_stops(
    rig: SenderRig, ana: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A clean stop (shutdown, restart) right after a failed settle write
    must not leave the accepted rows pending for the next process to
    resend."""
    uuids = [queue_row(rig, ana, listened_at_s=t) for t in (T1, T2)]
    rig.fake.queue(ok_scrobbles(2, 0, [scrobble_result(T1), scrobble_result(T2)]))
    _lock_held(monkeypatch, rig, "settle_lastfm_rows", times=1)
    rig.sender.run_pass()
    assert _status(rig, uuids) == [("pending", None)] * 2

    rig.sender.request_stop()  # stopped before its loop runs a single pass
    rig.sender.start()
    try:
        assert rig.sender.join(timeout=10)
    finally:
        rig.sender.stop(
            timeout=10
        )  # a failed assertion must not leave the thread on a closed client

    assert _status(rig, uuids) == [("sent", None)] * 2
    assert len(rig.fake.requests) == 1
    rig.new_sender().run_pass()  # the next process finds nothing to resend
    assert len(rig.fake.requests) == 1


def test_an_answer_still_unrecorded_at_stop_is_logged_once_as_an_error(
    rig: SenderRig, ana: int, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """When the stop-time replay cannot record a known answer either, the rows stay
    pending and the next process may send them again. That is accepted; it is said
    once at ERROR, with no user text."""
    caplog.set_level(logging.DEBUG)
    uuids = [
        queue_row(rig, ana, listened_at_s=t, artist="Secret Artist", track="Secret Track")
        for t in (T1, T2)
    ]
    rig.fake.queue(ok_scrobbles(2, 0, [scrobble_result(T1), scrobble_result(T2)]))
    _lock_held(monkeypatch, rig, "settle_lastfm_rows", times=2)  # the pass, then the stop replay
    rig.sender.run_pass()

    rig.sender.request_stop()
    rig.sender.start()
    try:
        assert rig.sender.join(timeout=10)
    finally:
        rig.sender.stop(
            timeout=10
        )  # a failed assertion must not leave the thread on a closed client

    assert _status(rig, uuids) == [("pending", None)] * 2
    errors = [r for r in caplog.records if r.levelno >= logging.ERROR]
    assert [r.name for r in errors] == ["uvicorn.error"]
    assert "may be sent to Last.fm again" in errors[0].getMessage()
    assert "Secret" not in caplog.text
    assert all(r.exc_info is None for r in caplog.records)


def test_a_stop_with_every_answer_recorded_logs_no_error(
    rig: SenderRig, ana: int, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    caplog.set_level(logging.DEBUG)
    uuids = [queue_row(rig, ana, listened_at_s=T1)]
    rig.fake.queue(ok_scrobbles(1, 0, [scrobble_result(T1)]))
    _lock_held(monkeypatch, rig, "settle_lastfm_rows", times=1)
    rig.sender.run_pass()

    rig.sender.request_stop()
    rig.sender.start()
    try:
        assert rig.sender.join(timeout=10)
    finally:
        rig.sender.stop(
            timeout=10
        )  # a failed assertion must not leave the thread on a closed client

    assert _status(rig, uuids) == [("sent", None)]
    assert [r for r in caplog.records if r.levelno >= logging.ERROR] == []


def test_a_held_answer_is_not_relabelled_too_old_by_the_prune(
    rig: SenderRig, ana: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A row Last.fm accepted in the last seconds before its 14-day mark, whose
    answer could not be written, keeps that answer: the prune leaves out the
    owner whose answer is held, so the retry still finds the row pending; other
    users' old rows are still pruned."""
    t_edge = NOW_S - MAX_AGE_S + 5
    uuids = [queue_row(rig, ana, listened_at_s=t_edge)]
    bea = connect_user(rig, "bea", opted_in=False)  # never served: only the prune touches her row
    stale = queue_row(rig, bea, listened_at_s=t_edge)
    rig.fake.queue(ok_scrobbles(1, 0, [scrobble_result(t_edge)]))
    _lock_held(monkeypatch, rig, "settle_lastfm_rows", times=2)  # the answer, then the first retry
    rig.sender.run_pass()
    rig.wall.advance_s(60)  # the row is now more than 14 days old, and the prune is due again

    rig.sender.run_pass()  # the retry fails again
    assert _status(rig, [stale]) == [("dropped", "too_old")]  # other users' rows are still pruned
    rig.sender.run_pass()  # the retry lands

    assert _status(rig, uuids) == [("sent", None)]
    assert len(rig.fake.requests) == 1

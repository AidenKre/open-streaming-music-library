"""Terminal rows are kept 30 days and then deleted; pending rows whose listen
is more than 14 days old are dropped as ``too_old``. Server-wide, every pass,
before anything is sent."""

from collections.abc import Iterable

import pytest

from tests.lastfm_fake import ok_scrobbles, scrobble_result
from tests.lastfm_sender_rig import (
    DAY_MS,
    DAY_S,
    NOW_S,
    WALL_MS,
    SenderRig,
    connect_user,
    queue_row,
    row,
    sent,
)
from tests.rows import must


@pytest.mark.parametrize(
    "status,code", [("sent", None), ("ignored", "1"), ("failed", "13"), ("dropped", "no_answer")]
)
def test_a_terminal_row_is_kept_30_days_then_deleted(
    rig: SenderRig, status: str, code: str | None
) -> None:
    ana = connect_user(rig, "ana")
    kept = queue_row(rig, ana, status=status, code=code, done_at=WALL_MS - 30 * DAY_MS)
    gone = queue_row(rig, ana, status=status, code=code, done_at=WALL_MS - 30 * DAY_MS - 1)

    rig.sender.run_pass()

    assert row(rig, kept) is not None
    assert row(rig, gone) is None


def test_a_pending_row_is_never_deleted_by_the_30_day_rule(rig: SenderRig) -> None:
    ana = connect_user(rig, "ana", opted_in=False)
    pending = queue_row(
        rig, ana, listened_at_s=NOW_S - 13 * DAY_S, created_at=WALL_MS - 40 * DAY_MS
    )

    rig.sender.run_pass()

    assert must(row(rig, pending))["status"] == "pending"


def test_a_listen_more_than_14_days_old_is_dropped_too_old_and_not_sent(rig: SenderRig) -> None:
    ana = connect_user(rig, "ana")
    old = queue_row(rig, ana, listened_at_s=NOW_S - 14 * DAY_S - 1)
    edge = queue_row(rig, ana, listened_at_s=NOW_S - 14 * DAY_S)
    rig.fake.queue(ok_scrobbles(1, 0, [scrobble_result(NOW_S - 14 * DAY_S)]))

    rig.sender.run_pass()

    stored = must(row(rig, old))
    assert (stored["status"], stored["result_code"], stored["done_at"]) == (
        "dropped",
        "too_old",
        WALL_MS,
    )
    assert [s.timestamps for s in sent(rig)] == [[NOW_S - 14 * DAY_S]]
    assert must(row(rig, edge))["status"] == "sent"


def test_the_retention_rules_cover_every_user_whether_served_or_not(rig: SenderRig) -> None:
    ana = connect_user(rig, "ana", needs_reconnect=True)
    ben = connect_user(rig, "ben", opted_in=False)
    old_ana = queue_row(rig, ana, listened_at_s=NOW_S - 20 * DAY_S)
    old_ben = queue_row(rig, ben, listened_at_s=NOW_S - 20 * DAY_S)
    done_ben = queue_row(rig, ben, status="sent", done_at=WALL_MS - 31 * DAY_MS)

    rig.sender.run_pass()

    assert must(row(rig, old_ana))["status"] == must(row(rig, old_ben))["status"] == "dropped"
    assert row(rig, done_ben) is None
    assert rig.fake.requests == []


def test_retention_runs_while_the_server_is_stopped(rig: SenderRig) -> None:
    ana = connect_user(rig, "ana")
    old = queue_row(rig, ana, listened_at_s=NOW_S - 15 * DAY_S)
    done = queue_row(rig, ana, status="sent", done_at=WALL_MS - 31 * DAY_MS)
    rig.state.stop("test")

    rig.sender.run_pass()

    assert must(row(rig, old))["status"] == "dropped"
    assert row(rig, done) is None


def test_a_too_old_row_is_itself_deleted_30_days_after_it_was_dropped(rig: SenderRig) -> None:
    ana = connect_user(rig, "ana", opted_in=False)
    old = queue_row(rig, ana, listened_at_s=NOW_S - 15 * DAY_S)
    rig.sender.run_pass()
    assert must(row(rig, old))["status"] == "dropped"

    rig.wall.advance_s(30 * DAY_S)
    rig.sender.run_pass()
    assert row(rig, old) is not None

    rig.wall.advance_s(60)  # one second past the edge, and the prune is due again
    rig.sender.run_pass()
    assert row(rig, old) is None


def test_the_30_day_edge_is_pinned_to_the_second(rig: SenderRig) -> None:
    """Pruning runs at most once a minute, so the clock is moved past that gate
    first; then a row one second inside the 30 days stays and a row one second
    outside goes, in the same pass."""
    ana = connect_user(rig, "ana", opted_in=False)
    rig.sender.run_pass()  # the first pass prunes
    rig.wall.advance_s(60)  # the next pass is due
    inside = queue_row(
        rig, ana, status="dropped", code="too_old", done_at=rig.wall.ms - 30 * DAY_MS + 1000
    )
    outside = queue_row(
        rig, ana, status="dropped", code="too_old", done_at=rig.wall.ms - 30 * DAY_MS - 1000
    )

    rig.sender.run_pass()

    assert row(rig, inside) is not None
    assert row(rig, outside) is None


def _count_prunes(rig: SenderRig, monkeypatch: pytest.MonkeyPatch) -> list[object]:
    calls: list[object] = []
    real = rig.db.prune_lastfm_outbox

    def spy(
        now: int, *, keep_done_ms: int, max_age_s: int, skip_owners: Iterable[int] = ()
    ) -> None:
        calls.append(now)
        return real(now, keep_done_ms=keep_done_ms, max_age_s=max_age_s, skip_owners=skip_owners)

    monkeypatch.setattr(rig.db, "prune_lastfm_outbox", spy)
    return calls


def test_the_outbox_is_pruned_on_the_first_pass_and_then_at_most_once_a_minute(
    rig: SenderRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls = _count_prunes(rig, monkeypatch)

    rig.sender.run_pass()
    assert len(calls) == 1  # the first pass after start prunes
    rig.wall.advance_s(5)
    rig.sender.run_pass()
    rig.wall.advance_s(5)
    rig.sender.run_pass()
    assert len(calls) == 1

    rig.wall.advance_s(50)  # 60 s after the first
    rig.sender.run_pass()
    assert len(calls) == 2


def test_a_wall_clock_set_back_does_not_stop_the_pruning(
    rig: SenderRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls = _count_prunes(rig, monkeypatch)
    rig.sender.run_pass()

    rig.wall.advance_s(-DAY_S)
    rig.sender.run_pass()

    assert len(calls) == 2

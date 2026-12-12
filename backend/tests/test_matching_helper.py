"""The matching helper process: started with the server, stopped with it.

Every helper of this file builds its child through the real ``_build_child`` from
the scripted stand-in of ``tests/fake_matching_pool.py``: no child process is
started, every wait reads the test's clock, and a call's arguments, answer and
exception cross the boundary through ``pickle`` as between two processes."""

import logging
import multiprocessing
import os
import threading
import types
from collections.abc import Callable, Iterator, Sequence
from pathlib import Path
from typing import NoReturn, NotRequired, Protocol, TypedDict, Unpack

import pytest

import app.services.matching_helper as helper_module
from app.services import duplicate_detection
from app.services.audio_identity import FingerprintIdentity
from app.services.duplicate_detection import (
    DuplicateMatch,
    MatcherParams,
    StagedRef,
    TrackRef,
    _close_helper_connection,
    fingerprint_matches,
)
from app.services.matching_helper import (
    _DEATH_CHECK_S,
    _REAP_WAIT_S,
    MATCH_PAUSE_FIRST_S,
    MatchingHelper,
    MatchingUnavailable,
)
from app.services.work_pool import MatcherToken
from tests.conftest import OpenAppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.fake_matching_pool import (
    GATE_WAIT_S,
    STARTING_NICENESS,
    AnswerAt,
    FakeCall,
    FakeChild,
    FakeMatchingPoolFactory,
    Gate,
    NoAnswer,
)
from tests.fingerprint_fixtures import BASE, EXPLICIT, fp_track, noisy, random_print
from tests.manual_clock import ManualClock
from tests.matching_helper_stand_in import MatchingHelperStandIn
from tests.rows import must
from tests.test_duplicate_finder_fingerprint import subject, waiting_print


@pytest.fixture(autouse=True)
def pools(monkeypatch: pytest.MonkeyPatch) -> Iterator[FakeMatchingPoolFactory]:
    factory = FakeMatchingPoolFactory(ManualClock()).install(monkeypatch, helper_module)
    try:
        yield factory
    finally:
        factory.release_gates()
        # A finder run in this thread as the child keeps its one connection
        # open, as the child would.
        _close_helper_connection()


class _HelperOptions(TypedDict):
    database_path: str
    token: MatcherToken
    timeout_s: NotRequired[float]


class _StartHelper(Protocol):
    def __call__(self, **kwargs: Unpack[_HelperOptions]) -> MatchingHelper: ...


class _MatchOptions(TypedDict, total=False):
    subject_print: FingerprintIdentity
    params: MatcherParams
    exclude: frozenset[str]
    staged: str | None
    include_waiting: bool


def _child(pools: FakeMatchingPoolFactory, pid: int) -> FakeChild:
    """The fake child with process id ``pid``."""
    [child] = [child for child in pools.children() if child.pid == pid]
    return child


def _answers_its_owner(
    database_path: str,
    owner_id: int,
    subject_print: FingerprintIdentity,
    params: MatcherParams,
    exclude: frozenset[str],
    staged: str | None,
    **_: object,
) -> list[int]:
    """Runs in the child in place of the finder: answers with the owner it was
    asked for; how long it takes is what the test scripts."""
    return [owner_id]


def _owner_of(call: FakeCall) -> int | None:
    """The owner a request to ``_answers_its_owner`` was sent for; None for a
    ping or any other call."""
    return call.args[1] if call.func is _answers_its_owner else None


def _child_of(helper: MatchingHelper) -> tuple[int, int]:
    """The child's process id and niceness, asked of the helper's child."""
    from app.services import matching_helper

    return (
        must(helper._child)
        .apply_async(matching_helper._ping_child)
        .get(timeout=matching_helper.HELPER_START_TIMEOUT_S)
    )


def _has_child(helper: MatchingHelper) -> bool:
    return helper._child is not None


def test_the_server_starts_the_helper_and_stops_it_with_the_server(
    open_app_client: OpenAppClient, real_matching_helper: None, pools: FakeMatchingPoolFactory
) -> None:
    with open_app_client() as client:
        helper = client.app.state.matching_helper
        assert isinstance(helper, MatchingHelper)
        assert _has_child(helper) is True
        assert len(pools.calls_of(helper_module._ping_child)) == 1
        child_pid, child_nice = _child_of(helper)
        assert child_pid != os.getpid()
        assert child_nice == STARTING_NICENESS + 10
        child = _child(pools, child_pid)
        assert child.exitcode is None
    assert child.exitcode is not None
    assert len(child.kills) == 1 and len(child.joins) == 1
    assert child.joins[0][1] == _REAP_WAIT_S
    assert pools.contexts == ["spawn"]
    assert [pool.initializer for pool in pools.pools] == [helper_module._initialize_child]
    assert child.nice_steps == [10]
    helper.close()
    helper.close()
    assert len(child.kills) == 1 and len(child.joins) == 1


def test_start_returns_true_after_one_ping_and_close_twice_raises_nothing(
    tmp_path: Path, pools: FakeMatchingPoolFactory
) -> None:
    helper = MatchingHelper(database_path=str(tmp_path / "x.db"), token=MatcherToken())
    try:
        assert helper.start() is True
        assert len(pools.calls_of(helper_module._ping_child)) == 1
        pid, _ = _child_of(helper)
    finally:
        helper.close()
    helper.close()
    child = _child(pools, pid)
    assert child.exitcode is not None
    assert len(child.kills) == 1 and len(child.joins) == 1
    assert len(pools.pools) == 1


# --- the stand-in app tests get by default --------------------------------------------------------


def test_an_app_test_gets_the_in_process_stand_in_and_starts_no_child(
    open_app_client: OpenAppClient,
) -> None:
    import multiprocessing

    from tests.matching_helper_stand_in import MatchingHelperStandIn

    with open_app_client() as client:
        helper = client.app.state.matching_helper
        assert isinstance(helper, MatchingHelperStandIn)
        assert helper.started is True
        assert multiprocessing.active_children() == []


def test_the_stand_in_and_the_real_helper_answer_alike_and_both_refuse_a_caller_without_the_token(
    db: OwnedTestDatabase, tmp_path: Path, started_helper: _StartHelper
) -> None:
    from tests.matching_helper_stand_in import MatchingHelperStandIn

    for i in range(3):
        fp_track(db, f"lib{i}", noisy(BASE, i % 4))
    fp_track(db, "unrelated", random_print(5))
    staged = [waiting_print(db, tmp_path, noisy(BASE, bits)) for bits in (0, 2)]
    path = str(db.context.database_path)
    token = MatcherToken()
    real = started_helper(database_path=path, token=token)
    stand_in = MatchingHelperStandIn(database_path=path, token=token)
    assert stand_in.start() is True
    no_match = subject(random_print(9)).fingerprint
    assert isinstance(no_match, FingerprintIdentity)

    for helper in (real, stand_in):
        with pytest.raises(RuntimeError, match="the matcher token is not held"):
            _request(helper, db.owner_id)
    assert token.try_take()
    try:
        answers = [
            (
                _request(helper, db.owner_id, staged=staged[0]),
                _request(helper, db.owner_id, subject_print=no_match, staged=staged[0]),
            )
            for helper in (real, stand_in)
        ]
    finally:
        token.release()
        stand_in.close()

    matches, none = answers[0]
    assert len(matches) == 4
    assert none == []
    assert answers[1] == answers[0]


def test_a_helper_that_cannot_answer_in_time_logs_the_one_warning_and_start_is_false(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    pools: FakeMatchingPoolFactory,
) -> None:
    import app.services.matching_helper as module

    monkeypatch.setattr(module, "HELPER_START_TIMEOUT_S", 0.0)
    pools.respond = lambda call: NoAnswer()
    helper = MatchingHelper(database_path=str(tmp_path / "x.db"), token=MatcherToken())
    try:
        with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
            assert helper.start() is False
    finally:
        helper.close()
    warnings = [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING]
    assert warnings == [
        "the matching helper did not start; possible duplicates are not being matched"
    ]


# --- one request at a time, under the matcher token ----------------------------------------------

# Each slow request takes 0.8 of it on the test's clock, so two requests queued
# in the child at once would run past the second one's time-out.
SMALL_TIMEOUT_S = 1.5


@pytest.fixture
def started_helper(tmp_path: Path) -> Iterator[_StartHelper]:
    def start(**kwargs: Unpack[_HelperOptions]) -> MatchingHelper:
        helper = MatchingHelper(**kwargs)
        assert helper.start() is True
        helpers.append(helper)
        return helper

    helpers: list[MatchingHelper] = []
    yield start
    for helper in helpers:
        helper.close()


def _a_print() -> FingerprintIdentity:
    found = subject().fingerprint
    assert isinstance(found, FingerprintIdentity)
    return found


def _request(
    helper: MatchingHelper | MatchingHelperStandIn,
    owner_id: int = 1,
    **kwargs: Unpack[_MatchOptions],
) -> list[DuplicateMatch]:
    return helper.match(
        owner_id=owner_id,
        subject_print=kwargs.pop("subject_print", _a_print()),
        params=kwargs.pop("params", EXPLICIT),
        exclude=kwargs.pop("exclude", frozenset()),
        staged=kwargs.pop("staged", None),
        include_waiting=kwargs.pop("include_waiting", True),
    )


def test_a_request_without_the_matcher_token_held_raises(
    tmp_path: Path, started_helper: _StartHelper
) -> None:
    helper = started_helper(database_path=str(tmp_path / "x.db"), token=MatcherToken())

    with pytest.raises(RuntimeError, match="the matcher token is not held"):
        _request(helper)


def test_two_senders_holding_the_token_in_turn_both_succeed_without_a_kill(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    pools: FakeMatchingPoolFactory,
) -> None:
    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=SMALL_TIMEOUT_S, token=token
    )
    child_pid, _ = _child_of(helper)
    kills = _child(pools, child_pid).kills
    first_in_child = pools.gate()

    def respond(call: FakeCall) -> Gate | AnswerAt | None:
        if _owner_of(call) is None:
            return None
        answered = AnswerAt(pools.clock.now + 0.8 * SMALL_TIMEOUT_S)
        if _owner_of(call) == 1:
            first_in_child.then = answered
            return first_in_child
        return answered

    pools.respond = respond
    answers, failures, second_found_it_taken = {}, [], []

    def send(owner_id: int) -> None:
        try:
            if owner_id == 2:
                # The first request is in the child, its sender holds the token.
                assert first_in_child.entered.wait(GATE_WAIT_S)
                second_found_it_taken.append(not token.try_take())
                first_in_child.release.set()
                assert token.take(lambda: False)
            else:
                assert token.take(lambda: False)
            try:
                answers[owner_id] = _request(helper, owner_id)
            finally:
                token.release()
        # Reason: a thread's failure is kept for the test thread
        except Exception as e:  # noqa: BLE001
            failures.append(e)

    senders = [threading.Thread(target=send, args=(owner,)) for owner in (1, 2)]
    try:
        for sender in senders:
            sender.start()
    finally:
        for sender in senders:
            sender.join(30)

    assert failures == []
    assert second_found_it_taken == [True]
    assert answers == {1: [1], 2: [2]}
    assert kills == []
    assert _child_of(helper)[0] == child_pid
    first, second = pools.calls_of(_answers_its_owner)
    assert [first.outstanding_at_send, second.outstanding_at_send] == [0, 0]
    assert second.sent_at >= first.sent_at + 0.8 * SMALL_TIMEOUT_S


def test_a_request_through_the_helper_gives_the_matches_of_the_finder_in_this_process(
    db: OwnedTestDatabase, tmp_path: Path, started_helper: _StartHelper
) -> None:
    for i in range(5):
        fp_track(db, f"lib{i}", noisy(BASE, i % 4))
    fp_track(db, "unrelated", random_print(5))
    staged = [waiting_print(db, tmp_path, noisy(BASE, bits)) for bits in (0, 2, 4, 3)]
    path = str(db.context.database_path)
    try:
        expected = fingerprint_matches(
            path, db.owner_id, subject().fingerprint, EXPLICIT, frozenset(), staged[0]
        )
    finally:
        _close_helper_connection()
    token = MatcherToken()
    helper = started_helper(database_path=path, token=token)

    assert token.try_take()
    try:
        found = _request(helper, db.owner_id, staged=staged[0])
    finally:
        token.release()

    assert len(expected) == 8
    assert found == expected


def test_a_request_without_waiting_prints_gives_the_library_matches_only(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    from tests.matching_helper_stand_in import MatchingHelperStandIn

    for i in range(3):
        fp_track(db, f"lib{i}", noisy(BASE, i))
    staged = [waiting_print(db, tmp_path, noisy(BASE, bits)) for bits in (0, 2)]
    path = str(db.context.database_path)
    try:
        expected = fingerprint_matches(
            path, db.owner_id, subject().fingerprint, EXPLICIT, frozenset(), None
        )
    finally:
        _close_helper_connection()
    token = MatcherToken()
    helper = MatchingHelperStandIn(database_path=path, token=token)
    assert helper.start() is True

    assert token.try_take()
    try:
        found = _request(helper, db.owner_id, include_waiting=False)
        with_waiting = _request(helper, db.owner_id, staged=staged[0])
    finally:
        token.release()
        helper.close()

    assert len(expected) == 5
    assert found == [m for m in expected if isinstance(m.subject, TrackRef)]
    assert len(found) == 3
    assert [m.subject for m in with_waiting if isinstance(m.subject, StagedRef)] == [
        StagedRef(staged[1])
    ]


def test_an_upload_check_through_the_helper_still_finds_a_waiting_upload_with_a_close_print(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    from tests.test_upload_report_outside_lock import _checked_in_a_slot, _helper_world
    from tests.upload_validation_fixtures import CheckPool, report_of

    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    waiting = waiting_print(db, root, noisy(random_print(11), 2))
    setup = CheckPool(db, hard_maximum=2)
    helper = MatchingHelper(
        database_path=str(db.context.database_path), token=setup.pool.matcher_token
    )
    assert helper.start() is True
    try:
        worker, staged, _, _ = _helper_world(db, root, setup, helper)
        assert _checked_in_a_slot(worker, setup.pool) == "review_ready"
    finally:
        helper.close()
        setup.close()

    matches = [(m["ref"], m["id"], m["kind"]) for m in must(report_of(db, staged))["matches"]]
    assert ("staged_item", waiting, "fingerprint") in matches


# --- a request past its time-out ------------------------------------------------------------------

SHORT_TIMEOUT_S = 0.5

# The time-out of a request that is meant to be answered by a child built just before it.
ANSWERED_TIMEOUT_S = 10.0


def _rebuilds(pools: FakeMatchingPoolFactory) -> list[int]:
    """The unreaped children found at each build after the first: a rebuild
    that waited for the old child to end finds none."""
    return pools.attempts[1:]


def test_a_request_past_the_time_out_restarts_the_helper_once_and_fails_as_retryable(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    pools: FakeMatchingPoolFactory,
) -> None:
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    pools.respond = lambda call: NoAnswer() if _owner_of(call) == 1 else None
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=SHORT_TIMEOUT_S, token=token
    )
    old_pid, _ = _child_of(helper)
    old = _child(pools, old_pid)
    kills = old.kills

    assert token.try_take()
    try:
        started = pools.clock.now
        with pytest.raises(MatchingUnavailable) as timed_out:
            _request(helper, 1)
        took = pools.clock.now - started
        children_at_build = _rebuilds(pools)
        helper.timeout_s = ANSWERED_TIMEOUT_S
        pools.clock.advance(MATCH_PAUSE_FIRST_S)
        answer = _request(helper, 2)
    finally:
        token.release()

    assert children_at_build == [0]
    assert len(kills) == 1
    assert len(pools.pools) == 2
    assert took < 10
    assert took == pytest.approx(SHORT_TIMEOUT_S)
    assert str(timed_out.value) == "the matching helper did not answer in time"
    assert isinstance(timed_out.value.__cause__, multiprocessing.TimeoutError)
    assert old.exitcode is not None and old.reaped
    assert answer == [2]
    new_pid, _ = _child_of(helper)
    assert new_pid != old_pid
    assert [child.pid for child in pools.running()] == [new_pid]
    assert pools.log == [
        ("build", old_pid),
        ("kill", old_pid),
        ("join", old_pid),
        ("build", new_pid),
    ]


# --- the child killed while a request runs --------------------------------------------------------


def test_a_child_killed_during_a_request_ends_it_as_retryable_and_the_helper_is_rebuilt_once(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    pools: FakeMatchingPoolFactory,
) -> None:
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    running = pools.gate()
    pools.respond = lambda call: running if _owner_of(call) == 1 else None
    token = MatcherToken()
    database_path = str(tmp_path / "x.db")
    helper = started_helper(database_path=database_path, timeout_s=10.0, token=token)
    old_pid, _ = _child_of(helper)
    old = _child(pools, old_pid)
    kills = old.kills
    killed = threading.Event()

    def kill_the_child_once_it_runs() -> None:
        try:
            if running.entered.wait(GATE_WAIT_S):
                old.kill()
                killed.set()
        finally:
            running.release.set()

    killer = threading.Thread(target=kill_the_child_once_it_runs)
    assert token.try_take()
    try:
        killer.start()
        started = pools.clock.now
        with pytest.raises(MatchingUnavailable) as stopped:
            _request(helper, 1)
        took = pools.clock.now - started
        children_at_build = _rebuilds(pools)
        pools.clock.advance(MATCH_PAUSE_FIRST_S)
        answer = _request(helper, 2)
    finally:
        running.release.set()
        token.release()
        killer.join(15)

    assert killed.is_set()
    assert took < helper.timeout_s
    assert str(stopped.value) == "the matching helper stopped"
    assert isinstance(stopped.value.__cause__, helper_module._ChildLost)
    assert children_at_build == [0]
    assert len(kills) == 1
    assert len(pools.pools) == 2
    assert old.reaped
    assert answer == [2]
    new_pid, _ = _child_of(helper)
    assert new_pid != old_pid
    assert [child.pid for child in pools.running()] == [new_pid]


# --- a close or a dead child during a wait --------------------------------------------------------

# Long enough that a wait which did not notice the close or the death runs well
# past the bound of one second.
LONG_WAIT_S = 5.0


def _request_while(
    pools: FakeMatchingPoolFactory,
    helper: MatchingHelper,
    token: MatcherToken,
    gate: Gate,
    act: Callable[[], object],
) -> tuple[float, MatchingUnavailable]:
    """Sends owner 1's request while another thread waits for the gated call to
    reach the child and then acts; returns the clock's time from the act to the
    request's end, and the request's exception."""
    acted_at = []

    def wait_and_act() -> None:
        try:
            if gate.entered.wait(GATE_WAIT_S):
                acted_at.append(pools.clock.now)
                act()
        finally:
            gate.release.set()

    actor = threading.Thread(target=wait_and_act)
    assert token.try_take()
    try:
        actor.start()
        with pytest.raises(MatchingUnavailable) as failed:
            _request(helper, 1)
        ended = pools.clock.now
    finally:
        gate.release.set()
        token.release()
        actor.join(15)
        helper.close()
    assert acted_at, "the other thread never acted"
    return ended - acted_at[0], failed.value


def _ping_gate(pools: FakeMatchingPoolFactory) -> Gate:
    gate = pools.gate()
    pools.respond = lambda call: gate if call.func is helper_module._ping_child else None
    return gate


def test_a_close_during_the_restart_ping_ends_the_request_within_one_second(
    tmp_path: Path, pools: FakeMatchingPoolFactory
) -> None:
    token = MatcherToken()
    helper = MatchingHelper(database_path=str(tmp_path / "x.db"), token=token)

    took, failed = _request_while(pools, helper, token, _ping_gate(pools), helper.close)

    assert took < 1.0
    assert pools.running() == []
    assert str(failed) == "the matching helper is not running"
    [child] = pools.children()
    assert len(child.joins) == 1


def test_a_close_during_a_request_ends_it_within_one_second(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    pools: FakeMatchingPoolFactory,
) -> None:
    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    running = pools.gate()
    pools.respond = lambda call: running if _owner_of(call) == 1 else None
    token = MatcherToken()
    database_path = str(tmp_path / "x.db")
    helper = started_helper(database_path=database_path, timeout_s=LONG_WAIT_S, token=token)

    took, failed = _request_while(pools, helper, token, running, helper.close)

    assert took < 1.0
    assert pools.running() == []
    assert str(failed) == "the matching helper is not running"
    assert isinstance(failed.__cause__, helper_module._ChildLost)
    [child] = pools.children()
    assert len(child.kills) == 1 and len(child.joins) == 1


def test_a_child_killed_during_the_restart_ping_ends_the_request_within_one_second(
    tmp_path: Path, pools: FakeMatchingPoolFactory
) -> None:
    token = MatcherToken()
    helper = MatchingHelper(database_path=str(tmp_path / "x.db"), token=token)

    def kill_the_newest_child() -> None:
        pools.children()[-1].kill()

    took, failed = _request_while(pools, helper, token, _ping_gate(pools), kill_the_newest_child)

    assert took < 1.0
    assert pools.running() == []
    assert str(failed) == "the matching helper is not running"
    # A ping that was not answered ends in one kill and one join with a bound.
    [child] = pools.children()
    assert len(child.kills) == 1
    assert [bound for _, bound in child.joins] == [_REAP_WAIT_S]


# --- a request while the helper is down or being rebuilt ------------------------------------------


DOWN_HELPER_TIMEOUT_S = 5.0

# The ping answers once this much of the time-out has passed since the request
# began: a ping and a request each given a time-out of their own would then end
# after 1.5 of it, past the bound of 1.2.
LATE_PING_FRACTION = 0.5

# The clock time a build of the pool takes (the start of the child), inside the
# request's time-out.
BUILD_S = 0.25


def test_with_the_helper_down_a_late_ping_and_a_hung_request_end_within_the_time_out(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, pools: FakeMatchingPoolFactory
) -> None:
    import app.services.matching_helper as module
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(module, "HELPER_START_TIMEOUT_S", LONG_WAIT_S * 2)
    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    pools.build_cost_s = BUILD_S
    token = MatcherToken()
    database_path = str(tmp_path / "x.db")
    helper = MatchingHelper(
        database_path=database_path, timeout_s=DOWN_HELPER_TIMEOUT_S, token=token
    )
    assert _has_child(helper) is False
    request_began = pools.clock.now
    late = AnswerAt(request_began + LATE_PING_FRACTION * DOWN_HELPER_TIMEOUT_S)
    pools.respond = lambda call: late if call.func is module._ping_child else NoAnswer()

    assert token.try_take()
    try:
        with pytest.raises(MatchingUnavailable):
            _request(helper, 1)
        took = pools.clock.now - request_began
    finally:
        token.release()
        helper.close()

    [ping] = pools.calls_of(module._ping_child)
    [request] = pools.calls_of(_answers_its_owner)
    assert ping.sent_at == pytest.approx(request_began + BUILD_S)
    assert request.sent_at - request_began >= LATE_PING_FRACTION * DOWN_HELPER_TIMEOUT_S
    # The request gets only what the start left of the time-out.
    assert request.sent_at + request.waited == pytest.approx(request_began + DOWN_HELPER_TIMEOUT_S)
    assert took <= 1.2 * DOWN_HELPER_TIMEOUT_S
    assert pools.running() == []


def test_with_the_helper_down_a_ping_that_never_answers_waits_the_requests_time_out_not_the_starts(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, pools: FakeMatchingPoolFactory
) -> None:
    import app.services.matching_helper as module
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(module, "HELPER_START_TIMEOUT_S", LONG_WAIT_S * 2)
    pools.build_cost_s = BUILD_S
    pools.respond = lambda call: NoAnswer()
    token = MatcherToken()
    helper = MatchingHelper(
        database_path=str(tmp_path / "x.db"), timeout_s=DOWN_HELPER_TIMEOUT_S, token=token
    )
    request_began = pools.clock.now

    assert token.try_take()
    try:
        with pytest.raises(MatchingUnavailable) as failed:
            _request(helper, 1)
        took = pools.clock.now - request_began
    finally:
        token.release()
        helper.close()

    [ping] = pools.calls_of(module._ping_child)
    # The start's own time-out is twice the request's: the ping gets at most
    # the request's.
    assert ping.waited <= DOWN_HELPER_TIMEOUT_S
    assert took <= 1.2 * DOWN_HELPER_TIMEOUT_S
    assert str(failed.value) == "the matching helper is not running"
    assert pools.running() == []


class _Refused(OSError):
    pass


def test_a_refused_rebuild_fails_the_request_and_one_start_is_tried_per_pause(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    pools: FakeMatchingPoolFactory,
) -> None:
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    pools.respond = lambda call: NoAnswer() if _owner_of(call) == 1 else None
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=SHORT_TIMEOUT_S, token=token
    )
    old_pid, _ = _child_of(helper)
    old = _child(pools, old_pid)
    pools.refuse = _Refused("no process for you")

    assert token.try_take()
    try:
        with pytest.raises(MatchingUnavailable):
            _request(helper, 1)
        attempts = _rebuilds(pools)
        assert attempts == [0]
        assert _has_child(helper) is False

        with pytest.raises(MatchingUnavailable):
            _request(helper, 2)
        assert _rebuilds(pools) == [0]

        pools.clock.advance(MATCH_PAUSE_FIRST_S)
        with pytest.raises(MatchingUnavailable):
            _request(helper, 2)
        attempts = _rebuilds(pools)
        assert attempts == [0, 0]
        refused_at = pools.clock.now

        pools.refuse = None
        helper.timeout_s = ANSWERED_TIMEOUT_S
        pools.clock.now = refused_at + 2 * MATCH_PAUSE_FIRST_S - 0.1
        with pytest.raises(MatchingUnavailable):
            _request(helper, 2)
        assert _rebuilds(pools) == [0, 0]
        pools.clock.now = refused_at + 2 * MATCH_PAUSE_FIRST_S
        answer = _request(helper, 2)
    finally:
        token.release()

    attempts = _rebuilds(pools)
    assert attempts == [0, 0, 0]
    assert len(pools.pools) == 2
    assert answer == [2]
    assert old.exitcode is not None and old.reaped
    new_pid, _ = _child_of(helper)
    assert [child.pid for child in pools.running()] == [new_pid]


@pytest.mark.parametrize("rebuild_works", [True, False], ids=["rebuilt", "refused"])
def test_a_request_sent_during_another_senders_rebuild_waits_and_never_starts_a_second_child(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    rebuild_works: bool,
    pools: FakeMatchingPoolFactory,
) -> None:
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    pools.respond = lambda call: NoAnswer() if _owner_of(call) == 1 else None
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=SHORT_TIMEOUT_S, token=token
    )
    rebuild_under_way, let_rebuild_finish = threading.Event(), threading.Event()
    children_at_build = []

    def slow_build() -> None:
        children_at_build.append(len(pools.unreaped()))
        rebuild_under_way.set()
        assert let_rebuild_finish.wait(10)

    pools.before_build = slow_build
    if not rebuild_works:
        pools.refuse = _Refused("no process for you")
    builds = pools.pools[1:]
    outcomes, second_found_it_taken = {}, []

    def send(owner_id: int) -> None:
        try:
            if owner_id == 2:
                assert rebuild_under_way.wait(10)
                second_found_it_taken.append(not token.try_take())
                let_rebuild_finish.set()
            assert token.take(lambda: False)
            try:
                if owner_id == 2:
                    # The first request has ended: only this one waits for the rebuilt child.
                    helper.timeout_s = ANSWERED_TIMEOUT_S
                    pools.clock.advance(MATCH_PAUSE_FIRST_S)
                outcomes[owner_id] = _request(helper, owner_id)
            finally:
                token.release()
        # Reason: a thread's failure is kept for the test thread
        except Exception as e:  # noqa: BLE001
            outcomes[owner_id] = e

    first = threading.Thread(target=send, args=(1,))
    second = threading.Thread(target=send, args=(2,))
    try:
        first.start()
        second.start()
        first.join(30)
        second.join(30)
    finally:
        let_rebuild_finish.set()
        first.join(30)
        second.join(30)

    builds = pools.pools[1:]
    assert second_found_it_taken == [True]
    assert isinstance(outcomes[1], MatchingUnavailable)
    assert all(count == 0 for count in children_at_build)
    if rebuild_works:
        assert outcomes[2] == [2]
        assert len(children_at_build) == 1
        assert len(builds) == 1
        new_pid, _ = _child_of(helper)
        assert [child.pid for child in pools.running()] == [new_pid]
    else:
        assert isinstance(outcomes[2], MatchingUnavailable)
        assert len(children_at_build) == 2
        assert builds == []
        assert pools.running() == []


# --- a helper that cannot start at start-up -------------------------------------------------------

SMALL_START_TIMEOUT_S = 0.2

NOT_STARTED = "the matching helper did not start; possible duplicates are not being matched"


def _warnings(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING]


def test_a_helper_that_never_answers_the_ping_is_logged_once_and_one_start_is_tried_per_pause(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    pools: FakeMatchingPoolFactory,
) -> None:
    import app.services.matching_helper as module
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(module, "HELPER_START_TIMEOUT_S", SMALL_START_TIMEOUT_S)
    pools.respond = lambda call: NoAnswer()
    token = MatcherToken()
    # A request that finds the helper down waits for its start within the
    # request's own time-out, so that is shortened too.
    helper = MatchingHelper(
        database_path=str(tmp_path / "x.db"), timeout_s=SMALL_START_TIMEOUT_S, token=token
    )
    built = pools.pools
    try:
        with caplog.at_level(logging.WARNING):
            started = pools.clock.now
            assert helper.start() is False
            took = pools.clock.now - started
            assert len(built) == 1

            assert token.try_take()
            try:
                with pytest.raises(MatchingUnavailable):
                    _request(helper, 1)
                assert len(built) == 1
                pools.clock.advance(MATCH_PAUSE_FIRST_S)
                with pytest.raises(MatchingUnavailable):
                    _request(helper, 2)
                assert len(built) == 2
                with pytest.raises(MatchingUnavailable):
                    _request(helper, 3)
                assert len(built) == 2
                pools.clock.advance(2 * MATCH_PAUSE_FIRST_S)
                with pytest.raises(MatchingUnavailable):
                    _request(helper, 4)
                assert len(built) == 3
            finally:
                token.release()
    finally:
        helper.close()

    assert took >= SMALL_START_TIMEOUT_S
    assert _has_child(helper) is False
    assert all(pool.killed for pool in built)
    assert _warnings(caplog) == [NOT_STARTED]


STOPPED_ANSWERING = (
    "the matching helper did not answer in time; possible duplicates are not being matched "
    "until it answers again"
)
ANSWERS_AGAIN = "the matching helper answers again; possible duplicates are being matched"


def test_a_running_helper_that_stops_answering_is_logged_once_and_again_when_it_answers(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    pools: FakeMatchingPoolFactory,
) -> None:
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    token = MatcherToken()
    helper = MatchingHelper(
        database_path=str(tmp_path / "x.db"), timeout_s=SMALL_START_TIMEOUT_S, token=token
    )
    try:
        with caplog.at_level(logging.INFO):
            assert helper.start() is True
            pools.respond = lambda call: NoAnswer() if _owner_of(call) is not None else None
            assert token.try_take()
            try:
                for _ in range(3):
                    with pytest.raises(MatchingUnavailable):
                        _request(helper, 1)
                    assert _warnings(caplog) == [STOPPED_ANSWERING]
                assert STOPPED_ANSWERING not in _infos(caplog)
                pools.clock.advance(MATCH_PAUSE_FIRST_S)
                pools.respond = None
                assert _request(helper, 1) == [1]
                assert _request(helper, 1) == [1]
            finally:
                token.release()
    finally:
        helper.close()

    assert _warnings(caplog) == [STOPPED_ANSWERING]
    assert _infos(caplog) == [ANSWERS_AGAIN]


def _infos(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.levelno == logging.INFO and "matching helper" in r.getMessage()
    ]


# --- a pause after a failure ----------------------------------------------------------------------

# The pause after each failure of one run: it doubles from a minute to a cap
# of five minutes.
PAUSES_S = (60.0, 120.0, 240.0, 300.0, 300.0)

PAUSED = "the matching helper is paused after a failure"


def _fails_at_once(
    pools: FakeMatchingPoolFactory, helper: MatchingHelper, owner_id: int = 1
) -> None:
    """A request that fails with no send and no time on the clock."""
    from app.services.matching_helper import MatchingUnavailable

    sends, builds, now = len(pools.calls), len(pools.pools), pools.clock.now
    with pytest.raises(MatchingUnavailable) as paused:
        _request(helper, owner_id)
    assert str(paused.value) == PAUSED
    assert len(pools.calls) == sends
    assert len(pools.pools) == builds
    assert pools.clock.now == now


def test_after_a_time_out_requests_fail_at_once_for_a_pause_that_doubles_to_five_minutes(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    pools: FakeMatchingPoolFactory,
) -> None:
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    pools.respond = lambda call: NoAnswer() if _owner_of(call) == 1 else None
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=SHORT_TIMEOUT_S, token=token
    )
    sent = pools.calls_of(_answers_its_owner)

    assert token.try_take()
    try:
        with pytest.raises(MatchingUnavailable):
            _request(helper, 1)
        assert len(pools.calls_of(_answers_its_owner)) == 1
        for pause in PAUSES_S:
            ended = pools.clock.now
            _fails_at_once(pools, helper)
            pools.clock.now = ended + pause - 0.1
            _fails_at_once(pools, helper)
            sends = len(pools.calls_of(_answers_its_owner))
            pools.clock.now = ended + pause
            with pytest.raises(MatchingUnavailable) as timed_out:
                _request(helper, 1)
            assert str(timed_out.value) == "the matching helper did not answer in time"
            assert len(pools.calls_of(_answers_its_owner)) == sends + 1
    finally:
        token.release()

    assert sent == []
    assert len(pools.calls_of(_answers_its_owner)) == 1 + len(PAUSES_S)
    assert _warnings(caplog) == [STOPPED_ANSWERING]


def test_the_first_answer_ends_the_pause(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    pools: FakeMatchingPoolFactory,
) -> None:
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    owner_1_fails = lambda call: NoAnswer() if _owner_of(call) == 1 else None  # noqa: E731
    pools.respond = owner_1_fails
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=SHORT_TIMEOUT_S, token=token
    )

    assert token.try_take()
    try:
        with pytest.raises(MatchingUnavailable):
            _request(helper, 1)
        pools.clock.advance(PAUSES_S[0])
        pools.respond = None
        assert _request(helper, 2) == [2]

        pools.respond = owner_1_fails
        with pytest.raises(MatchingUnavailable):
            _request(helper, 1)
        ended = pools.clock.now
        pools.clock.now = ended + PAUSES_S[0] - 0.1
        _fails_at_once(pools, helper)
        sends = len(pools.calls_of(_answers_its_owner))
        pools.clock.now = ended + PAUSES_S[0]
        with pytest.raises(MatchingUnavailable) as timed_out:
            _request(helper, 1)
    finally:
        token.release()

    assert str(timed_out.value) == "the matching helper did not answer in time"
    assert len(pools.calls_of(_answers_its_owner)) == sends + 1


def test_a_failed_start_pauses_the_requests_after_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, pools: FakeMatchingPoolFactory
) -> None:
    import app.services.matching_helper as module
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(module, "HELPER_START_TIMEOUT_S", SMALL_START_TIMEOUT_S)
    pools.respond = lambda call: NoAnswer()
    token = MatcherToken()
    helper = MatchingHelper(
        database_path=str(tmp_path / "x.db"), timeout_s=SMALL_START_TIMEOUT_S, token=token
    )
    try:
        assert helper.start() is False
        assert token.try_take()
        try:
            _fails_at_once(pools, helper)
            assert len(pools.pools) == 1
            pools.clock.advance(PAUSES_S[0])
            with pytest.raises(MatchingUnavailable) as not_running:
                _request(helper, 1)
        finally:
            token.release()
    finally:
        helper.close()

    assert str(not_running.value) == "the matching helper is not running"
    assert len(pools.pools) == 2


NOT_REAPED = "matching helper child did not end within 2 s of its kill"


def test_a_child_never_reaped_after_its_kill_holds_neither_the_next_request_nor_the_stop(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    pools: FakeMatchingPoolFactory,
) -> None:
    """Stands for a child the operating system does not report as ended in
    time (uninterruptible, or its end reported to another thread): its kill and
    one join with a bound end the request, the next child is built at once, and
    the stop waits for neither."""
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    pools.respond = lambda call: NoAnswer() if _owner_of(call) == 1 else None
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=SHORT_TIMEOUT_S, token=token
    )
    [old] = pools.children()
    old.never_reaped = True

    with caplog.at_level(logging.INFO):
        assert token.try_take()
        try:
            started = pools.clock.now
            with pytest.raises(MatchingUnavailable) as timed_out:
                _request(helper, 1)
            took = pools.clock.now - started
            assert str(timed_out.value) == "the matching helper did not answer in time"
            assert took == pytest.approx(SHORT_TIMEOUT_S + _REAP_WAIT_S)
            assert len(old.kills) == 1
            assert [bound for _, bound in old.joins] == [_REAP_WAIT_S]
            assert old.reaped is False
            assert len(pools.pools) == 2
            assert _rebuilds(pools) == [1]
            new = pools.children()[1]
            assert [child.pid for child in pools.running()] == [new.pid]

            _fails_at_once(pools, helper)
            pools.clock.advance(MATCH_PAUSE_FIRST_S)
            pools.respond = None
            answer = _request(helper, 2)
        finally:
            token.release()
        assert token.held is False

        before_close = pools.clock.now
        helper.close()

    assert answer == [2]
    assert pools.clock.now == before_close
    assert [bound for _, bound in old.joins] == [_REAP_WAIT_S, 0.0]
    assert old.reaped is False
    assert len(new.kills) == 1 and new.reaped is True
    assert _warnings(caplog) == [STOPPED_ANSWERING, NOT_REAPED]
    assert _infos(caplog) == [ANSWERS_AGAIN]


def test_a_child_that_died_while_idle_fails_the_next_request_at_once_and_opens_the_pause(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    pools: FakeMatchingPoolFactory,
) -> None:
    """A child that died with no request running: the next request fails
    at once, not after the time-out, and the pause follows."""
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=ANSWERED_TIMEOUT_S, token=token
    )
    [old] = pools.children()
    old.kill()

    with caplog.at_level(logging.INFO):
        assert token.try_take()
        try:
            started = pools.clock.now
            with pytest.raises(MatchingUnavailable) as stopped:
                _request(helper, 1)
            took = pools.clock.now - started
            assert str(stopped.value) == "the matching helper stopped"
            assert took == 0
            assert len(old.kills) == 1 and old.reaped is True
            assert len(pools.pools) == 2
            new = pools.children()[1]
            assert [child.pid for child in pools.running()] == [new.pid]

            _fails_at_once(pools, helper)
            pools.clock.advance(MATCH_PAUSE_FIRST_S)
            answer = _request(helper, 2)
        finally:
            token.release()

    assert answer == [2]
    assert _warnings(caplog) == [STOPPED_ANSWERING]
    assert _infos(caplog) == [ANSWERS_AGAIN]


def test_a_child_lost_during_a_request_opens_the_pause_and_is_replaced_once(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    pools: FakeMatchingPoolFactory,
) -> None:
    """The real child's pipe reports its death at once: the request ends with
    no wait on the clock, the one operator line is written, the pause opens
    and one new child is built."""
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    running = pools.gate()
    pools.respond = lambda call: running if _owner_of(call) == 1 else None
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=ANSWERED_TIMEOUT_S, token=token
    )
    [old] = pools.children()

    def kill_the_child_once_it_runs() -> None:
        try:
            if running.entered.wait(GATE_WAIT_S):
                old.kill()
        finally:
            running.release.set()

    killer = threading.Thread(target=kill_the_child_once_it_runs)
    with caplog.at_level(logging.INFO):
        assert token.try_take()
        try:
            killer.start()
            started = pools.clock.now
            with pytest.raises(MatchingUnavailable) as stopped:
                _request(helper, 1)
            ended = pools.clock.now
            killer.join(15)
            assert str(stopped.value) == "the matching helper stopped"
            assert isinstance(stopped.value.__cause__, helper_module._ChildLost)
            assert ended == started
            assert _warnings(caplog) == [STOPPED_ANSWERING]
            assert len(old.kills) == 1 and old.reaped is True
            assert len(pools.pools) == 2
            new = pools.children()[1]
            assert [child.pid for child in pools.running()] == [new.pid]

            _fails_at_once(pools, helper)
            pools.clock.advance(MATCH_PAUSE_FIRST_S)
            answer = _request(helper, 2)
        finally:
            running.release.set()
            token.release()
            killer.join(15)

    assert answer == [2]
    assert len(pools.pools) == 2
    assert _warnings(caplog) == [STOPPED_ANSWERING]
    assert _infos(caplog) == [ANSWERS_AGAIN]


def test_a_child_lost_after_close_is_not_running_and_nothing_is_rebuilt(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    pools: FakeMatchingPoolFactory,
) -> None:
    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    running = pools.gate()
    pools.respond = lambda call: running if _owner_of(call) == 1 else None
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=LONG_WAIT_S, token=token
    )

    with caplog.at_level(logging.INFO):
        took, failed = _request_while(pools, helper, token, running, helper.close)

    assert took == 0
    assert str(failed) == "the matching helper is not running"
    assert isinstance(failed.__cause__, helper_module._ChildLost)
    assert len(pools.pools) == 1
    assert pools.running() == []
    assert _warnings(caplog) == []


def test_a_death_the_pipe_does_not_show_is_found_through_the_exit_code(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    pools: FakeMatchingPoolFactory,
) -> None:
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=ANSWERED_TIMEOUT_S, token=token
    )
    [old] = pools.children()
    old.silent_death = True
    old.kill()

    with caplog.at_level(logging.INFO):
        assert token.try_take()
        try:
            started = pools.clock.now
            with pytest.raises(MatchingUnavailable) as stopped:
                _request(helper, 1)
            took = pools.clock.now - started
        finally:
            token.release()

    assert str(stopped.value) == "the matching helper stopped"
    assert isinstance(stopped.value.__cause__, multiprocessing.TimeoutError)
    assert took == pytest.approx(_DEATH_CHECK_S)
    assert len(old.kills) == 1 and old.reaped is True
    assert len(pools.pools) == 2
    assert _warnings(caplog) == [STOPPED_ANSWERING]


def test_a_request_whose_thread_cannot_start_fails_without_a_pause_or_a_rebuild(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    pools: FakeMatchingPoolFactory,
) -> None:
    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    token = MatcherToken()
    helper = started_helper(
        database_path=str(tmp_path / "x.db"), timeout_s=ANSWERED_TIMEOUT_S, token=token
    )
    [built] = pools.pools
    refused = RuntimeError("can't start new thread")

    def refuse_once(*args: object, **kwargs: object) -> NoReturn:
        del built.apply_async
        raise refused

    built.apply_async = refuse_once

    with caplog.at_level(logging.INFO):
        assert token.try_take()
        try:
            with pytest.raises(MatchingUnavailable) as failed:
                _request(helper, 1)
            answer = _request(helper, 2)
        finally:
            token.release()

    assert str(failed.value) == "the matching helper request failed"
    assert failed.value.__cause__ is refused
    assert _warnings(caplog) == []
    assert built.child.kills == []
    assert answer == [2]
    assert len(pools.pools) == 1
    assert helper._child is built


def test_the_server_starts_and_answers_when_the_helper_never_answers_the_ping(
    open_app_client: OpenAppClient,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    real_matching_helper: None,
    pools: FakeMatchingPoolFactory,
) -> None:
    import app.services.matching_helper as module

    monkeypatch.setattr(module, "HELPER_START_TIMEOUT_S", SMALL_START_TIMEOUT_S)
    pools.respond = lambda call: NoAnswer()
    built = pools.pools

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"), open_app_client() as client:
        helper = client.app.state.matching_helper
        assert isinstance(helper, MatchingHelper)
        assert _has_child(helper) is False
        assert client.get("/app/info").status_code == 200

    assert len(built) == 1
    assert built[0].killed is True
    assert [w for w in _warnings(caplog) if w == NOT_STARTED] == [NOT_STARTED]


# --- a start that uses up the request's time ------------------------------------------------------


class _SteppedClock:
    """Stands in for the helper's ``time``: ``monotonic`` reads ``now``, which
    only the fake pool's answers move."""

    def __init__(self, now: float) -> None:
        self.now = now

    def monotonic(self) -> float:
        return self.now


class _Answer:
    """A pool's result that answers once the clock has reached ``ready_at``; a
    wait that ends before then moves the clock to its end and times out."""

    def __init__(self, clock: _SteppedClock, value: object, ready_at: float) -> None:
        self._clock, self._value, self._ready_at = clock, value, ready_at

    def get(self, timeout: float) -> object:
        import multiprocessing

        if self._clock.now + timeout < self._ready_at:
            self._clock.now += timeout
            raise multiprocessing.TimeoutError
        self._clock.now = max(self._clock.now, self._ready_at)
        return self._value


class _SlowStartChild:
    """A healthy child whose first ping answers at ``ping_answers_at``; every
    later ping at once, and every request a little after its send."""

    exitcode = None

    def __init__(
        self, clock: _SteppedClock, built: list["_SlowStartChild"], ping_answers_at: float | None
    ) -> None:
        self.killed = False
        self.requests: list[object] = []
        self._clock, self._ping_answers_at = clock, ping_answers_at
        built.append(self)

    def apply_async(
        self,
        func: Callable[..., object],
        args: Sequence[object] = (),
        kwds: dict[str, object] | None = None,
    ) -> _Answer:
        import app.services.matching_helper as module

        if func is module._ping_child:
            ready_at = self._ping_answers_at or self._clock.now
            self._ping_answers_at = None
            return _Answer(self._clock, (4242, 10), ready_at)
        self.requests.append(args[1])
        return _Answer(self._clock, [args[1]], self._clock.now + 0.05)

    def kill(self) -> None:
        self.killed = True

    def join(self, timeout: float | None) -> bool:
        return True


def test_a_start_that_uses_the_whole_deadline_does_not_rebuild(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import app.services.matching_helper as module
    from app.services.matching_helper import MatchingUnavailable

    clock = _SteppedClock(1000.0)
    monkeypatch.setattr(module, "time", clock)
    token = MatcherToken()
    helper = MatchingHelper(database_path=str(tmp_path / "x.db"), timeout_s=30.0, token=token)
    built = []
    # The helper is down: the request's start gets its ping answered a hair
    # before the request's own deadline, which leaves the request no time.
    helper._build_child = lambda: _SlowStartChild(
        clock, built, ping_answers_at=clock.now + 30.0 - 0.01
    )

    assert token.try_take()
    try:
        with pytest.raises(MatchingUnavailable):
            _request(helper, 1)
        assert built[0].killed is False
        answer = _request(helper, 2)
        assert built[0].killed is False
    finally:
        token.release()
        helper.close()

    assert len(built) == 1
    assert built[0].requests == [2]
    assert answer == [2]


# --- an exception raised inside the child ---------------------------------------------------------


def _raises_in_the_child(
    database_path: str,
    owner_id: int,
    subject_print: FingerprintIdentity,
    params: MatcherParams,
    exclude: frozenset[str],
    staged: str | None,
    **_: object,
) -> list[int]:
    """Runs in the child in place of the finder: owner 1's request meets a
    database error, owner 2's a damaged print; any other owner's is answered."""
    import sqlite3
    import struct

    if owner_id == 1:
        raise sqlite3.OperationalError("disk I/O error at /some/library/path")
    if owner_id == 2:
        raise struct.error("unpack requires a buffer of 4 bytes")
    return [owner_id]


def test_an_exception_raised_in_the_child_is_matching_unavailable_and_the_child_goes_on(
    tmp_path: Path,
    started_helper: _StartHelper,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    pools: FakeMatchingPoolFactory,
) -> None:
    import sqlite3
    import struct

    from app.services.matching_helper import MatchingUnavailable

    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _raises_in_the_child)
    token = MatcherToken()
    helper = started_helper(database_path=str(tmp_path / "x.db"), token=token)
    child_pid, _ = _child_of(helper)
    kills = _child(pools, child_pid).kills
    pool = helper._child

    assert token.try_take()
    try:
        with caplog.at_level(logging.WARNING):
            with pytest.raises(MatchingUnavailable) as database_error:
                _request(helper, 1)
            with pytest.raises(MatchingUnavailable) as damaged_print:
                _request(helper, 2)
        answer = _request(helper, 3)
    finally:
        token.release()

    assert isinstance(database_error.value.__cause__, sqlite3.OperationalError)
    assert isinstance(damaged_print.value.__cause__, struct.error)
    assert answer == [3]
    assert kills == []
    assert helper._child is pool
    assert _child_of(helper)[0] == child_pid
    assert _warnings(caplog) == [
        "matching helper request failed: OperationalError",
        "matching helper request failed: error",
    ]


# --- an upload check whose match fails in the child -----------------------------------------------


def _checker_world() -> types.ModuleType:
    from tests import test_upload_report_outside_lock as check

    return check


@pytest.fixture
def upload_root(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    from tests.fingerprint_fixtures import pin_matcher_settings

    pin_matcher_settings(monkeypatch)
    path = tmp_path / "music" / ".uploads"
    path.mkdir(parents=True)
    return path


# Reason: the test name alone is over the line limit
def test_an_upload_check_whose_match_raises_in_the_child_stores_a_failed_layer_and_its_exact_matches(  # noqa: E501
    db: OwnedTestDatabase, upload_root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    check = _checker_world()
    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _raises_in_the_child)
    setup = check.CheckPool(db, hard_maximum=2)
    helper = MatchingHelper(
        database_path=str(db.context.database_path), token=setup.pool.matcher_token
    )
    assert helper.start() is True
    try:
        worker, staged, exact_copy, _print_copy = check._helper_world(
            db, upload_root, setup, helper
        )
        assert db.owner_id == 1  # the child's stand-in raises a database error for owner 1

        assert check._checked_in_a_slot(worker, setup.pool) == "review_ready"
    finally:
        helper.close()
        setup.close()

    stored = check.report_of(db, staged)
    assert stored is not None
    assert stored["fingerprint"]["subject_state"] == "failed"
    assert check._matches(db, staged) == [("library_track", exact_copy, "exact")]


def test_a_failed_layer_holds_no_fingerprint_match_after_the_second_look(
    db: OwnedTestDatabase, upload_root: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    check = _checker_world()
    setup = check.CheckPool(db, hard_maximum=2)
    helper = check._FakeHelper(
        setup.pool.matcher_token, raises=check.MatchingUnavailable("the helper is not running")
    )
    items = random_print(12)
    compute = check.FakeCompute()
    compute.prints[b"first"] = check.print_of(items, 200.0)
    compute.prints[b"second"] = check.print_of(noisy(items, 2), 201.0)
    a = check.stage_item(db, upload_root, content=b"first", progress_at=5000)
    b = check.stage_item(db, upload_root, content=b"second", progress_at=6000)
    worker_a = setup.worker(
        db, upload_root, compute=compute, fingerprinter=check.FINGERPRINTER, matching_helper=helper
    )
    worker_b = check.make_worker(
        db, upload_root, compute=compute, fingerprinter=check.FINGERPRINTER
    )
    check._while_a_finishes(db, monkeypatch, worker_b)
    try:
        assert check._checked_in_a_slot(worker_a, setup.pool) == "review_ready"
    finally:
        setup.close()

    assert check.item_row(db, b)["state"] == "review_ready"
    stored = must(check.report_of(db, a))
    assert stored["fingerprint"]["subject_state"] == "failed"
    assert [m for m in stored["matches"] if m["kind"] == "fingerprint"] == []


# Reason: the test name alone is over the line limit
def test_reviewed_files_checked_after_a_stopped_child_finish_with_the_failed_layer_and_free_the_token(  # noqa: E501
    db: OwnedTestDatabase,
    upload_root: Path,
    monkeypatch: pytest.MonkeyPatch,
    pools: FakeMatchingPoolFactory,
) -> None:
    check = _checker_world()
    monkeypatch.setattr(duplicate_detection, "fingerprint_matches", _answers_its_owner)
    pools.respond = lambda call: NoAnswer() if call.func is _answers_its_owner else None
    setup = check.CheckPool(db, hard_maximum=2)
    token = setup.pool.matcher_token
    helper = MatchingHelper(
        database_path=str(db.context.database_path), timeout_s=SHORT_TIMEOUT_S, token=token
    )
    assert helper.start() is True
    pools.children()[0].never_reaped = True
    try:
        worker, first, _exact_copy, _print_copy = check._helper_world(
            db, upload_root, setup, helper
        )
        worker._compute_identity.prints[b"second"] = check.print_of(random_print(13), 200.0)
        second = check.stage_item(db, upload_root, content=b"second", progress_at=3000)

        assert check._checked_in_a_slot(worker, setup.pool) == "review_ready"
        assert token.held is False
        assert check._checked_in_a_slot(worker, setup.pool) == "review_ready"
        assert token.held is False
    finally:
        helper.close()
        setup.close()

    for staged in (first, second):
        assert check.item_row(db, staged)["state"] == "review_ready"
        assert must(check.report_of(db, staged))["fingerprint"]["subject_state"] == "failed"
    # The second request was refused by the pause, before any send.
    assert len(pools.calls_of(_answers_its_owner)) == 1

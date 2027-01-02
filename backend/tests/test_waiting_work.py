"""The one list of server work that waits: looked at no more than once per
interval, handed back once, unknown room keeps waiting, one operator line per
waiting item. A fake clock and a fake free-space reader; the pass is called
directly."""

import errno
import logging
import threading
from collections import namedtuple
from pathlib import Path

import pytest

from app.services.waiting_work import LOOK_INTERVAL_S, STOP_JOIN_S, RoomNeeded, WaitingWork
from tests.manual_clock import ManualClock

OPERATOR = "uvicorn.error"
_Usage = namedtuple("_Usage", "total used free")


class Disk:
    """Free bytes per directory; a directory set to an exception raises it."""

    def __init__(self) -> None:
        self.free: dict[Path, int | BaseException] = {}
        self.asked: list[Path] = []

    def __call__(self, path: Path) -> _Usage:
        self.asked.append(path)
        value = self.free[path]
        if isinstance(value, BaseException):
            raise value
        return _Usage(10**12, 0, value)


class HandBack:
    def __init__(self, fail: bool = False) -> None:
        self.calls = 0
        self.fail = fail

    def __call__(self) -> None:
        self.calls += 1
        if self.fail:
            raise RuntimeError("submit refused /a/secret/path")


@pytest.fixture
def clock() -> ManualClock:
    return ManualClock()


@pytest.fixture
def disk() -> Disk:
    return Disk()


@pytest.fixture
def work(clock: ManualClock, disk: Disk) -> WaitingWork:
    return WaitingWork(clock=clock, reader=disk)


def _lines(caplog: pytest.LogCaptureFixture, text: str) -> list[logging.LogRecord]:
    return [r for r in caplog.records if r.name == OPERATOR and r.getMessage() == text]


def test_the_interval_is_ten_minutes() -> None:
    assert LOOK_INTERVAL_S == 600


def test_nothing_is_looked_at_before_the_interval_and_once_at_it(
    work: WaitingWork, clock: ManualClock, disk: Disk, tmp_path: Path
) -> None:
    disk.free[tmp_path] = 10**9
    back = HandBack()
    work.wait("a", 1, "A waits for room.", back, room=RoomNeeded(tmp_path, 10, 0))

    work.pass_due(clock.now + LOOK_INTERVAL_S - 1)
    assert disk.asked == []
    assert back.calls == 0

    work.pass_due(clock.now + LOOK_INTERVAL_S)
    assert disk.asked == [tmp_path]
    assert back.calls == 1


def test_room_hands_the_work_back_exactly_once(
    work: WaitingWork, clock: ManualClock, disk: Disk, tmp_path: Path
) -> None:
    disk.free[tmp_path] = 10**9
    back = HandBack()
    work.wait("a", 1, "A waits for room.", back, room=RoomNeeded(tmp_path, 10, 0))

    work.pass_due(clock.now + LOOK_INTERVAL_S)
    work.pass_due(clock.now + 2 * LOOK_INTERVAL_S)
    work.pass_due(clock.now + 10 * LOOK_INTERVAL_S)

    assert back.calls == 1


@pytest.mark.parametrize("free", [5, OSError(errno.EIO, "I/O error")])
def test_not_enough_and_unknown_keep_waiting_with_no_second_line(
    work: WaitingWork,
    clock: ManualClock,
    disk: Disk,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    free: int | OSError,
) -> None:
    disk.free[tmp_path] = free
    back = HandBack()
    with caplog.at_level(logging.INFO, logger=OPERATOR):
        work.wait("a", 1, "A waits for room.", back, room=RoomNeeded(tmp_path, 10, 0))
        start = clock.now
        for n in range(1, 4):
            work.pass_due(start + n * LOOK_INTERVAL_S)

    assert back.calls == 0
    assert len(disk.asked) == 3  # one look per interval, each one asked
    assert len(_lines(caplog, "A waits for room.")) == 1

    disk.free[tmp_path] = 10**9
    work.pass_due(start + 4 * LOOK_INTERVAL_S)
    assert back.calls == 1


def test_a_missing_directory_keeps_waiting(
    work: WaitingWork, clock: ManualClock, disk: Disk, tmp_path: Path
) -> None:
    back = HandBack()
    work.wait("a", 1, "A waits for room.", back, room=RoomNeeded(tmp_path / "gone", 10, 0))

    work.pass_due(clock.now + LOOK_INTERVAL_S)

    assert back.calls == 0


def test_a_wait_without_room_is_handed_back_when_due_without_asking(
    work: WaitingWork, clock: ManualClock, disk: Disk
) -> None:
    back = HandBack()
    work.wait("a", 1, "A waits for the database.", back)

    work.pass_due(clock.now + LOOK_INTERVAL_S - 1)
    assert back.calls == 0
    work.pass_due(clock.now + LOOK_INTERVAL_S)
    assert back.calls == 1
    assert disk.asked == []


def test_a_hand_back_in_flight_is_not_handed_back_again(
    work: WaitingWork, clock: ManualClock
) -> None:
    back = HandBack()
    work.wait("a", 1, "A waits for the database.", back)
    start = clock.now

    work.pass_due(start + LOOK_INTERVAL_S)
    work.pass_due(start + 5 * LOOK_INTERVAL_S)

    assert back.calls == 1


def test_a_failed_attempt_waits_a_full_interval_again_with_no_second_line(
    work: WaitingWork, clock: ManualClock, caplog: pytest.LogCaptureFixture
) -> None:
    back = HandBack()
    with caplog.at_level(logging.INFO, logger=OPERATOR):
        work.wait("a", 1, "A waits for the database.", back)
        clock.now += LOOK_INTERVAL_S
        work.pass_due(clock.now)
        assert back.calls == 1

        clock.now += 30  # the attempt failed and the work registers itself again
        work.wait("a", 1, "A waits for the database.", back)
        work.pass_due(clock.now + LOOK_INTERVAL_S - 1)
        assert back.calls == 1
        work.pass_due(clock.now + LOOK_INTERVAL_S)
        assert back.calls == 2

    assert len(_lines(caplog, "A waits for the database.")) == 1


def test_a_changed_version_replaces_the_entry_and_writes_its_line(
    work: WaitingWork, clock: ManualClock, caplog: pytest.LogCaptureFixture
) -> None:
    old, new = HandBack(), HandBack()
    with caplog.at_level(logging.INFO, logger=OPERATOR):
        work.wait("a", 1, "A waits for the database.", old)
        work.wait("a", 2, "A waits for the database.", new)

    work.pass_due(clock.now + LOOK_INTERVAL_S)

    assert (old.calls, new.calls) == (0, 1)
    assert len(_lines(caplog, "A waits for the database.")) == 2


def test_a_changed_version_while_in_flight_waits_again(
    work: WaitingWork, clock: ManualClock
) -> None:
    back = HandBack()
    work.wait("a", 1, "A waits for the database.", back)
    clock.now += LOOK_INTERVAL_S
    work.pass_due(clock.now)

    work.wait("a", 2, "A waits for the database.", back)
    work.pass_due(clock.now + LOOK_INTERVAL_S)

    assert back.calls == 2


def test_forget_ends_the_wait_and_its_record(
    work: WaitingWork, clock: ManualClock, caplog: pytest.LogCaptureFixture
) -> None:
    back = HandBack()
    with caplog.at_level(logging.INFO, logger=OPERATOR):
        work.wait("a", 1, "A waits for the database.", back)
        work.forget("a")
        work.pass_due(clock.now + LOOK_INTERVAL_S)
        assert back.calls == 0

        work.wait("a", 1, "A waits for the database.", back)

    assert len(_lines(caplog, "A waits for the database.")) == 2


def test_forget_of_an_unknown_key_is_quiet(work: WaitingWork) -> None:
    work.forget("nothing")


def test_a_closed_list_hands_nothing_back_and_takes_nothing(
    work: WaitingWork, clock: ManualClock, caplog: pytest.LogCaptureFixture
) -> None:
    due, late = HandBack(), HandBack()
    work.wait("a", 1, "A waits for the database.", due)
    clock.now += LOOK_INTERVAL_S  # the entry is now due
    work.close()

    with caplog.at_level(logging.INFO, logger=OPERATOR):
        work.wait("b", 1, "B waits for the database.", late)
    work.pass_due(clock.now + 10 * LOOK_INTERVAL_S)

    assert (due.calls, late.calls) == (0, 0)
    assert _lines(caplog, "B waits for the database.") == []


def test_a_raising_hand_back_is_logged_by_type_and_stays_for_the_next_look(
    work: WaitingWork, clock: ManualClock, caplog: pytest.LogCaptureFixture
) -> None:
    back = HandBack(fail=True)
    work.wait("a", 1, "A waits for the database.", back)
    start = clock.now

    with caplog.at_level(logging.DEBUG):
        work.pass_due(start + LOOK_INTERVAL_S)
    assert back.calls == 1
    text = "\n".join(r.getMessage() for r in caplog.records)
    assert "RuntimeError" in text
    assert "secret" not in text

    work.pass_due(start + 2 * LOOK_INTERVAL_S - 1)
    assert back.calls == 1
    work.pass_due(start + 2 * LOOK_INTERVAL_S)
    assert back.calls == 2


def test_two_keys_on_different_directories_are_asked_separately(
    work: WaitingWork, clock: ManualClock, disk: Disk, tmp_path: Path
) -> None:
    full, roomy = tmp_path / "full", tmp_path / "roomy"
    full.mkdir()
    roomy.mkdir()
    disk.free[full] = 5
    disk.free[roomy] = 10**9
    a, b = HandBack(), HandBack()
    work.wait("a", 1, "A waits for room.", a, room=RoomNeeded(full, 10, 0))
    work.wait("b", 1, "B waits for room.", b, room=RoomNeeded(roomy, 10, 0))

    work.pass_due(clock.now + LOOK_INTERVAL_S)

    assert sorted(disk.asked) == sorted([full, roomy])
    assert (a.calls, b.calls) == (0, 1)


def test_the_same_reason_with_another_diagnostic_is_written_once(
    work: WaitingWork, caplog: pytest.LogCaptureFixture
) -> None:
    generic = "A file was not imported now (database_error); it is tried again later."
    with caplog.at_level(logging.INFO, logger=OPERATOR):
        work.wait("a", 1, ("Failed to add track: one", generic), HandBack(), own=(generic,))
        work.wait("a", 1, ("Failed to add track: two", generic), HandBack(), own=(generic,))
        work.wait(
            "a",
            1,
            (
                "Failed to add track: two",
                "A file was not imported now (move_failed); it is tried again later.",
            ),
            HandBack(),
            own=("A file was not imported now (move_failed); it is tried again later.",),
        )

    assert len(_lines(caplog, generic)) == 1
    assert [r.getMessage() for r in caplog.records if r.name == OPERATOR] == [
        "Failed to add track: one",
        generic,
        "Failed to add track: two",
        "A file was not imported now (move_failed); it is tried again later.",
    ]


def test_an_entry_is_stamped_at_its_own_look_not_at_the_start_of_the_pass(
    work: WaitingWork, clock: ManualClock, disk: Disk, tmp_path: Path
) -> None:
    slow, other = tmp_path / "slow", tmp_path / "other"
    slow.mkdir()
    other.mkdir()
    disk.free[slow] = 5
    disk.free[other] = 5
    first_reader = disk.__call__

    def reader(path: Path) -> _Usage:
        if path == slow:
            clock.now += 5 * LOOK_INTERVAL_S  # a look that hangs for a long time
        return first_reader(path)

    work._reader = reader
    work.wait("slow", 1, "Slow waits for room.", HandBack(), room=RoomNeeded(slow, 10, 0))
    work.wait("other", 1, "Other waits for room.", HandBack(), room=RoomNeeded(other, 10, 0))
    start = clock.now

    work.pass_due(start + LOOK_INTERVAL_S)
    asked_before = disk.asked.count(other)
    work.pass_due(
        start + 2 * LOOK_INTERVAL_S
    )  # one interval after the pass, but not after the other's look

    assert disk.asked.count(other) == asked_before == 1


def test_one_line_per_waiting_item(work: WaitingWork, caplog: pytest.LogCaptureFixture) -> None:
    with caplog.at_level(logging.INFO, logger=OPERATOR):
        work.wait("a", 1, "A waits for the database.", HandBack())
        work.wait("a", 1, "A waits for the database.", HandBack())
        work.wait("b", 1, "B waits for the database.", HandBack())

    assert len(_lines(caplog, "A waits for the database.")) == 1
    assert len(_lines(caplog, "B waits for the database.")) == 1


def test_two_threads_registering_while_a_pass_runs_lose_no_entry(
    work: WaitingWork, clock: ManualClock
) -> None:
    in_pass, release = threading.Event(), threading.Event()

    def slow() -> None:
        in_pass.set()
        assert release.wait(5)

    work.wait("slow", 1, "Slow waits.", slow)
    runner = threading.Thread(target=work.pass_due, args=(clock.now + LOOK_INTERVAL_S,))
    runner.start()
    assert in_pass.wait(5)
    backs = {key: HandBack() for key in ("one", "two")}
    threads = [
        threading.Thread(target=work.wait, args=(key, 1, f"{key} waits.", back))
        for key, back in backs.items()
    ]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(5)
    registered = not any(thread.is_alive() for thread in threads)  # never waits for a hand-back
    release.set()
    runner.join(5)
    assert registered

    work.pass_due(clock.now + LOOK_INTERVAL_S)
    assert [back.calls for back in backs.values()] == [1, 1]


def test_the_lists_loop_passes_it_at_its_own_clock(work: WaitingWork, clock: ManualClock) -> None:
    back = HandBack()
    work.wait("a", 1, "A waits.", back)
    clock.now += LOOK_INTERVAL_S - 1
    work.run_step()
    assert back.calls == 0
    clock.now += 1
    work.run_step()
    assert back.calls == 1


def test_the_pool_clocks_tick_only_signals_the_lists_thread(
    work: WaitingWork, clock: ManualClock, disk: Disk, tmp_path: Path
) -> None:
    disk.free[tmp_path] = 10**9
    room, plain = HandBack(), HandBack()
    work.wait("a", 1, "A waits for room.", room, room=RoomNeeded(tmp_path, 10, 0))
    work.wait("b", 1, "B waits for the database.", plain)
    clock.now += LOOK_INTERVAL_S

    work.on_tick()

    assert disk.asked == []  # no question on the clock's thread
    assert (room.calls, plain.calls) == (0, 0)  # and no hand-back
    assert work._wake.is_set()
    work.run_step()  # what the list's own thread runs once signalled
    assert (room.calls, plain.calls) == (1, 1)


def test_a_look_that_hangs_holds_neither_the_tick_nor_a_registration(
    clock: ManualClock, tmp_path: Path
) -> None:
    entered, release = threading.Event(), threading.Event()
    seen = []

    def hanging(path: Path) -> _Usage:
        seen.append(threading.current_thread())
        entered.set()
        release.wait(5)
        return _Usage(10**12, 0, 10**9)

    work = WaitingWork(clock=clock, reader=hanging)
    back = HandBack()
    work.wait("a", 1, "A waits for room.", back, room=RoomNeeded(tmp_path, 10, 0))
    clock.now += LOOK_INTERVAL_S
    work.start()
    try:
        work.on_tick()
        assert entered.wait(5)
        assert seen[0] is not threading.current_thread()  # the look runs on the list's own thread
        work.on_tick()  # the tick returns while that look hangs
        work.wait("b", 1, "B waits for the database.", HandBack())  # and so does a registration
        assert back.calls == 0
    finally:
        release.set()
        work.close()
        assert work.join()


def test_close_stops_the_lists_thread_within_its_bound(
    work: WaitingWork, caplog: pytest.LogCaptureFixture
) -> None:
    assert 1 <= STOP_JOIN_S <= 10
    assert work.join_timeout_s == STOP_JOIN_S
    work.start()
    assert work.is_alive()

    with caplog.at_level(logging.INFO, logger=OPERATOR):
        work.close()
        assert work.join()

    assert not work.is_alive()
    assert work.done.done()
    assert [r for r in caplog.records if r.name == OPERATOR] == []


def test_a_list_whose_look_hangs_at_the_stop_is_left_behind_with_one_line(
    clock: ManualClock, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    entered, release = threading.Event(), threading.Event()

    def hanging(path: Path) -> _Usage:
        entered.set()
        release.wait(5)
        return _Usage(10**12, 0, 10**9)

    work = WaitingWork(clock=clock, reader=hanging)
    back = HandBack()
    work.wait("a", 1, "A waits for room.", back, room=RoomNeeded(tmp_path, 10, 0))
    clock.now += LOOK_INTERVAL_S
    work.start()
    try:
        work.on_tick()
        assert entered.wait(5)
        work.join_timeout_s = 0.0  # the bound, at once: the look still hangs
        with caplog.at_level(logging.INFO, logger=OPERATOR):
            work.close()
            assert work.join(timeout=5) is False
            assert work.join(timeout=5) is False
        assert work.is_alive()
        assert len(_lines(caplog, "Waiting work could not be stopped in time.")) == 1
    finally:
        release.set()
        work.join_timeout_s = STOP_JOIN_S
        assert work.join()
    assert back.calls == 0  # closed while it looked: nothing handed back


def test_forget_with_an_old_version_keeps_a_newer_registration(
    work: WaitingWork, clock: ManualClock
) -> None:
    old, new = HandBack(), HandBack()
    work.wait("a", 1, "A waits for the database.", old)
    work.wait("a", 2, "A waits for the database.", new)

    work.forget("a", 1)  # a late hand-back for the old version
    work.pass_due(clock.now + LOOK_INTERVAL_S)

    assert (old.calls, new.calls) == (0, 1)
    work.forget("a", 2)
    work.wait("a", 2, "A waits for the database.", new)
    work.forget("a")  # without a version: whatever version waits
    work.pass_due(clock.now + 3 * LOOK_INTERVAL_S)
    assert new.calls == 1


def test_a_failing_room_question_keeps_its_entry_and_the_pass_goes_on(
    work: WaitingWork,
    clock: ManualClock,
    disk: Disk,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
) -> None:
    broken, roomy = tmp_path / "broken", tmp_path / "roomy"
    broken.mkdir()
    roomy.mkdir()
    disk.free[broken] = ValueError("no reading /a/secret/path")
    disk.free[roomy] = 10**9
    first, second = HandBack(), HandBack()
    work.wait("a", 1, "A waits for room.", first, room=RoomNeeded(broken, 10, 0))
    work.wait("b", 1, "B waits for room.", second, room=RoomNeeded(roomy, 10, 0))
    start = clock.now

    with caplog.at_level(logging.DEBUG):
        work.pass_due(start + LOOK_INTERVAL_S)

    assert (first.calls, second.calls) == (0, 1)
    failed = [r.getMessage() for r in caplog.records if "ValueError" in r.getMessage()]
    assert len(failed) == 1
    assert "secret" not in "\n".join(r.getMessage() for r in caplog.records)

    disk.free[broken] = 10**9
    work.pass_due(start + 2 * LOOK_INTERVAL_S - 1)
    assert first.calls == 0
    work.pass_due(start + 2 * LOOK_INTERVAL_S)
    assert first.calls == 1


def test_the_room_question_is_asked_outside_the_lists_lock(
    clock: ManualClock, tmp_path: Path
) -> None:
    held = []

    def reader(path: Path) -> _Usage:
        held.append(work._lock.locked())
        return _Usage(10**12, 0, 10**9)

    work = WaitingWork(clock=clock, reader=reader)
    work.wait("a", 1, "A waits for room.", HandBack(), room=RoomNeeded(tmp_path, 10, 0))

    work.pass_due(clock.now + LOOK_INTERVAL_S)

    assert held == [False]


def test_a_new_reason_at_the_same_version_writes_one_new_line(
    work: WaitingWork, caplog: pytest.LogCaptureFixture
) -> None:
    with caplog.at_level(logging.INFO, logger=OPERATOR):
        work.wait("a", 1, "A waits for room.", HandBack())
        work.wait("a", 1, "A waits to be moved aside.", HandBack())
        work.wait("a", 1, "A waits to be moved aside.", HandBack())
        work.wait("a", 1, "A waits for room.", HandBack())

    assert len(_lines(caplog, "A waits for room.")) == 1
    assert len(_lines(caplog, "A waits to be moved aside.")) == 1


def test_a_handed_back_work_that_could_not_be_tried_waits_again_as_it_was(
    work: WaitingWork,
    clock: ManualClock,
    disk: Disk,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
) -> None:
    disk.free[tmp_path] = 10**9
    back = HandBack()
    with caplog.at_level(logging.INFO, logger=OPERATOR):
        work.wait("a", 1, "A waits for room.", back, room=RoomNeeded(tmp_path, 10, 0))
        clock.now += LOOK_INTERVAL_S
        work.pass_due(clock.now)
        assert back.calls == 1

        clock.now += 30
        work.again("a", 1)  # the file could not be opened now: it keeps waiting
        disk.free[tmp_path] = 5
        work.pass_due(clock.now + LOOK_INTERVAL_S)
        assert back.calls == 1  # still a wait for room: asked, and no room
        disk.free[tmp_path] = 10**9
        work.pass_due(clock.now + 2 * LOOK_INTERVAL_S)
        assert back.calls == 2

    assert len(_lines(caplog, "A waits for room.")) == 1
    assert len(disk.asked) == 3


def test_again_for_another_version_ends_the_old_wait(work: WaitingWork, clock: ManualClock) -> None:
    back = HandBack()
    work.wait("a", 1, "A waits for the database.", back)
    clock.now += LOOK_INTERVAL_S
    work.pass_due(clock.now)

    work.again("a", 2)  # what lies there now is another file: no longer this wait
    work.pass_due(clock.now + 5 * LOOK_INTERVAL_S)

    assert back.calls == 1
    assert "a" not in work._entries


def test_a_close_during_a_pass_asks_no_further_room_question(
    clock: ManualClock, tmp_path: Path
) -> None:
    asked = []

    def reader(path: Path) -> _Usage:
        asked.append(path)
        if len(asked) == 1:
            work.close()  # the stop arrives while the first look is out
        return _Usage(10**12, 0, 10**9)

    work = WaitingWork(clock=clock, reader=reader)
    first, second = tmp_path / "first", tmp_path / "second"
    first.mkdir()
    second.mkdir()
    back_first, back_second = HandBack(), HandBack()
    work.wait("a", 1, "A waits for room.", back_first, room=RoomNeeded(first, 10, 0))
    work.wait("b", 1, "B waits for room.", back_second, room=RoomNeeded(second, 10, 0))

    work.pass_due(clock.now + LOOK_INTERVAL_S)

    assert len(asked) == 1
    assert back_first.calls == 0
    assert back_second.calls == 0

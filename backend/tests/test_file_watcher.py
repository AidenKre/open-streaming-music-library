from __future__ import annotations

import functools
import logging
import os
import stat
import threading
import time
from collections.abc import Callable, Iterator
from concurrent.futures import Future
from contextlib import AbstractContextManager
from pathlib import Path
from types import SimpleNamespace
from typing import TYPE_CHECKING, NoReturn, TypedDict, Unpack
from unittest.mock import MagicMock, patch

import pytest

import app.services.file_watcher as file_watcher
from app.services.file_watcher import FileWatcher, LookSignature
from app.services.import_outcome import EntryKey, FileSignature, ImportOutcome
from app.services.work_pool import WorkPool
from tests.conftest import ConfigureApp, VirtualWait, on_own_thread
from tests.manual_clock import ManualClock
from tests.observer_stand_in import InertObserver
from tests.rows import must
from tests.test_work_pool import _Clock as _PoolClock  # the pool's own injected clock

if TYPE_CHECKING:
    from app.services.work_pool import WorkLevel

# Every pool test runs on one core and on a large server.
POOL_SIZES = [1, 12]
# A look's clock above the mtime of every file a test makes.
_LATE_LOOK_CLOCK = 4_000_000_000.0
# The operator's line for a file the server cannot open for reading.
UNREADABLE_LINE = (
    "A file in an import folder cannot be opened for reading by the server, so it was "
    "not imported; it is looked at again when it changes."
)


class _StableOptions(TypedDict, total=False):
    timeout: int
    interval: float
    quiet_window: float | None
    wall_clock: Callable[[], float] | None


class _WatcherOptions(TypedDict, total=False):
    rescan_clock: Callable[[], float] | None
    follow_folder_links: bool
    owned_folders: Callable[[], set[str] | None] | None


class _WalkOptions(TypedDict, total=False):
    top_down: bool
    on_error: Callable[[OSError], object] | None
    follow_symlinks: bool


class TestFileWatcherLifecycle:
    def test_start_file_watcher__already_running__is_idempotent(self, tmp_path: Path) -> None:
        watcher = FileWatcher(
            tmp_path,
            lambda path: ImportOutcome.IMPORTED,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )

        observer = MagicMock()
        observer.is_alive.return_value = True

        with patch("app.services.file_watcher.Observer", return_value=observer) as Observer:
            watcher.start_file_watcher()
            watcher.start_file_watcher()

        Observer.assert_called_once()
        # On the import root and every folder below it: a user's folder is one level down.
        observer.schedule.assert_called_once_with(watcher, str(tmp_path), recursive=True)
        observer.start.assert_called_once()
        watcher.stop_file_watcher(timeout=5)  # the look it started ends too

    def test_start_file_watcher__existing_observer_dead__recreates_observer(
        self, tmp_path: Path
    ) -> None:
        watcher = FileWatcher(
            tmp_path,
            lambda path: ImportOutcome.IMPORTED,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )

        dead_observer = MagicMock()
        dead_observer.is_alive.return_value = False
        watcher.observer = dead_observer

        new_observer = MagicMock()
        new_observer.is_alive.return_value = True

        with patch("app.services.file_watcher.Observer", return_value=new_observer):
            watcher.start_file_watcher()

        assert watcher.observer is new_observer
        new_observer.schedule.assert_called_once()
        new_observer.start.assert_called_once()
        watcher.stop_file_watcher(timeout=5)  # the look it started ends too

    def test_stop_file_watcher__not_started__is_noop(self, tmp_path: Path) -> None:
        watcher = FileWatcher(
            tmp_path,
            lambda path: ImportOutcome.IMPORTED,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        watcher.stop_file_watcher()
        assert watcher.observer is None

    def test_stop_file_watcher__started__stops_and_clears_observer(self, tmp_path: Path) -> None:
        watcher = FileWatcher(
            tmp_path,
            lambda path: ImportOutcome.IMPORTED,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        observer = MagicMock()
        watcher.observer = observer

        watcher.stop_file_watcher()

        observer.stop.assert_called_once()
        observer.join.assert_called_once()
        assert watcher.observer is None


class TestCanOpenForRead:
    @pytest.mark.parametrize("content", [b"", b"hello"])
    def test_can_open_for_read__existing_file__returns_true(
        self, tmp_path: Path, content: bytes
    ) -> None:
        path = tmp_path / "file.bin"
        path.write_bytes(content)
        assert file_watcher.can_open_for_read(path) is True

    def test_can_open_for_read__missing_path__returns_false(self, tmp_path: Path) -> None:
        assert file_watcher.can_open_for_read(tmp_path / "missing.bin") is False

    def test_can_open_for_read__directory__returns_false(self, tmp_path: Path) -> None:
        d = tmp_path / "dir"
        d.mkdir()
        assert file_watcher.can_open_for_read(d) is False

    def test_can_open_for_read__open_raises__returns_false(self, tmp_path: Path) -> None:
        path = tmp_path / "file.bin"
        path.write_bytes(b"x")

        with patch("app.services.import_outcome.open", side_effect=PermissionError):
            assert file_watcher.can_open_for_read(path) is False


class TestWaitUntilStable:
    def test_wait_until_stable__stable_file__returns_its_signature(
        self, tmp_path: Path, virtual_stability: VirtualWait
    ) -> None:
        path = tmp_path / "stable.txt"
        path.write_text("stable")
        # The quiet window is passed (default 2 s); only the window counts.
        assert virtual_stability(
            path, timeout=1, interval=0.01, quiet_window=0.03, wall_clock=None
        ) == (file_watcher.file_signature(path))

    def test_wait_until_stable__file_keeps_changing_until_timeout__returns_none(
        self, tmp_path: Path, virtual_stability: VirtualWait
    ) -> None:
        """The timeout is longer than the quiet window, so
        only the writes keep the file from counting as stable (an unchanged
        file is stable here after 2 s, TestQuietWindow). The clock is virtual."""
        path = tmp_path / "changing.bin"
        path.write_bytes(b"initial")
        writes = []

        def write_at_each_poll(now: float) -> None:
            with open(path, "ab") as f:
                f.write(b"x")
            writes.append(now)

        assert (
            virtual_stability(
                path,
                timeout=10,
                interval=0.2,
                quiet_window=2.0,
                wall_clock=None,
                during=write_at_each_poll,
            )
            is None
        )

        assert writes[-1] >= 10  # it ran to the timeout
        assert len(writes) > 40  # the file changed on every poll
        assert path.stat().st_size == len(b"initial") + len(writes)

    def test_wait_until_stable__missing_file__returns_none(self, tmp_path: Path) -> None:
        assert (
            file_watcher.wait_until_stable(tmp_path / "missing.txt", timeout=0.05, interval=0.01)
            is None
        )

    def test_wait_until_stable__directory__returns_none(self, tmp_path: Path) -> None:
        d = tmp_path / "dir"
        d.mkdir()
        assert file_watcher.wait_until_stable(d, timeout=0.05, interval=0.01) is None

    def test_wait_until_stable__file_deleted_during_check__returns_none(
        self,
        tmp_path: Path,
        virtual_stability: VirtualWait,
    ) -> None:
        path = tmp_path / "maybe_deleted.txt"
        path.write_text("content")

        deleted = False

        def delete_at_the_first_poll(now: float) -> None:
            nonlocal deleted
            if not deleted:
                deleted = True
                path.unlink(missing_ok=True)

        assert (
            virtual_stability(
                path, timeout=1, interval=0.01, wall_clock=None, during=delete_at_the_first_poll
            )
            is None
        )
        assert deleted

    def test_wait_until_stable__permission_error_on_stat__returns_none(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "file.bin"
        path.write_bytes(b"x")

        real_stat = os.stat

        def denied(
            target: str | os.PathLike[str], *args: object, **kwargs: object
        ) -> os.stat_result:
            if os.fspath(target) == str(path):
                raise PermissionError(13, "denied")
            return real_stat(target, *args, **kwargs)

        with patch("app.services.file_watcher.os.stat", side_effect=denied):
            assert file_watcher.wait_until_stable(path, timeout=0.2, interval=0.01) is None


class TestWaitUntilReady:
    def test_wait_until_ready__stable_and_readable__returns_the_signature(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "file.bin"
        path.write_bytes(b"x")
        quiet = file_watcher.FileSignature(1, 2)

        with (
            patch("app.services.file_watcher.wait_until_stable", return_value=quiet),
            patch("app.services.file_watcher.can_open_for_read", return_value=True),
        ):
            assert file_watcher.wait_until_ready(path) == quiet

    def test_wait_until_ready__not_stable__returns_none(self, tmp_path: Path) -> None:
        path = tmp_path / "file.bin"
        path.write_bytes(b"x")

        with patch("app.services.file_watcher.wait_until_stable", return_value=None):
            assert file_watcher.wait_until_ready(path) is None

    def test_wait_until_ready__stable_but_not_readable__returns_none(self, tmp_path: Path) -> None:
        path = tmp_path / "file.bin"
        path.write_bytes(b"x")

        with (
            patch(
                "app.services.file_watcher.wait_until_stable",
                return_value=file_watcher.FileSignature(1, 2),
            ),
            patch("app.services.file_watcher.can_open_for_read", return_value=False),
        ):
            assert file_watcher.wait_until_ready(path) is None


class TestProcessFileAfterStable:
    def test_process_file_after_stable__ready__calls_callback_and_returns_true(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "ready.bin"
        path.write_bytes(b"x")

        on_file = MagicMock(return_value=True)
        watcher = FileWatcher(
            tmp_path,
            on_file,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )

        with patch("app.services.file_watcher.wait_until_ready", return_value=True):
            assert watcher.process_file_after_stable(path) is True

        on_file.assert_called_once_with(path)

    def test_process_file_after_stable__not_ready__does_not_call_callback_and_returns_false(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "not_ready.bin"
        path.write_bytes(b"x")

        on_file = MagicMock(return_value=True)
        watcher = FileWatcher(
            tmp_path,
            on_file,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )

        with patch("app.services.file_watcher.wait_until_ready", return_value=False):
            assert watcher.process_file_after_stable(path) is False

        on_file.assert_not_called()


class TestWaitingCount:
    """``waiting_count``: the files queued for an attempt and the files whose last attempt
    ended ``TOOL_UNAVAILABLE`` (an existing file of the same name could not be hashed for now),
    with the oldest one's wait start in monotonic seconds."""

    @staticmethod
    def _watcher(tmp_path: Path, answer: ImportOutcome | None) -> FileWatcher:
        return FileWatcher(
            tmp_path,
            MagicMock(return_value=answer),
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )

    @staticmethod
    def _attempt(watcher: FileWatcher, path: Path) -> None:
        with patch("app.services.file_watcher.wait_until_ready", return_value=True):
            watcher.process_file_after_stable(path)

    @staticmethod
    def _queue_only(watcher: FileWatcher, path: Path) -> None:
        """Queue ``path`` as a new file would be, without running the attempt."""
        with patch.object(watcher.executor, "submit"):
            watcher._submit_new(path)

    def test_a_watcher_with_nothing_queued_counts_nothing(self, tmp_path: Path) -> None:
        assert self._watcher(tmp_path, None).waiting_count() == (0, None)

    def test_a_queued_file_is_counted_from_its_queueing_and_the_oldest_gives_the_start(
        self, tmp_path: Path
    ) -> None:
        first, second = tmp_path / "a.flac", tmp_path / "b.flac"
        first.write_bytes(b"a")
        second.write_bytes(b"b")
        watcher = self._watcher(tmp_path, None)

        before = time.monotonic()
        self._queue_only(watcher, first)
        between = time.monotonic()
        self._queue_only(watcher, second)

        count, oldest = watcher.waiting_count()
        assert count == 2
        assert before <= must(oldest) <= between

    def test_a_file_deferred_with_tool_unavailable_keeps_counting_from_its_first_wait(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "taken.flac"
        path.write_bytes(b"x")
        watcher = self._watcher(tmp_path, ImportOutcome.TOOL_UNAVAILABLE)
        self._queue_only(watcher, path)
        _, queued_at = watcher.waiting_count()

        self._attempt(watcher, path)
        assert watcher.waiting_count() == (1, queued_at)

        # Fed again by a later event: still the one file, still waiting since the first time.
        self._queue_only(watcher, path)
        self._attempt(watcher, path)
        assert watcher.waiting_count() == (1, queued_at)

    @staticmethod
    def _at(seconds: float) -> AbstractContextManager[object]:
        """The watcher's monotonic clock reads ``seconds`` (its module's own ``time`` only)."""
        return patch.object(
            file_watcher, "time", MagicMock(monotonic=MagicMock(return_value=seconds))
        )

    def test_a_deferred_file_that_is_deleted_leaves_the_record(self, tmp_path: Path) -> None:
        from watchdog.events import FileDeletedEvent

        path = tmp_path / "taken.flac"
        path.write_bytes(b"x")
        watcher = self._watcher(tmp_path, ImportOutcome.TOOL_UNAVAILABLE)
        with self._at(1000.0):
            self._queue_only(watcher, path)
        self._attempt(watcher, path)
        assert watcher.waiting_count() == (1, 1000.0)

        path.unlink()
        watcher.on_deleted(FileDeletedEvent(os.fsencode(path)))

        assert dict(watcher._waiting) == {}

    def test_a_deferred_file_deleted_during_its_attempt_leaves_the_record(
        self, tmp_path: Path
    ) -> None:
        """Its delete event meets the path still in flight; the attempt that then ends
        TOOL_UNAVAILABLE for a file that is gone ends the record, so the count drops without
        a restart."""
        from watchdog.events import FileDeletedEvent

        path = tmp_path / "taken.flac"
        path.write_bytes(b"x")
        watcher = self._watcher(tmp_path, None)

        def deleted_during_the_attempt(p: Path) -> ImportOutcome:
            p.unlink()
            watcher.on_deleted(FileDeletedEvent(os.fsencode(p)))
            return ImportOutcome.TOOL_UNAVAILABLE

        watcher.on_file.side_effect = deleted_during_the_attempt
        self._queue_only(watcher, path)
        self._attempt(watcher, path)

        assert watcher.waiting_count() == (0, None)

    def test_a_new_file_at_the_name_of_a_deferred_one_waits_since_its_own_arrival(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "taken.flac"
        path.write_bytes(b"x")
        watcher = self._watcher(tmp_path, ImportOutcome.TOOL_UNAVAILABLE)
        with self._at(1000.0):
            self._queue_only(watcher, path)
        self._attempt(watcher, path)

        # A week later another file takes the name (the old one's delete was never seen).
        newer = tmp_path / "newer.part"
        newer.write_bytes(b"y")
        os.replace(newer, path)
        week_later = 1000.0 + 7 * 24 * 3600
        with self._at(week_later):
            self._queue_only(watcher, path)

        assert watcher.waiting_count() == (1, week_later)

    def test_a_deferred_file_still_there_keeps_its_first_time_across_retries(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "taken.flac"
        path.write_bytes(b"x")
        watcher = self._watcher(tmp_path, ImportOutcome.TOOL_UNAVAILABLE)
        with self._at(1000.0):
            self._queue_only(watcher, path)
        self._attempt(watcher, path)

        for retried_at in (2000.0, 1000.0 + 7 * 24 * 3600):
            with self._at(retried_at):
                self._queue_only(watcher, path)
            self._attempt(watcher, path)
            assert watcher.waiting_count() == (1, 1000.0)

    def test_a_deferred_file_stops_counting_when_a_later_attempt_ends_otherwise(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "taken.flac"
        path.write_bytes(b"x")
        watcher = self._watcher(tmp_path, ImportOutcome.TOOL_UNAVAILABLE)
        self._queue_only(watcher, path)
        self._attempt(watcher, path)
        assert watcher.waiting_count()[0] == 1

        watcher.on_file.return_value = ImportOutcome.IMPORTED
        self._queue_only(watcher, path)
        self._attempt(watcher, path)

        assert watcher.waiting_count() == (0, None)

    def test_a_deferred_file_removed_without_a_delete_event_stays_counted(
        self, tmp_path: Path
    ) -> None:
        """The count reads the record only (no look at the folder per file): a file removed
        by hand whose delete event was never seen stays counted until its record ends."""
        path = tmp_path / "taken.flac"
        path.write_bytes(b"x")
        watcher = self._watcher(tmp_path, ImportOutcome.TOOL_UNAVAILABLE)
        self._queue_only(watcher, path)
        self._attempt(watcher, path)
        path.unlink()

        assert watcher.waiting_count()[0] == 1

    def test_a_deferred_file_found_gone_when_handed_back_leaves_the_record(
        self, tmp_path: Path
    ) -> None:
        """Its delete event was never seen; the waiting list hands it back, finds it gone,
        and the record ends there."""
        path = tmp_path / "taken.flac"
        path.write_bytes(b"x")
        watcher = FileWatcher(
            tmp_path,
            MagicMock(return_value=ImportOutcome.TOOL_UNAVAILABLE),
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
            waiting_work=MagicMock(),
        )
        self._queue_only(watcher, path)
        self._attempt(watcher, path)
        assert watcher.waiting_count()[0] == 1
        version = file_watcher.file_signature(path)
        path.unlink()

        watcher._feed_waiting(path, version)

        assert watcher.waiting_count() == (0, None)

    def test_a_deferred_file_renamed_in_the_folder_leaves_the_record_under_its_old_name(
        self, tmp_path: Path
    ) -> None:
        from watchdog.events import FileMovedEvent

        old, new = tmp_path / "taken.flac", tmp_path / "renamed.flac"
        old.write_bytes(b"x")
        watcher = self._watcher(tmp_path, ImportOutcome.TOOL_UNAVAILABLE)
        self._queue_only(watcher, old)
        self._attempt(watcher, old)
        assert watcher.waiting_count()[0] == 1
        os.replace(old, new)

        with patch.object(watcher.executor, "submit"):
            watcher.on_moved(FileMovedEvent(os.fsencode(old), os.fsencode(new)))
        watcher.on_file.return_value = ImportOutcome.IMPORTED
        self._attempt(watcher, new)

        assert watcher.waiting_count() == (0, None)

    def test_waiting_count_stats_at_most_a_bounded_number_of_paths(self, tmp_path: Path) -> None:
        """A drop of many files: the monitor's count looks at no waiting path in the folder."""
        watcher = self._watcher(tmp_path, None)
        watcher._waiting.update({tmp_path / f"{i}.flac": (1000.0 + i, None) for i in range(10_000)})
        looks: list[str | os.PathLike[str]] = []

        def counting_lexists(path: str | os.PathLike[str]) -> bool:
            looks.append(path)
            return True

        with patch("app.services.file_watcher.os.path.lexists", side_effect=counting_lexists):
            assert watcher.waiting_count() == (10_000, 1000.0)

        assert looks == []

    @pytest.mark.parametrize(
        "answer",
        [
            ImportOutcome.REFUSED,
            ImportOutcome.DUPLICATE,
            ImportOutcome.FAILS_CHECK,
            None,
        ],
    )
    def test_a_file_left_in_place_for_another_reason_is_not_counted(
        self, tmp_path: Path, answer: ImportOutcome | None
    ) -> None:
        path = tmp_path / "left.flac"
        path.write_bytes(b"x")
        watcher = self._watcher(tmp_path, answer)
        self._queue_only(watcher, path)
        assert watcher.waiting_count()[0] == 1

        self._attempt(watcher, path)

        assert watcher.waiting_count() == (0, None)

    def test_a_stopped_watcher_counts_nothing(self, tmp_path: Path) -> None:
        path = tmp_path / "a.flac"
        path.write_bytes(b"x")
        watcher = self._watcher(tmp_path, ImportOutcome.TOOL_UNAVAILABLE)
        self._queue_only(watcher, path)
        self._attempt(watcher, path)
        assert watcher.waiting_count()[0] == 1

        watcher.stop_file_watcher()

        assert watcher.waiting_count() == (0, None)

    @staticmethod
    def _watched_record(watcher: FileWatcher) -> list[tuple[str, bool, bool]]:
        """Replace the record with one that notes, for every read or change, the thread that
        made it, whether it changed the record and whether the record's lock was held."""
        notes: list[tuple[str, bool, bool]] = []
        lock = watcher._waiting_lock

        class _Record(dict):
            pass

        def noting(name: str, changes: bool) -> Callable[..., object]:
            method = getattr(dict, name)

            def call(self: dict, *args: object, **kwargs: object) -> object:
                notes.append((threading.current_thread().name, changes, lock.locked()))
                return method(self, *args, **kwargs)

            return call

        for name, changes in [
            ("items", False),
            ("keys", False),
            ("values", False),
            ("copy", False),
            ("__iter__", False),
            ("__getitem__", False),
            ("get", False),
            ("setdefault", True),
            ("pop", True),
            ("popitem", True),
            ("clear", True),
            ("__setitem__", True),
            ("__delitem__", True),
            ("update", True),
        ]:
            setattr(_Record, name, noting(name, changes))
        watcher._waiting = _Record(watcher._waiting)
        return notes

    def test_a_count_from_another_thread_never_raises_and_never_changes_the_record(
        self, tmp_path: Path
    ) -> None:
        # A file deferred and then removed from the folder (no event seen): counted, and the
        # count leaves it be.
        gone = tmp_path / "gone.flac"
        gone.write_bytes(b"x")
        watcher = self._watcher(tmp_path, ImportOutcome.TOOL_UNAVAILABLE)
        self._queue_only(watcher, gone)
        self._attempt(watcher, gone)
        gone.unlink()
        before = dict(watcher._waiting)
        assert watcher.waiting_count()[0] == 1
        assert dict(watcher._waiting) == before

        watcher.on_file.return_value = ImportOutcome.IMPORTED
        notes = self._watched_record(watcher)
        paths = [tmp_path / f"{n}.flac" for n in range(40)]
        for path in paths:
            path.write_bytes(b"x")
        done = threading.Event()
        raised: list[Exception] = []

        def count_until_done() -> None:
            while not done.is_set():
                try:
                    watcher.waiting_count()
                # Reason: the exception is the test's finding, not the thread's
                except Exception as exc:  # noqa: BLE001
                    raised.append(exc)
                    return

        counter = threading.Thread(target=count_until_done, name="counter")
        with patch("app.services.file_watcher.wait_until_ready", return_value=True):
            counter.start()
            for path in paths:
                watcher._submit_new(path)
            watcher.executor.shutdown(wait=True)
            done.set()
            counter.join()

        assert raised == []
        assert any(thread == "counter" for thread, _, _ in notes)
        assert [n for n in notes if n[0] == "counter" and n[1]] == []
        assert [n for n in notes if not n[2]] == []
        assert dict(watcher._waiting) == before

    def test_after_every_file_has_finished_the_record_is_empty_without_a_count(
        self, tmp_path: Path
    ) -> None:
        watcher = self._watcher(tmp_path, ImportOutcome.IMPORTED)
        paths = [tmp_path / f"{n}.flac" for n in range(20)]
        for path in paths:
            path.write_bytes(b"x")

        with (
            patch.object(FileWatcher, "waiting_count", side_effect=AssertionError("counted")),
            patch("app.services.file_watcher.wait_until_ready", return_value=True),
        ):
            for path in paths:
                watcher._submit_new(path)
            watcher.executor.shutdown(wait=True)

        assert watcher.on_file.call_count == len(paths)
        assert dict(watcher._waiting) == {}


class TestHandleNewFileReturnsTheOutcome:
    def test_handle_new_file_returns_what_the_callback_answered(self, tmp_path: Path) -> None:
        path = tmp_path / "song.mp3"
        path.write_bytes(b"x")
        for answer in (ImportOutcome.IMPORTED, ImportOutcome.DUPLICATE, None):
            watcher = FileWatcher(
                tmp_path,
                MagicMock(return_value=answer),
                pool=None,
                threads=8,
                quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
                poll_s=0.2,
            )

            assert watcher.handle_new_file(path) is answer

    def test_a_file_that_is_not_imported_writes_one_line_and_the_watcher_none(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.ingestion import Ingestor, IngestorContext

        root = tmp_path / "import"
        root.mkdir()
        path = root / "song.mp3"
        path.write_bytes(b"x")
        ingestor = Ingestor(
            IngestorContext(
                workspace_dir=tmp_path / "workspace",
                organize_function=lambda p: ImportOutcome.DUPLICATE,
            )
        )
        watcher = FileWatcher(
            root,
            functools.partial(ingestor.ingest, imported_dir=root / ".imported"),
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )

        with (
            patch("app.services.ingestion.does_music_pass_quick_check", return_value=True),
            caplog.at_level(logging.DEBUG),
        ):
            outcome = watcher.handle_new_file(path)

        assert outcome is ImportOutcome.DUPLICATE
        lines = [r for r in caplog.records if r.levelno >= logging.INFO]
        assert [r.name for r in lines] == ["app.services.ingestion"]
        assert "was moved to .imported/" in lines[0].getMessage()


class TestALooseFileTakesOneBulkSlot:
    """A loose file waits out its quiet window holding nothing, then takes one
    bulk slot around its import, with the tool options set for it."""

    @staticmethod
    def _pool(hard_max: int) -> WorkPool:
        from app.services.work_pool import WorkPool

        return WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())

    def _watcher(
        self,
        tmp_path: Path,
        on_file: Callable[[Path], ImportOutcome | None],
        pool: WorkPool | None,
    ) -> FileWatcher:
        return FileWatcher(
            tmp_path,
            on_file,
            pool=pool,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_no_slot_is_held_during_the_quiet_window(self, tmp_path: Path, hard_max: int) -> None:
        path = tmp_path / "song.mp3"
        path.write_bytes(b"x")
        pool = self._pool(hard_max)
        running_while_waiting = []
        running_while_importing = []

        def wait(p: Path, **kwargs: object) -> FileSignature | None:
            running_while_waiting.append(pool.running)
            return file_watcher.file_signature(p)

        def on_file(p: Path) -> ImportOutcome:
            running_while_importing.append(pool.running)
            return ImportOutcome.IMPORTED

        watcher = self._watcher(tmp_path, on_file, pool)
        with patch("app.services.file_watcher.wait_until_ready", side_effect=wait):
            assert watcher.process_file_after_stable(path) is True

        assert running_while_waiting == [0]
        assert running_while_importing == [1]
        assert pool.running == 0

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_the_slot_is_held_around_the_import_and_reaches_the_probe_and_the_hash(
        self, tmp_path: Path, hard_max: int
    ) -> None:
        from app.services import audio_identity, ingestion, metadata
        from app.services.pipeline import make_pipeline
        from app.services.work_pool import WorkLevel

        path = tmp_path / "song.mp3"
        path.write_bytes(b"x")
        pool = self._pool(hard_max)
        organizer, _ = make_pipeline(
            {"id": 1, "library_folder": "u1"},
            database=MagicMock(),
            cover_art_manager=MagicMock(),
            music_library_dir=tmp_path / "music",
            workspace_root=tmp_path / "workspace",
        )
        seen = {}

        def quick_check(p: Path, timeout: float | None = None) -> bool:
            with metadata.probe_registration() as options:
                seen["probe"] = options
            return True

        def compute(p: Path, codec_hint: str, **kwargs: object) -> None:
            seen["hash"] = kwargs["options"]

        def on_file(p: Path) -> ImportOutcome:
            seen["running"] = pool.running
            ingestion.does_music_pass_quick_check(p)
            must(organizer.ctx.compute_identity)(p, "mp3")
            return ImportOutcome.IMPORTED

        watcher = self._watcher(tmp_path, on_file, pool)
        with (
            patch(
                "app.services.file_watcher.wait_until_ready",
                side_effect=lambda p, **kw: file_watcher.file_signature(p),
            ),
            patch.object(ingestion, "does_music_pass_quick_check", side_effect=quick_check),
            patch.object(audio_identity, "compute_identity", side_effect=compute),
        ):
            assert watcher.process_file_after_stable(path) is True

        assert seen["running"] == 1
        slot = seen["probe"].held
        assert slot is not None and slot.level is WorkLevel.BULK and slot.source == "import_folder"
        assert seen["probe"].low_priority is True
        assert seen["hash"].held is slot
        assert seen["hash"].low_priority is True
        assert slot.released
        assert pool.running == 0

    def test_a_stop_while_waiting_for_the_slot_forgets_the_path_and_handles_nothing(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "song.mp3"
        path.write_bytes(b"x")
        stop = threading.Event()
        asked = []

        def acquire(
            level: WorkLevel,
            *,
            source: str,
            should_stop: Callable[[], bool],
            **kwargs: object,
        ) -> None:
            asked.append((level, source))
            stop.set()
            assert should_stop()

        pool = MagicMock(spec=WorkPool)
        pool.acquire.side_effect = acquire
        on_file = MagicMock(return_value=ImportOutcome.IMPORTED)
        watcher = FileWatcher(
            tmp_path,
            on_file,
            stop_event=stop,
            pool=pool,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        watcher.processed.add(path)  # as _submit_new leaves it for the worker
        with patch("app.services.file_watcher.wait_until_ready", return_value=True):
            assert watcher.process_file_after_stable(path) is False

        assert asked == [("bulk", "import_folder")]
        on_file.assert_not_called()
        assert path not in watcher.processed

    def test_a_file_changed_after_the_window_last_looked_goes_through_the_window_again(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "song.mp3"
        path.write_bytes(b"x" * 10)
        pool = self._pool(1)
        opened = []
        imported = []

        def can_open(p: Path) -> bool:
            opened.append(p)
            if len(opened) == 1:  # after the window's last look, before the slot is asked for
                with open(p, "ab") as f:
                    f.write(b"y" * 10)
            return True

        def on_file(p: Path) -> ImportOutcome:
            imported.append(p.stat().st_size)
            return ImportOutcome.IMPORTED

        watcher = FileWatcher(
            tmp_path, on_file, pool=pool, threads=8, quiet_window_s=0, poll_s=0.001
        )
        with patch("app.services.file_watcher.can_open_for_read", side_effect=can_open):
            assert watcher.process_file_after_stable(path) is True

        assert len(opened) == 2  # the window ran a second time
        assert imported == [20]  # and the file was imported as it ended up
        assert pool.running == 0

    def test_without_a_pool_nothing_is_acquired(self, tmp_path: Path) -> None:
        from app.services import metadata

        path = tmp_path / "song.mp3"
        path.write_bytes(b"x")
        seen = []

        def on_file(p: Path) -> ImportOutcome:
            with metadata.probe_registration() as options:
                seen.append(options.held)
            return ImportOutcome.IMPORTED

        watcher = self._watcher(tmp_path, on_file, None)
        with patch("app.services.file_watcher.wait_until_ready", return_value=True):
            assert watcher.process_file_after_stable(path) is True

        assert seen == [None]


class TestOnCreated:
    def test_on_created__directory_event__ignored(self, tmp_path: Path) -> None:
        watcher = FileWatcher(
            tmp_path,
            lambda path: ImportOutcome.IMPORTED,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        event = MagicMock()
        event.is_directory = True
        event.src_path = "/some/directory"

        with patch.object(watcher.executor, "submit") as submit:
            watcher.on_created(event)

        submit.assert_not_called()
        assert watcher.processed == set()

    def test_on_created__already_processed_path__ignored(self, tmp_path: Path) -> None:
        watcher = FileWatcher(
            tmp_path,
            lambda path: ImportOutcome.IMPORTED,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        already = Path("/some/file.txt")
        watcher.processed.add(already)

        event = MagicMock()
        event.is_directory = False
        event.src_path = str(already)

        with patch.object(watcher.executor, "submit") as submit:
            watcher.on_created(event)

        submit.assert_not_called()
        assert watcher.processed == {already}

    def test_on_created__new_file__scheduled_and_marked_processed(self, tmp_path: Path) -> None:
        watcher = FileWatcher(
            tmp_path,
            lambda path: ImportOutcome.IMPORTED,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )

        event = MagicMock()
        event.is_directory = False
        event.src_path = "/some/new_file.mp3"
        expected_path = Path(event.src_path)

        with patch.object(watcher.executor, "submit") as submit:
            watcher.on_created(event)

        assert expected_path in watcher.processed
        submit.assert_called_once()
        assert submit.call_args[0][0] == watcher.process_file_after_stable
        assert submit.call_args[0][1] == expected_path


class TestStopDrainsTheExecutor:
    """Stopping the watcher also stops its ingest work.

    Queued work is cancelled, a running ingest is waited for (bounded and
    logged), and a file still waiting to become stable is never handled once
    the watcher is stopping. ``shutdown_event`` releases the instance lock
    only after this returns, so no ingest outlives the lock."""

    @staticmethod
    def _alive(watcher: FileWatcher) -> list[threading.Thread]:
        return [t for t in watcher.executor._threads if t.is_alive()]

    def test_stop_waits_for_a_running_ingest_and_leaves_no_thread(self, tmp_path: Path) -> None:
        import threading

        started, proceed, handled = threading.Event(), threading.Event(), []

        def on_file(path: Path) -> bool:
            started.set()
            assert proceed.wait(5)
            handled.append(path)
            return True

        real_wait, drained, drain_waits = file_watcher.wait, threading.Event(), []

        def recording_wait(
            pending: set[Future[object]], timeout: float | None = None
        ) -> tuple[set[Future[object]], set[Future[object]]]:
            drain_waits.append((set(pending), timeout))
            drained.set()
            return real_wait(pending, timeout=timeout)

        watcher = FileWatcher(
            tmp_path,
            on_file,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        path = tmp_path / "song.mp3"
        with (
            patch("app.services.file_watcher.wait_until_ready", return_value=True),
            patch.object(file_watcher, "wait", recording_wait),
        ):
            watcher._submit_new(path)
            assert started.wait(5)
            running = set(watcher._futures)
            stopper = threading.Thread(target=watcher.stop_file_watcher)
            stopper.start()
            try:
                assert drained.wait(5), "stop never waited for the running ingest"
                [(pending, bound)] = drain_waits
                assert pending == running and len(running) == 1
                assert bound is not None and 0 < bound <= 30.0
                assert stopper.is_alive()  # stop is still waiting for the ingest
            finally:
                proceed.set()
            stopper.join(5)

        assert not stopper.is_alive()
        assert handled == [path]
        assert self._alive(watcher) == []

    def test_stop_cancels_work_that_has_not_started(self, tmp_path: Path) -> None:
        import threading

        running, proceed, handled = threading.Semaphore(0), threading.Event(), []

        def on_file(path: Path) -> bool:
            running.release()
            assert proceed.wait(5)
            handled.append(path)
            return True

        watcher = FileWatcher(
            tmp_path,
            on_file,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        paths = [tmp_path / f"{i:02d}.mp3" for i in range(12)]
        with patch("app.services.file_watcher.wait_until_ready", return_value=True) as ready:
            for path in paths:
                watcher._submit_new(path)
            futures = list(watcher._futures)
            # The pool runs exactly max_workers at once; each blocks on `proceed`,
            # so wait for precisely that many starts (no negative-window wait).
            started = watcher.executor._max_workers
            cancelled = threading.Semaphore(0)
            for future in futures:
                future.add_done_callback(lambda done: done.cancelled() and cancelled.release())
            try:
                for _ in range(started):
                    assert running.acquire(timeout=5)
                assert 0 < started < len(paths)
                stopper = threading.Thread(target=watcher.stop_file_watcher)
                stopper.start()
                # Stop cancels every queued item while the running ones still work
                # (the stopping flag alone would also keep them from importing, so
                # the cancellation itself is what is checked).
                for _ in range(len(paths) - started):
                    assert cancelled.acquire(timeout=5), "stop left queued work in the pool"
            finally:
                proceed.set()
            stopper.join(5)

        assert not stopper.is_alive()
        assert sum(f.cancelled() for f in futures) == len(paths) - started
        assert len(handled) == started
        assert ready.call_count == started  # queued items never began their wait
        assert self._alive(watcher) == []

    def test_an_observer_that_does_not_end_does_not_hold_the_stop_past_its_timeout(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        import logging

        clock = ManualClock(now=1000.0)
        monkeypatch.setattr(
            file_watcher, "time", SimpleNamespace(monotonic=clock.monotonic, sleep=time.sleep)
        )
        joins: list[float | None] = []

        class StuckObserver:
            def stop(self) -> None:
                pass

            def join(self, timeout: float | None = None) -> None:
                joins.append(timeout)
                # It uses its whole bound and still runs (a join with no bound
                # is recorded and fails the test below).
                if timeout is not None:
                    clock.advance(timeout)

            def is_alive(self) -> bool:
                return True

        watcher = FileWatcher(
            tmp_path,
            MagicMock(return_value=True),
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        watcher.observer = StuckObserver()
        started = clock.now
        with caplog.at_level(logging.WARNING):
            file_watcher.stop_watchers([watcher], timeout=0.3)
        elapsed = clock.now - started

        assert joins and joins[0] is not None and joins[0] <= 0.3
        assert joins == [pytest.approx(0.3)]
        assert elapsed < 2
        assert elapsed == pytest.approx(0.3)
        assert "observer" in caplog.text.lower()
        assert self._alive(watcher) == []

    def test_a_file_that_becomes_ready_after_stop_is_not_handled(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        import logging
        import threading

        waiting, ready = threading.Event(), threading.Event()
        on_file = MagicMock(return_value=True)

        def slow_ready(path: Path, **kw: object) -> bool:
            waiting.set()
            assert ready.wait(5)
            return True

        real_wait, drain_waits = file_watcher.wait, []

        def recording_wait(
            pending: set[Future[object]], timeout: float | None = None
        ) -> tuple[set[Future[object]], set[Future[object]]]:
            drain_waits.append((set(pending), timeout))
            return real_wait(pending, timeout=timeout)

        watcher = FileWatcher(
            tmp_path,
            on_file,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        with (
            patch("app.services.file_watcher.wait_until_ready", side_effect=slow_ready),
            patch.object(file_watcher, "wait", recording_wait),
        ):
            try:
                watcher._submit_new(tmp_path / "song.mp3")
                assert waiting.wait(5)
                running = set(watcher._futures)
                with caplog.at_level(logging.WARNING):
                    watcher.stop_file_watcher(timeout=0)  # no budget: returns while it waits
                assert drain_waits == [(running, 0.0)] and len(running) == 1
                assert "still running" in caplog.text
            finally:
                ready.set()
            watcher.executor.shutdown(wait=True)

        on_file.assert_not_called()


class _FakeClock(ManualClock):
    """A monotonic clock that only moves when the code under test sleeps.
    ``events`` maps a time to a callback run once the clock reaches it (a
    writer appending, a touch)."""

    def __init__(self, events: dict[float, Callable[[], object]] | None = None) -> None:
        super().__init__(now=0.0)
        self.events = sorted((events or {}).items())

    def advance(self, seconds: float) -> None:
        self.now = round(self.now + seconds, 6)

    def sleep(self, seconds: float) -> None:
        self.advance(seconds)
        while self.events and self.events[0][0] <= self.now:
            _, action = self.events.pop(0)
            action()


class TestQuietWindow:
    """A file counts as complete only after about 2 s with its size and
    modification time unchanged, so a copy that pauses for longer than one poll
    is not taken mid-copy. The clock and the interval are injected; nothing
    really sleeps."""

    @staticmethod
    def _wait(
        path: Path, clock: _FakeClock, **kwargs: Unpack[_StableOptions]
    ) -> FileSignature | None:
        with patch("app.services.file_watcher.time.sleep", side_effect=clock.sleep):
            return file_watcher.wait_until_stable(path, clock=clock, **kwargs)

    def test_the_window_is_two_seconds(self) -> None:
        assert file_watcher.STABILITY_QUIET_WINDOW_S == 2.0

    def test_an_unchanged_file_is_stable_only_after_the_whole_window(self, tmp_path: Path) -> None:
        path = tmp_path / "a.flac"
        path.write_bytes(b"x" * 10)
        clock = _FakeClock()

        assert self._wait(path, clock, timeout=60, interval=0.2) == file_watcher.file_signature(
            path
        )

        assert 2.0 <= clock.now <= 2.2 + 1e-9

    def test_wait_until_stable__file_older_than_the_window__returns_after_two_looks(
        self, tmp_path: Path
    ) -> None:
        """A file untouched for longer than the window (an old file the scan finds) has no
        window left to wait: two looks that agree are enough. The wall clock is injected."""
        path = tmp_path / "a.flac"
        path.write_bytes(b"x" * 10)
        mtime = path.stat().st_mtime_ns / 1e9
        clock = _FakeClock()
        looks: list[str | os.PathLike[str]] = []
        real_stat = os.stat

        def counting_stat(
            p: str | os.PathLike[str], *args: object, **kwargs: object
        ) -> os.stat_result:
            looks.append(p)
            return real_stat(p, *args, **kwargs)

        expected = file_watcher.file_signature(path)
        with patch("app.services.file_watcher.os.stat", side_effect=counting_stat):
            assert (
                self._wait(path, clock, timeout=60, interval=0.2, wall_clock=lambda: mtime + 3600)
                == expected
            )

        assert len(looks) <= 2
        assert clock.now < 2.0

    def test_a_file_written_just_now_still_waits_the_whole_window(self, tmp_path: Path) -> None:
        """Unchanged size alone is no proof: a file whose modification time is now waits the
        whole window (a slow copy that paused)."""
        path = tmp_path / "a.flac"
        path.write_bytes(b"x" * 10)
        mtime = path.stat().st_mtime_ns / 1e9
        clock = _FakeClock()

        assert self._wait(
            path, clock, timeout=60, interval=0.2, wall_clock=lambda: mtime
        ) == file_watcher.file_signature(path)

        assert 2.0 <= clock.now <= 2.2 + 1e-9

    @staticmethod
    def _attempt_fed_by(
        tmp_path: Path,
        monkeypatch: pytest.MonkeyPatch,
        feed: Callable[[FileWatcher, Path], object],
    ) -> _FakeClock:
        """A file last changed an hour ago (by the injected wall clock) is fed to a watcher by
        ``feed``; its one queued attempt runs on the fake clock. Returns the clock."""
        from concurrent.futures import Future

        root = tmp_path / "import"
        root.mkdir()
        path = root / "a.flac"
        path.write_bytes(b"x" * 10)
        mtime = path.stat().st_mtime_ns / 1e9
        clock = _FakeClock()

        class _StopOnTheFakeClock(threading.Event):
            def wait(self, timeout: float | None = None) -> bool:
                if not self.is_set():
                    clock.sleep(must(timeout))
                return self.is_set()

        on_file = MagicMock(return_value=ImportOutcome.IMPORTED)
        watcher = FileWatcher(
            root,
            on_file,
            stop_event=_StopOnTheFakeClock(),
            pool=None,
            threads=1,
            quiet_window_s=2.0,
            poll_s=0.2,
        )
        queued = []

        def submit(fn: Callable[..., object], *args: object, **kwargs: object) -> Future[None]:
            queued.append((fn, args, kwargs))
            done: Future[None] = Future()
            done.set_result(None)
            return done

        monkeypatch.setattr(watcher.executor, "submit", submit)
        monkeypatch.setattr(
            file_watcher,
            "wait_until_stable",
            functools.partial(
                file_watcher.wait_until_stable, clock=clock, wall_clock=lambda: mtime + 3600
            ),
        )
        feed(watcher, path)
        assert len(queued) == 1
        fn, args, kwargs = queued.pop()

        assert fn(*args, **kwargs) is True

        on_file.assert_called_once_with(path)
        return clock

    def test_a_file_that_appears_by_event_waits_the_window_even_when_its_mtime_is_old(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A copy tool may set an old time before the content is complete, and a share's clock
        may differ from ours: a file an event announces waits the whole window."""
        from watchdog.events import FileCreatedEvent

        clock = self._attempt_fed_by(
            tmp_path,
            monkeypatch,
            lambda watcher, path: watcher.on_created(FileCreatedEvent(str(path))),
        )

        assert 2.0 <= clock.now <= 2.2 + 1e-9

    def test_an_old_file_the_start_up_scan_finds_skips_the_window(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        clock = self._attempt_fed_by(
            tmp_path, monkeypatch, lambda watcher, path: watcher.scan_existing()
        )

        assert clock.now < 2.0

    def test_a_copy_that_pauses_longer_than_a_poll_is_not_taken_mid_copy(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "a.flac"
        path.write_bytes(b"x" * 10)

        def append() -> None:
            with open(path, "ab") as f:
                f.write(b"y" * 10)

        # Chunks with 1 s pauses.
        clock = _FakeClock({1.0: append, 2.0: append, 3.0: append})

        assert self._wait(path, clock, timeout=60, interval=0.2) == file_watcher.file_signature(
            path
        )

        assert path.stat().st_size == 40
        assert clock.now >= 3.0 + 2.0

    def test_a_modification_time_change_alone_restarts_the_window(self, tmp_path: Path) -> None:
        path = tmp_path / "a.flac"
        path.write_bytes(b"x" * 10)
        start_ns = path.stat().st_mtime_ns

        def touch() -> None:
            os.utime(path, ns=(start_ns + 5_000_000, start_ns + 5_000_000))

        clock = _FakeClock({1.5: touch})

        assert self._wait(path, clock, timeout=60, interval=0.2) == file_watcher.file_signature(
            path
        )

        assert path.stat().st_size == 10
        assert clock.now >= 1.5 + 2.0

    def test_a_file_that_never_goes_quiet_times_out(self, tmp_path: Path) -> None:
        path = tmp_path / "a.flac"
        path.write_bytes(b"x")

        def append() -> None:
            with open(path, "ab") as f:
                f.write(b"y")

        clock = _FakeClock({t / 10: append for t in range(1, 200, 5)})

        assert self._wait(path, clock, timeout=10, interval=0.2) is None

    def test_the_window_is_injectable(self, tmp_path: Path) -> None:
        path = tmp_path / "a.flac"
        path.write_bytes(b"x")
        clock = _FakeClock()

        assert self._wait(
            path, clock, timeout=60, interval=0.1, quiet_window=0.5
        ) == file_watcher.file_signature(path)

        assert 0.5 <= clock.now <= 0.6 + 1e-9

    def test_the_stop_flag_ends_the_wait_at_once(self, tmp_path: Path) -> None:
        path = tmp_path / "a.flac"
        path.write_bytes(b"x")
        stop = threading.Event()
        stop.set()
        clock = _FakeClock()

        assert file_watcher.wait_until_stable(path, interval=0.2, stop=stop, clock=clock) is None

        assert clock.now == 0.0

    def test_a_stop_during_the_wait_ends_it(self, tmp_path: Path) -> None:
        """The watcher's stop flag interrupts a file still in its quiet
        window: the wait does not run to the end of the window."""
        path = tmp_path / "a.flac"
        path.write_bytes(b"x")
        clock = _FakeClock()
        waits = []

        class _Stop(threading.Event):
            def wait(self, timeout: float | None = None) -> bool:
                waits.append(must(timeout))
                clock.sleep(must(timeout))
                if clock.now >= 1.0:
                    self.set()
                return self.is_set()

        assert file_watcher.wait_until_stable(path, interval=0.2, stop=_Stop(), clock=clock) is None

        assert waits and all(w == 0.2 for w in waits)
        assert clock.now < 2.0

    def test_the_watcher_passes_its_stop_flag_to_the_wait(self, tmp_path: Path) -> None:
        path = tmp_path / "a.flac"
        path.write_bytes(b"x")
        watcher = file_watcher.FileWatcher(
            import_dir=tmp_path,
            on_file=MagicMock(),
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        seen = {}

        def ready(p: Path, *, stop: threading.Event | None = None, **kw: object) -> bool:
            seen["stop"] = stop
            return False

        with patch("app.services.file_watcher.wait_until_ready", side_effect=ready):
            watcher.process_file_after_stable(path)

        assert seen["stop"] is watcher._stopping

    def test_the_watcher_uses_the_thread_count_window_and_poll_it_is_given(
        self, tmp_path: Path
    ) -> None:
        path = tmp_path / "a.flac"
        path.write_bytes(b"x")
        watcher = file_watcher.FileWatcher(
            import_dir=tmp_path,
            on_file=MagicMock(),
            pool=None,
            threads=2,
            quiet_window_s=0.1,
            poll_s=0.05,
        )

        try:
            with patch("app.services.file_watcher.wait_until_stable", return_value=None) as stable:
                watcher.process_file_after_stable(path)

            assert watcher.executor._max_workers == 2
            assert stable.call_args.kwargs["quiet_window"] == 0.1
            assert stable.call_args.kwargs["interval"] == 0.05
        finally:
            watcher.executor.shutdown(wait=False, cancel_futures=True)


class TestAFileThatChangedDuringItsAttemptIsTriedAgain:
    """A modify event for a path in flight is dropped, so
    the watcher itself re-stats the file after an attempt. Changed since the
    stability wait → submitted again; unchanged or gone → not."""

    @staticmethod
    def _run(
        tmp_path: Path,
        # Reason: no honest type: the stand-ins answer bool where ImportOutcome is typed
        on_file,  # noqa: ANN001
    ) -> tuple[Path, FileWatcher, MagicMock]:
        path = tmp_path / "a.flac"
        path.write_bytes(b"x")
        watcher = FileWatcher(
            import_dir=tmp_path,
            on_file=on_file,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        watcher.processed.add(path)
        with (
            patch("app.services.file_watcher.wait_until_ready", return_value=True),
            patch.object(watcher.executor, "submit") as submit,
        ):
            watcher.process_file_after_stable(path)
        watcher.executor.shutdown(wait=True)
        return path, watcher, submit

    def test_a_file_that_grew_during_the_attempt_is_submitted_again(self, tmp_path: Path) -> None:
        def attempt_while_the_copy_goes_on(path: Path) -> bool:
            with open(path, "ab") as f:
                f.write(b"more")
            return False

        path, watcher, submit = self._run(tmp_path, attempt_while_the_copy_goes_on)

        submit.assert_called_once_with(watcher.process_file_after_stable, path)
        assert path in watcher.processed

    def test_an_unchanged_file_left_behind_is_not_submitted_again(self, tmp_path: Path) -> None:
        path, watcher, submit = self._run(tmp_path, MagicMock(return_value=False))

        submit.assert_not_called()
        assert path not in watcher.processed

    def test_a_file_that_was_imported_away_is_not_submitted_again(self, tmp_path: Path) -> None:
        path, watcher, submit = self._run(tmp_path, lambda p: p.unlink() or True)

        submit.assert_not_called()
        assert path not in watcher.processed

    def test_a_change_announced_while_the_attempt_ends_is_not_lost(self, tmp_path: Path) -> None:
        """The copy resumes after the attempt's last look at the file and
        before the path is released: its modify event meets the path still in
        flight and is dropped. The watcher looks once more after releasing it."""
        path = tmp_path / "a.flac"
        path.write_bytes(b"x")
        watcher = FileWatcher(
            import_dir=tmp_path,
            on_file=MagicMock(return_value=False),
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )
        watcher.processed.add(path)
        real_signature = file_watcher.file_signature
        looks = []

        def signature_then_the_copy_resumes(p: Path) -> FileSignature | None:
            looks.append(p)
            seen = real_signature(p)
            if len(looks) == 3:  # the look after the attempt
                with open(p, "ab") as f:
                    f.write(b"more")
                watcher.on_modified(MagicMock(is_directory=False, src_path=str(p)))
            return seen

        with (
            patch("app.services.file_watcher.wait_until_ready", return_value=True),
            patch("app.services.file_watcher.file_signature", signature_then_the_copy_resumes),
            patch.object(watcher.executor, "submit") as submit,
        ):
            watcher.process_file_after_stable(path)
        watcher.executor.shutdown(wait=True)

        submit.assert_called_once_with(watcher.process_file_after_stable, path)
        assert path in watcher.processed


@pytest.mark.usefixtures("virtual_stability")
class TestTheStartupScanUsesTheNameRuleOfNewFiles:
    """A file already in an import folder at start that is neither audio nor an
    archive is skipped quietly, by the same name rule a newly created file
    gets (``_on_event``). Audio files and archives already there are still
    imported; dot folders and macOS ``._`` companions are skipped."""

    @staticmethod
    def _tree(root: Path, *names: str) -> list[Path]:
        paths = []
        for name in names:
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"bytes of " + name.encode())
            paths.append(path)
        return paths

    def test_files_that_are_neither_audio_nor_archives_are_not_attempted(
        self, tmp_path: Path, capsys: pytest.CaptureFixture[str], caplog: pytest.LogCaptureFixture
    ) -> None:
        root = tmp_path / "import"
        imported = self._tree(root, "01.flac", "Album/02.MP3", "box.zip", "Album/set.tar.gz")
        other = self._tree(
            root,
            "cover.jpg",
            "album.cue",
            "notes.txt",
            ".DS_Store",
            "Album/folder.png",
            "Album/rip.log",
            "Album/no-extension",
        )
        skipped = self._tree(root, "._01.flac", ".imported/old.zip", ".hidden/03.flac")
        seen: list[Path] = []
        watcher = FileWatcher(
            import_dir=root,
            on_file=lambda p: seen.append(p) or True,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )

        with caplog.at_level(logging.DEBUG):
            watcher.scan_existing()
            watcher.executor.shutdown(wait=True)

        assert sorted(seen) == sorted(imported)
        assert watcher.processed == set()
        # Quiet: no stability wait was started for them and no line names them.
        printed = capsys.readouterr().out
        logged = "\n".join(r.getMessage() for r in caplog.records)
        for path in other + skipped:
            assert path.name not in printed
            assert path.name not in logged  # the stability wait logs a file's name
        assert all(
            p.read_bytes() == b"bytes of " + p.relative_to(root).as_posix().encode()
            for p in other + skipped
        )

    def test_a_scan_of_one_folder_uses_the_same_rule(self, tmp_path: Path) -> None:
        """The signup scan of one user's folder (``scan_existing(folder)``)."""
        root = tmp_path / "import-users"
        sams = self._tree(root, "sam/a.flac", "sam/x/b.zip")
        self._tree(root, "sam/cover.jpg", "sam/x/album.cue", "alex/c.flac")
        seen: list[Path] = []
        watcher = FileWatcher(
            import_dir=root,
            on_file=lambda p: seen.append(p) or True,
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )

        watcher.scan_existing(root / "sam")
        watcher.executor.shutdown(wait=True)

        assert sorted(seen) == sorted(sams)

    def test_at_start_the_operator_log_names_only_what_was_imported(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
    ) -> None:
        """Through a real ``Ingestor``: ``cover.jpg`` and ``album.cue`` are never
        attempted (no ``import failed: <path> (not_audio)`` line at start),
        while the audio file and the archive are imported."""
        import zipfile

        from app.services import ingestion
        from app.services.import_outcome import ImportOutcome
        from app.services.ingestion import Ingestor, IngestorContext

        monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)
        organized: list[str] = []
        workspace = tmp_path / "workspace"
        workspace.mkdir()
        ingestor = Ingestor(
            IngestorContext(
                workspace_dir=workspace,
                organize_function=lambda p: organized.append(p.name) or ImportOutcome.IMPORTED,
            )
        )
        root = tmp_path / "import"
        cover, cue, _flac = self._tree(root, "cover.jpg", "album.cue", "01.flac")
        with zipfile.ZipFile(root / "box.zip", "w") as z:
            z.writestr("Box/a.flac", b"audio-a")
        watcher = FileWatcher(
            import_dir=root,
            on_file=lambda p: ingestor.ingest(p, imported_dir=root / ".imported"),
            pool=None,
            threads=8,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
        )

        with caplog.at_level(logging.DEBUG):
            watcher.scan_existing()
            watcher.executor.shutdown(wait=True)

        assert sorted(organized) == ["01.flac", "a.flac"]
        assert not (root / "box.zip").exists()  # every audio file imported: deleted
        assert cover.exists() and cue.exists()  # left where they are
        assert [
            r.getMessage()
            for r in caplog.records
            if "not_audio" in r.getMessage() or "import failed" in r.getMessage()
        ] == []


class TestStartUpGivesTheWatchersThePool:
    def test_both_watchers_and_the_pipelines_hold_the_pool(
        self, configure_app: ConfigureApp, inert_observer: type[InertObserver], tmp_path: Path
    ) -> None:
        from fastapi.testclient import TestClient

        from app.services.organizer import name_attempts

        main = configure_app(encoders=(), env={"ENABLE_FILE_WATCHER": "true"})
        with TestClient(main.app) as client:
            state = client.app.state
            pool = state.work_pool
            threads = max(8, pool.hard_maximum)

            for watcher in (state.file_watcher, state.user_file_watcher):
                assert watcher.pool is pool
                assert watcher.executor._max_workers == threads
                assert watcher.quiet_window_s == file_watcher.STABILITY_QUIET_WINDOW_S
                assert watcher.poll_s == 0.2

            assert state.ingestor.ctx.pool is pool
            assert state.organizer.ctx.name_attempts == name_attempts(pool.hard_maximum)

            assert state.file_watcher.on_file.func == state.ingestor.ingest
            assert state.file_watcher.on_file.keywords == {
                "imported_dir": main.settings.import_dir / ".imported"
            }
            note = main.settings.import_dir / "notes.txt"
            note.write_text("not music")
            assert state.file_watcher.handle_new_file(note) is ImportOutcome.NOT_AUDIO

    @pytest.mark.parametrize("max_slots", ["1", None])
    def test_a_users_pipeline_from_the_started_dispatcher_carries_the_pool(
        self,
        configure_app: ConfigureApp,
        inert_observer: type[InertObserver],
        max_slots: str | None,
    ) -> None:
        from fastapi.testclient import TestClient

        from app.services.organizer import name_attempts

        env = {"ENABLE_FILE_WATCHER": "true"}
        if max_slots is not None:
            env["WORK_POOL_MAX_SLOTS"] = max_slots
        main = configure_app(encoders=(), env=env)
        with TestClient(main.app) as client:
            state = client.app.state
            pool = state.work_pool
            dispatcher = (
                state.user_file_watcher.on_file.__self__
            )  # the one that builds every pipeline

            organizer, ingestor = dispatcher.pipeline_for({"id": 424242, "library_folder": "sam"})

            assert (organizer, ingestor) != (state.organizer, state.ingestor)  # another user's pair
            assert ingestor.ctx.pool is pool
            assert organizer.ctx.name_attempts == name_attempts(pool.hard_maximum)

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_a_users_pipeline_carries_the_pool_and_the_name_attempts_of_its_size(
        self, tmp_path: Path, hard_max: int
    ) -> None:
        from app.services.import_folders import ImportDispatcher
        from app.services.organizer import name_attempts
        from app.services.pipeline import make_pipeline
        from app.services.work_pool import WorkPool

        pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
        dispatcher = ImportDispatcher(
            user_import_dir=tmp_path / "import-users",
            database=MagicMock(),
            make_pipeline=functools.partial(
                make_pipeline,
                database=MagicMock(),
                cover_art_manager=MagicMock(),
                music_library_dir=tmp_path / "music",
                workspace_root=tmp_path / "workspace",
                pool=pool,
                name_attempts=name_attempts(hard_max),
            ),
        )

        organizer, ingestor = dispatcher.pipeline_for({"id": 7, "library_folder": "sam"})

        assert ingestor.ctx.pool is pool
        assert organizer.ctx.name_attempts == name_attempts(hard_max) == 2 * max(8, hard_max)
        assert dispatcher.pipeline_for({"id": 7, "library_folder": "sam"}) == (organizer, ingestor)


class TestAnArchiveFromAPooledWatcherTakesNoWatcherSlot:
    """The watcher takes no slot for an archive: the archive takes its unpack
    slot with no pool slot held, then its one pool slot, so it finishes even
    when that is the only slot of the pool."""

    # Bounded, so an archive that waits for ever fails the test instead of hanging the suite.
    _BOUND_S = 10.0

    @pytest.fixture(autouse=True)
    def _fast(self, monkeypatch: pytest.MonkeyPatch) -> None:
        from app.services import import_archive, ingestion, upload_zip

        monkeypatch.setattr(
            upload_zip,
            "unpack_slots",
            upload_zip.UnpackSlots(threading.BoundedSemaphore(upload_zip.CONCURRENT_UNPACKS)),
        )
        monkeypatch.setattr(import_archive, "_SLOT_POLL_S", 0.01)
        monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)
        monkeypatch.setattr(
            file_watcher, "wait_until_ready", lambda path, **k: file_watcher.file_signature(path)
        )

    @staticmethod
    def _archive(folder: Path, name: str, *members: str) -> Path:
        import zipfile

        folder.mkdir(parents=True, exist_ok=True)
        path = folder / name
        with zipfile.ZipFile(path, "w") as z:
            for member in members:
                z.writestr(member, f"audio of {member}")
        return path

    def _watcher(
        self,
        tmp_path: Path,
        pool: WorkPool | None,
        organize: Callable[[Path], ImportOutcome],
        *,
        threads: int = 1,
        before_ingest: Callable[[], object] | None = None,
    ) -> tuple[FileWatcher, threading.Event]:
        from app.services import import_archive, ingestion
        from tests.upload_zip_fixtures import tiny_limits

        stop = threading.Event()
        ingestor = ingestion.Ingestor(
            ingestion.IngestorContext(
                workspace_dir=tmp_path / "workspace",
                organize_function=organize,
                should_stop=stop.is_set,
                archives=import_archive.ArchiveUnpacker(
                    owner_id=None, ledger=None, limits=tiny_limits
                ),
                pool=pool,
            )
        )
        folder = tmp_path / "import"

        def on_file(path: Path) -> ImportOutcome:
            if before_ingest is not None:
                before_ingest()
            return ingestor.ingest(path, imported_dir=folder / ".imported")

        watcher = FileWatcher(
            folder,
            on_file,
            stop_event=stop,
            pool=pool,
            threads=threads,
            quiet_window_s=0.0,
            poll_s=0.0,
        )
        return watcher, stop

    def _run(self, watcher: FileWatcher, stop: threading.Event, *paths: Path) -> None:
        threads = [
            threading.Thread(target=watcher.process_file_after_stable, args=(p,)) for p in paths
        ]
        for t in threads:
            t.start()
        try:
            for t in threads:
                t.join(self._BOUND_S)
            stuck = any(t.is_alive() for t in threads)
        finally:
            stop.set()  # a stuck archive gives up its wait, so no thread outlives the test
            for t in threads:
                t.join(self._BOUND_S)
            watcher.executor.shutdown(wait=True)
        assert not stuck, "an archive waited for a second pool slot while holding the watcher's"

    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_an_archive_is_imported_to_its_last_member_at_a_hard_maximum_of_one_and_of_twelve(
        self, tmp_path: Path, hard_max: int
    ) -> None:
        from app.services.work_pool import WorkPool

        pool = WorkPool(
            hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock(), stop_poll_s=0.01
        )
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        archive = self._archive(tmp_path / "import", "album.zip", "a.mp3", "b.mp3", "c.mp3")
        watcher, stop = self._watcher(tmp_path, pool, organize)

        self._run(watcher, stop, archive)

        assert sorted(Path(c.args[0]).name for c in organize.call_args_list) == [
            "a.mp3",
            "b.mp3",
            "c.mp3",
        ]
        assert not archive.exists()
        assert pool.running == 0

    def test_three_archives_at_a_budget_of_three_are_all_imported(self, tmp_path: Path) -> None:
        from app.services.work_pool import WorkPool

        pool = WorkPool(hard_maximum=12, base_budget=3, clock=_PoolClock(), stop_poll_s=0.01)
        organize = MagicMock(return_value=ImportOutcome.IMPORTED)
        archives = [
            self._archive(tmp_path / "import", f"album{i}.zip", f"a{i}.mp3", f"b{i}.mp3")
            for i in range(3)
        ]
        # The three are handed to the ingest together, as three watcher threads do.
        together = threading.Barrier(3)
        watcher, stop = self._watcher(
            tmp_path, pool, organize, threads=3, before_ingest=lambda: together.wait(self._BOUND_S)
        )

        self._run(watcher, stop, *archives)

        assert sorted(Path(c.args[0]).name for c in organize.call_args_list) == [
            "a0.mp3",
            "a1.mp3",
            "a2.mp3",
            "b0.mp3",
            "b1.mp3",
            "b2.mp3",
        ]
        assert not any(a.exists() for a in archives)
        assert pool.running == 0

    def test_on_one_core_the_archive_keeps_the_slot_and_only_interactive_work_runs_beside(
        self, tmp_path: Path
    ) -> None:
        from app.services.work_pool import WorkLevel, WorkPool

        pool = WorkPool(hard_maximum=1, base_budget=1, clock=_PoolClock(), stop_poll_s=0.01)
        seen = []

        def organize(path: Path) -> ImportOutcome:
            held = pool.running
            # Other jobs ask on threads of their own, as in the server.
            interactive = on_own_thread(
                lambda: pool.acquire(
                    WorkLevel.INTERACTIVE, source="tag_edit", should_stop=lambda: False, timeout_s=0
                )
            )
            bulk = on_own_thread(
                lambda: pool.acquire(
                    WorkLevel.BULK, source="upload_check", should_stop=lambda: False, timeout_s=0
                )
            )
            seen.append((Path(path).name, held, interactive is not None, bulk is None))
            for slot in (interactive, bulk):
                if slot is not None:
                    slot.release(finished=True)
            return ImportOutcome.IMPORTED

        archive = self._archive(tmp_path / "import", "album.zip", "a.mp3", "b.mp3", "c.mp3")
        watcher, stop = self._watcher(tmp_path, pool, organize)

        self._run(watcher, stop, archive)

        # (member, slots held, an interactive job ran beside it, no other bulk job did)
        assert sorted(seen) == [
            ("a.mp3", 1, True, True),
            ("b.mp3", 1, True, True),
            ("c.mp3", 1, True, True),
        ]
        assert not archive.exists()
        assert pool.running == 0

    @pytest.mark.parametrize(
        "outcome, finished", [(ImportOutcome.IMPORTED, 1), (ImportOutcome.STOPPED, 0)]
    )
    @pytest.mark.parametrize("hard_max", POOL_SIZES)
    def test_a_loose_file_is_released_once_and_counted_finished_only_when_not_stopped(
        self, tmp_path: Path, outcome: ImportOutcome, finished: int, hard_max: int
    ) -> None:
        from app.services.work_pool import WorkPool

        pool = WorkPool(hard_maximum=hard_max, base_budget=hard_max, clock=_PoolClock())
        path = tmp_path / "song.mp3"
        path.write_bytes(b"x")
        watcher = FileWatcher(
            tmp_path, lambda p: outcome, pool=pool, threads=1, quiet_window_s=0.0, poll_s=0.0
        )
        try:
            assert watcher.process_file_after_stable(path) is True
        finally:
            watcher.executor.shutdown(wait=True)

        assert pool.running == 0
        assert pool.snapshot().finished["import_folder"] == finished


class TestTheRegularLook:
    """The system at times delivers no file event for a new file (for minutes, with no
    line anywhere), and an event queue can overflow under a mass copy. So each running
    watcher walks its folder again every ``RESCAN_INTERVAL_S`` and hands in, through the
    path an event takes, the files no event handed in. The observer here delivers no
    event; the look is called directly and each import runs on the test's thread."""

    @staticmethod
    def _watcher(
        tmp_path: Path,
        on_file: Callable[[Path], ImportOutcome | None],
        name: str = "import",
        **kwargs: Unpack[_WatcherOptions],
    ) -> FileWatcher:
        # The events tests' driven executor (imported here: that module imports this one).
        from tests.test_file_watcher_events import _DrivenExecutor

        root = tmp_path / name
        root.mkdir()
        # The look's clock fixed far above every file's mtime: every file has lain there longer
        # than the look's minimum age.
        kwargs.setdefault("rescan_clock", lambda: _LATE_LOOK_CLOCK)
        watcher = FileWatcher(
            root,
            on_file,
            pool=None,
            threads=1,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
            **kwargs,
        )
        watcher.executor.shutdown(wait=False)
        watcher.executor = _DrivenExecutor()
        return watcher

    @staticmethod
    def _ready() -> AbstractContextManager[object]:
        return patch("app.services.file_watcher.wait_until_ready", return_value=True)

    @staticmethod
    def _song(watcher: FileWatcher, name: str = "Artist/song.flac", data: bytes = b"audio") -> Path:
        path = watcher.import_dir / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    @staticmethod
    def _raises_once(path: Path) -> NoReturn:
        raise RuntimeError("the organizer failed")

    @staticmethod
    def _moves_away(path: Path) -> ImportOutcome:
        path.unlink()
        return ImportOutcome.IMPORTED

    @pytest.mark.parametrize("answer", ["refused", "raised", "imported"])
    def test_a_file_no_event_announced_is_handed_in_by_the_look_once(
        self, tmp_path: Path, answer: str
    ) -> None:
        on_file = MagicMock(
            side_effect={
                "refused": lambda path: ImportOutcome.FAILS_CHECK,  # it stays in the folder
                "raised": self._raises_once,  # it stays, and no outcome was recorded
                "imported": self._moves_away,
            }[answer]
        )
        watcher = self._watcher(tmp_path, on_file)
        path = self._song(watcher)

        with self._ready():
            assert watcher.look_again() == 1
            watcher.executor.run_pending()
            assert watcher.look_again() == 0
            watcher.executor.run_pending()

        on_file.assert_called_once_with(path)

    def test_a_file_that_changed_since_it_was_taken_up_is_handed_in_again(
        self, tmp_path: Path
    ) -> None:
        on_file = MagicMock(side_effect=self._raises_once)
        watcher = self._watcher(tmp_path, on_file)
        path = self._song(watcher, data=b"first")

        with self._ready():
            watcher.look_again()
            watcher.executor.run_pending()
            path.write_bytes(b"second, longer")  # changed, and no event arrived for it
            assert watcher.look_again() == 1
            watcher.executor.run_pending()

        assert on_file.call_count == 2

    def test_the_record_of_taken_up_files_keeps_only_what_is_in_the_folder(
        self, tmp_path: Path
    ) -> None:
        watcher = self._watcher(tmp_path, MagicMock(side_effect=self._moves_away))
        kept = self._song(watcher, "kept.mp3")
        watcher.on_file = MagicMock(
            side_effect=lambda p: ImportOutcome.FAILS_CHECK if p == kept else self._moves_away(p)
        )
        self._song(watcher, "moved.mp3")

        with self._ready():
            watcher.look_again()
            watcher.executor.run_pending()
            watcher.look_again()

        assert set(watcher._taken_up) == {kept}

    def test_one_operator_line_says_how_many_files_the_look_found(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        watcher = self._watcher(tmp_path, MagicMock(return_value=ImportOutcome.FAILS_CHECK))
        for name in ("a.flac", "b.mp3", "c/d.zip", "cover.jpg"):
            self._song(watcher, name)

        def lines() -> list[str]:
            return [
                r.getMessage()
                for r in caplog.records
                if r.name == "uvicorn.error" and "regular look" in r.getMessage()
            ]

        with caplog.at_level(logging.INFO), self._ready():
            assert watcher.look_again() == 3
            watcher.executor.run_pending()
            assert lines() == [
                "3 files in the import folder were taken up by the regular look, "
                "not by a file event."
            ]
            watcher.look_again()  # nothing new: no line
            assert len(lines()) == 1
            self._song(watcher, "e.flac")
            watcher.look_again()
        assert lines()[1:] == [
            "1 file in the import folder was taken up by the regular look, not by a file event."
        ]

    def test_the_look_stops_between_files(self, tmp_path: Path) -> None:
        watcher = self._watcher(tmp_path, MagicMock())
        first = self._song(watcher, "a.flac")
        self._song(watcher, "b.flac")
        offered = []

        def on_event(path: Path, **kwargs: bool) -> bool:
            offered.append(path)
            watcher._stopping.set()
            return False

        watcher._on_event = on_event
        watcher.look_again()

        assert offered == [first]

    def test_a_stop_during_the_walk_ends_it_before_the_next_folder_is_read(
        self, tmp_path: Path
    ) -> None:
        watcher = self._watcher(tmp_path, MagicMock())
        for name in ("a/one.flac", "b/two.flac", "c/three.flac"):
            self._song(watcher, name)
        read = []
        real_walk = Path.walk

        def walk(
            self: Path, *args: *tuple[()], **kwargs: Unpack[_WalkOptions]
        ) -> Iterator[tuple[Path, list[str], list[str]]]:
            for folder, folders, names in real_walk(self, *args, **kwargs):
                read.append(folder)
                watcher._stopping.set()  # the stop comes while the first folder is read
                yield folder, folders, names

        with patch.object(Path, "walk", walk):
            assert watcher._candidates(watcher.import_dir) == []

        assert read == [watcher.import_dir]

    def test_a_stop_while_the_entries_are_checked_ends_the_check(self, tmp_path: Path) -> None:
        watcher = self._watcher(tmp_path, MagicMock())
        for name in ("a.flac", "b.flac", "c.flac"):
            self._song(watcher, name)
        checked = []

        def is_candidate(path: Path) -> bool:
            checked.append(path)
            watcher._stopping.set()
            return True

        with patch.object(file_watcher, "is_import_candidate", is_candidate):
            assert watcher._candidates(watcher.import_dir) == []

        assert len(checked) == 1

    def test_a_look_ended_by_a_stop_in_its_walk_prunes_nothing(self, tmp_path: Path) -> None:
        watcher = self._watcher(tmp_path, MagicMock())
        self._song(watcher, "a/one.flac")
        self._song(watcher, "b/two.flac")
        gone = watcher.import_dir / "gone.flac"  # recorded earlier, and no longer in the folder
        watcher._taken_up[gone] = LookSignature(1, 1, 1)
        watcher._told_unreadable[gone] = LookSignature(1, 1, 1)
        offered = []
        watcher._on_event = lambda path, **kwargs: offered.append(path) or False
        real_walk = Path.walk

        def walk(
            self: Path, *args: *tuple[()], **kwargs: Unpack[_WalkOptions]
        ) -> Iterator[tuple[Path, list[str], list[str]]]:
            for folder, folders, names in real_walk(self, *args, **kwargs):
                watcher._stopping.set()
                yield folder, folders, names

        with patch.object(Path, "walk", walk):
            assert watcher.look_again() == 0

        assert offered == []
        assert gone in watcher._taken_up
        assert gone in watcher._told_unreadable

    def test_a_look_that_fails_warns_once_per_kind_and_the_next_look_still_runs(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        import errno

        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(tmp_path, on_file)
        path = self._song(watcher)
        failures = [
            OSError(errno.EIO, "unreadable"),
            OSError(errno.EIO, "unreadable"),
            PermissionError(errno.EACCES, "refused"),
        ]
        real = watcher._candidates

        def candidates(root: Path) -> list[Path]:
            if failures:
                raise failures.pop(0)
            return real(root)

        watcher._candidates = candidates
        with caplog.at_level(logging.WARNING, logger="app.services.file_watcher"), self._ready():
            for _ in range(4):
                watcher._look_once()
            watcher.executor.run_pending()

        assert [
            r.getMessage() for r in caplog.records if "look at the import" in r.getMessage()
        ] == [
            "the regular look at the import folder failed (OSError)",
            "the regular look at the import folder failed (PermissionError)",
        ]
        on_file.assert_called_once_with(path)

    def _two_watchers(
        self, tmp_path: Path, on_file: Callable[[Path], ImportOutcome | None]
    ) -> tuple[FileWatcher, FileWatcher]:
        """The shared import folder's watcher and the users' folders' watcher."""
        return (
            self._watcher(tmp_path, on_file, name="import"),
            self._watcher(tmp_path, on_file, name="user_imports"),
        )

    def test_one_look_runs_each_watchers_look_in_turn_the_shared_folder_first(
        self, tmp_path: Path
    ) -> None:
        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        shared, users = self._two_watchers(tmp_path, on_file)
        shared_song = self._song(shared)
        users_song = self._song(users, "robin/song.flac")
        looked = []
        for watcher in (shared, users):
            watcher.look_again = functools.partial(
                lambda watcher, real: looked.append(watcher) or real(), watcher, watcher.look_again
            )
        look = file_watcher.ImportFolderLook([shared, users])

        with self._ready():
            assert look.run_step() == file_watcher.RESCAN_INTERVAL_S
            shared.executor.run_pending()
            users.executor.run_pending()

        assert looked == [shared, users]
        assert [c.args[0] for c in on_file.call_args_list] == [shared_song, users_song]

    def test_a_look_that_raises_is_warned_about_and_the_next_watchers_look_still_runs(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        import errno

        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        shared, users = self._two_watchers(tmp_path, on_file)
        self._song(shared)
        users_song = self._song(users)

        def unreadable(root: Path) -> NoReturn:
            raise OSError(errno.EIO, "unreadable")

        shared._candidates = unreadable
        look = file_watcher.ImportFolderLook([shared, users])
        with caplog.at_level(logging.WARNING, logger="app.services.file_watcher"), self._ready():
            look.run_step()
            look.run_step()
            users.executor.run_pending()

        assert [
            r.getMessage() for r in caplog.records if "look at the import" in r.getMessage()
        ] == ["the regular look at the import folder failed (OSError)"]
        on_file.assert_called_once_with(users_song)

    def test_a_stop_between_two_looks_leaves_the_next_watchers_look_out(
        self, tmp_path: Path
    ) -> None:
        shared, users = self._two_watchers(tmp_path, MagicMock())
        look = file_watcher.ImportFolderLook([shared, users])
        looked = []

        def shared_look() -> int:
            looked.append(shared)
            look.request_stop()  # the stop comes while the first folder is looked at
            return 0

        shared.look_again = shared_look
        users.look_again = lambda: looked.append(users) or 0

        look.run_step()

        assert looked == [shared]

    def test_the_look_runs_on_its_own_thread_every_interval_until_the_stop_and_is_joined(
        self, tmp_path: Path
    ) -> None:
        shared, users = self._two_watchers(tmp_path, MagicMock())
        look = file_watcher.ImportFolderLook([shared, users])
        waits = []

        def wait(timeout: float | None) -> None:
            # The first wait ends at once (a look is due); the stop comes in the second.
            waits.append(must(timeout))
            if len(waits) > 1:
                look.request_stop()

        look._wait = wait
        looks = []
        shared.look_again = lambda: looks.append(("import", threading.current_thread())) or 0
        users.look_again = lambda: looks.append(("user_imports", threading.current_thread())) or 0

        look.start()

        assert look.join(5)
        thread = must(look._thread)
        assert [name for name, _ in looks] == ["import", "user_imports"]
        assert {t for _, t in looks} == {thread} and thread is not threading.current_thread()
        assert thread.name == "import-folder-look" and thread.daemon
        assert waits == [file_watcher.RESCAN_INTERVAL_S] * 2

    def test_a_stop_ends_the_wait_before_the_first_look(self, tmp_path: Path) -> None:
        shared, users = self._two_watchers(tmp_path, MagicMock())
        looks = []
        shared.look_again = lambda: looks.append(shared) or 0
        users.look_again = lambda: looks.append(users) or 0
        look = file_watcher.ImportFolderLook([shared, users])

        look.start()
        look.request_stop()

        assert look.join(5)  # the interval is a minute: the stop ended the wait
        assert looks == []

    def test_the_interval_is_a_minute(self) -> None:
        assert file_watcher.RESCAN_INTERVAL_S == 60

    @staticmethod
    def _found_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
        return [
            r.getMessage()
            for r in caplog.records
            if r.name == "uvicorn.error" and "regular look" in r.getMessage()
        ]

    @staticmethod
    def _unreadable_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
        return [
            r.getMessage()
            for r in caplog.records
            if r.name == "uvicorn.error" and r.getMessage() == UNREADABLE_LINE
        ]

    def test_a_file_the_server_cannot_read_is_offered_once_per_version(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        on_file = MagicMock(return_value=ImportOutcome.IMPORTED)
        watcher = self._watcher(tmp_path, on_file)
        path = self._song(watcher)
        os.chmod(path, stat.S_IWUSR)  # as a file copied by another account: not readable
        real_signature = file_watcher.look_signature
        moved = [0]

        def look_signature(
            path: Path,
        ) -> LookSignature | None:  # the change time as the test moves it
            signature = real_signature(path)
            return (
                None
                if signature is None
                else signature._replace(ctime_ns=signature.ctime_ns + moved[0])
            )

        def stable(path: Path, *args: object, **kwargs: object) -> FileSignature | None:
            return file_watcher.file_signature(path)

        def readable(
            path: Path,
        ) -> bool:  # the mode decides, as it would for an account other than root
            return bool(os.stat(path).st_mode & stat.S_IRUSR)

        with (
            caplog.at_level(logging.INFO),
            patch.object(file_watcher, "wait_until_stable", stable),
            patch.object(file_watcher, "can_open_for_read", readable),
            patch.object(file_watcher, "look_signature", look_signature),
        ):
            assert watcher.look_again() == 1
            watcher.executor.run_pending()
            assert watcher.look_again() == 0  # the same version: not offered again
            watcher.executor.run_pending()
            on_file.assert_not_called()
            assert self._unreadable_lines(caplog) == [UNREADABLE_LINE]

            moved[0] += 1  # its change time moves, and it is still unreadable: another version
            assert watcher.look_again() == 1
            watcher.executor.run_pending()
            on_file.assert_not_called()
            assert self._unreadable_lines(caplog) == [UNREADABLE_LINE] * 2

            # Its permissions are repaired: only its change time moves.
            os.chmod(path, 0o644)
            moved[0] += 1
            assert watcher.look_again() == 1
            watcher.executor.run_pending()

        on_file.assert_called_once_with(path)
        assert (
            self._found_lines(caplog)
            == [
                (
                    "1 file in the import folder was taken up by the regular look, "
                    "not by a file event."
                ),
            ]
            * 3
        )
        assert self._unreadable_lines(caplog) == [UNREADABLE_LINE] * 2

    def test_an_entry_that_is_no_file_whose_hand_over_raised_is_not_offered_again(
        self, tmp_path: Path
    ) -> None:
        on_file = MagicMock(side_effect=self._raises_once)
        watcher = self._watcher(tmp_path, on_file)
        os.mkfifo(watcher.import_dir / "song.flac")

        assert watcher.look_again() == 1
        watcher.executor.run_pending()
        assert watcher.look_again() == 0
        watcher.executor.run_pending()

        on_file.assert_called_once()

    def test_a_file_younger_than_the_minimum_age_is_left_for_the_next_look(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        now = [0.0]
        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(tmp_path, on_file, rescan_clock=lambda: now[0])
        path = self._song(watcher)
        changed = 1_000_000_000
        os.utime(path, (changed, changed))

        with caplog.at_level(logging.INFO), self._ready():
            now[0] = changed + file_watcher.RESCAN_MIN_AGE_S - 0.5
            assert watcher.look_again() == 0  # still being copied, or its event is on its way
            watcher.executor.run_pending()
            assert self._found_lines(caplog) == []
            now[0] = changed + file_watcher.RESCAN_MIN_AGE_S
            assert watcher.look_again() == 1
            watcher.executor.run_pending()

        on_file.assert_called_once_with(path)
        assert file_watcher.RESCAN_MIN_AGE_S == 5

    def test_the_walk_leaves_out_the_folders_whose_files_an_event_would_refuse(
        self, tmp_path: Path
    ) -> None:
        watcher = self._watcher(tmp_path, MagicMock())
        kept = [
            self._song(watcher, name) for name in ("Artist/song.flac", ".song.flac", "a/.b.mp3")
        ]
        for name in (".imported/old.flac", "Artist/.partial/c.zip", ".x/y/z.mp3"):
            self._song(watcher, name)
        walked = []
        real_walk = Path.walk

        def walk(
            self: Path, *args: *tuple[()], **kwargs: Unpack[_WalkOptions]
        ) -> Iterator[tuple[Path, list[str], list[str]]]:
            for folder, folders, names in real_walk(self, *args, **kwargs):
                walked.append(folder)
                yield folder, folders, names

        with patch.object(Path, "walk", walk):
            assert watcher._candidates(watcher.import_dir) == sorted(kept)

        root = watcher.import_dir
        assert sorted(walked) == sorted([root, root / "Artist", root / "a"])

    def test_a_new_users_folder_made_after_the_start_is_looked_at(self, tmp_path: Path) -> None:
        on_file = MagicMock(return_value=ImportOutcome.IMPORTED)
        watcher = self._watcher(tmp_path, on_file)
        with self._ready():
            assert watcher.look_again() == 0
            song = self._song(watcher, "robin/song.mp3")  # a folder made after the start
            assert watcher.look_again() == 1
            watcher.executor.run_pending()

        on_file.assert_called_once_with(song)

    def test_a_hung_walk_holds_up_the_other_folders_look_and_the_stop_cannot_end_it(
        self, tmp_path: Path
    ) -> None:
        shared, users = self._two_watchers(tmp_path, MagicMock())
        entered, released = threading.Event(), threading.Event()
        looks = []

        def hung_look() -> int:  # a directory read of a dead mount
            looks.append(shared)
            entered.set()
            released.wait(5)
            return 0

        shared.look_again = hung_look
        users.look_again = lambda: looks.append(users) or 0
        look = file_watcher.ImportFolderLook([shared, users], interval_s=0)
        look.start()
        assert entered.wait(5)

        # The watchers stop with no wait for the look; the look's own stop cannot end the walk.
        assert file_watcher.stop_watchers([shared, users], timeout=30) == set()
        look.request_stop()
        assert not look.join(0)
        assert looks == [shared]  # the other folder's look waits behind the hung walk

        released.set()
        assert look.join(5)
        assert looks == [shared]  # the stop came first: no look after the walk returned

    def test_neither_the_look_nor_the_worker_follows_a_link(self, tmp_path: Path) -> None:
        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(tmp_path, on_file)
        target = tmp_path / "storage" / "song.flac"  # as on a network share that may not answer
        target.parent.mkdir()
        target.write_bytes(b"audio")
        link = watcher.import_dir / "Artist" / "song.flac"
        link.parent.mkdir()
        link.symlink_to(target)
        followed = []
        real_stat = os.stat

        class FollowRecorder:  # this module's ``os``: a stat that would follow a link is recorded
            def __getattr__(self, name: str) -> object:
                return getattr(os, name)

            @staticmethod
            def stat(
                path: str | Path, *, dir_fd: int | None = None, follow_symlinks: bool = True
            ) -> os.stat_result:
                try:
                    if stat.S_ISLNK(os.lstat(path).st_mode):
                        followed.append(path)
                except OSError:
                    pass
                return real_stat(path, dir_fd=dir_fd, follow_symlinks=follow_symlinks)

        with patch.object(file_watcher, "os", FollowRecorder()):
            assert watcher.look_again() == 1
            watcher.executor.run_pending()  # the worker hands the entry over
            assert watcher.look_again() == 0

        assert followed == []
        on_file.assert_called_once_with(link)
        own = os.lstat(link)
        assert watcher._taken_up[link] == (own.st_size, own.st_mtime_ns, own.st_ctime_ns)

    def test_the_folder_test_of_a_candidate_does_not_read_a_links_target(
        self, tmp_path: Path
    ) -> None:
        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(tmp_path, on_file)
        target_folder = tmp_path / "storage"  # as a mount that may not answer
        target_folder.mkdir()
        link = watcher.import_dir / "a.flac"
        link.symlink_to(target_folder)
        real_is_dir = Path.is_dir

        def is_dir(path: Path) -> bool:
            if path.is_symlink():
                raise AssertionError("the folder test followed a link")
            return real_is_dir(path)

        with patch.object(Path, "is_dir", is_dir), self._ready():
            assert watcher.look_again() == 1
            watcher.executor.run_pending()

        on_file.assert_called_once_with(link)

    @staticmethod
    def _linked_user_folder(tmp_path: Path, watcher: FileWatcher) -> tuple[Path, Path]:
        """import-users/sam is a link to another place; returns (the file there, the same
        file below the link)."""
        other = tmp_path / "other"
        other.mkdir()
        (watcher.import_dir / "sam").symlink_to(other)
        return other / "a.flac", watcher.import_dir / "sam" / "a.flac"

    def test_the_look_walks_a_user_import_folder_that_is_a_link(self, tmp_path: Path) -> None:
        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(tmp_path, on_file, name="import-users", follow_folder_links=True)
        real, below_link = self._linked_user_folder(tmp_path, watcher)
        real.write_bytes(b"audio")  # dropped after the start

        with self._ready():
            assert watcher.look_again() == 1
            watcher.executor.run_pending()

        on_file.assert_called_once_with(below_link)

    def test_a_link_that_is_no_users_folder_is_named_and_not_walked(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        from app.services.ingestion import LINK_NOT_FOLLOWED_LINE

        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(
            tmp_path,
            on_file,
            name="import-users",
            follow_folder_links=True,
            owned_folders=lambda: {"sam"},
        )
        real, below_link = self._linked_user_folder(tmp_path, watcher)
        real.write_bytes(b"audio")
        elsewhere = tmp_path / "elsewhere"
        elsewhere.mkdir()
        (elsewhere / "b.flac").write_bytes(b"audio")
        (watcher.import_dir / "ghost").symlink_to(elsewhere)

        with caplog.at_level(logging.WARNING), self._ready():
            assert watcher.look_again() == 1
            watcher.executor.run_pending()

        on_file.assert_called_once_with(below_link)
        assert [
            r.getMessage()
            for r in caplog.records
            if r.getMessage() == LINK_NOT_FOLLOWED_LINE % "ghost"
        ] == [LINK_NOT_FOLLOWED_LINE % "ghost"]

    def test_a_followed_user_folder_named_like_an_audio_file_is_not_counted_itself(
        self, tmp_path: Path
    ) -> None:
        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(
            tmp_path,
            on_file,
            name="import-users",
            follow_folder_links=True,
            owned_folders=lambda: {"mix.flac"},
        )
        other = tmp_path / "other"
        other.mkdir()
        (other / "a.flac").write_bytes(b"audio")
        (watcher.import_dir / "mix.flac").symlink_to(other)

        with self._ready():
            assert watcher.look_again() == 1
            watcher.executor.run_pending()

        on_file.assert_called_once_with(watcher.import_dir / "mix.flac" / "a.flac")

    def test_the_start_scan_walks_a_user_import_folder_that_is_a_link(self, tmp_path: Path) -> None:
        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(tmp_path, on_file, name="import-users", follow_folder_links=True)
        real, below_link = self._linked_user_folder(tmp_path, watcher)
        real.write_bytes(b"audio")

        with self._ready():
            watcher.scan_existing()
            watcher.executor.run_pending()

        on_file.assert_called_once_with(below_link)

    def test_a_link_to_a_folder_is_not_followed_where_the_watcher_was_not_told_to(
        self, tmp_path: Path
    ) -> None:
        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(tmp_path, on_file)
        real, _ = self._linked_user_folder(tmp_path, watcher)
        real.write_bytes(b"audio")

        with self._ready():
            assert watcher.look_again() == 0
            watcher.executor.run_pending()

        on_file.assert_not_called()

    def test_a_link_inside_a_linked_user_folder_is_still_not_followed(self, tmp_path: Path) -> None:
        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(tmp_path, on_file, name="import-users", follow_folder_links=True)
        real, _ = self._linked_user_folder(tmp_path, watcher)
        deeper = tmp_path / "deeper"
        deeper.mkdir()
        (deeper / "b.flac").write_bytes(b"audio")
        (real.parent / "inner").symlink_to(deeper)

        with self._ready():
            assert watcher.look_again() == 0
            watcher.executor.run_pending()

        on_file.assert_not_called()

    def test_a_look_stuck_reading_one_path_holds_no_other_path_back(self, tmp_path: Path) -> None:
        watcher = self._watcher(tmp_path, MagicMock())
        stuck, other = self._song(watcher, "a.flac"), self._song(watcher, "b.flac")
        entered, release = threading.Event(), threading.Event()
        real_key = file_watcher.entry_key

        def entry_key(path: Path) -> EntryKey | None:
            if path == stuck:  # a read on a mount that does not answer until the test releases it
                entered.set()
                release.wait(10)
            return real_key(path)

        holder = threading.Thread(target=watcher._submit_new, args=(stuck,), daemon=True)
        with patch.object(file_watcher, "entry_key", entry_key):
            holder.start()
            try:
                assert entered.wait(5)
                assert on_own_thread(lambda: watcher._submit_new(other), timeout_s=2)
            finally:
                release.set()
                holder.join(5)
        assert not holder.is_alive()
        assert [args[0] for _, _, args, _ in watcher.executor.pending] == [other, stuck]

    def test_a_file_dated_in_the_future_is_handed_in_once(self, tmp_path: Path) -> None:
        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(tmp_path, on_file, rescan_clock=lambda: 1_000_000_000.0)
        path = self._song(watcher)
        os.utime(path, (2_000_000_000, 2_000_000_000))  # kept from a machine whose clock runs ahead

        with self._ready():
            assert watcher.look_again() == 1
            watcher.executor.run_pending()
            assert watcher.look_again() == 0
            watcher.executor.run_pending()

        on_file.assert_called_once_with(path)

    def test_a_folder_the_walk_cannot_read_is_warned_about_once(
        self, tmp_path: Path, caplog: pytest.LogCaptureFixture
    ) -> None:
        on_file = MagicMock(return_value=ImportOutcome.FAILS_CHECK)
        watcher = self._watcher(tmp_path, on_file)
        sibling = self._song(watcher, "Artist/song.flac")
        real_walk = Path.walk

        def walk(
            self: Path,
            top_down: bool = True,
            on_error: Callable[[OSError], object] | None = None,
            follow_symlinks: bool = False,
        ) -> Iterator[tuple[Path, list[str], list[str]]]:
            for _ in range(2):  # a folder below it that cannot be listed, met twice
                if on_error is not None:
                    on_error(PermissionError(13, "Permission denied"))
            yield from real_walk(
                self, top_down=top_down, on_error=on_error, follow_symlinks=follow_symlinks
            )

        with (
            caplog.at_level(logging.WARNING, logger="app.services.file_watcher"),
            self._ready(),
            patch.object(Path, "walk", walk),
        ):
            assert watcher.look_again() == 1
            watcher.executor.run_pending()
            later = self._song(watcher, "Other/later.mp3")
            assert watcher.look_again() == 1  # the next pass still runs
            watcher.executor.run_pending()

        assert [
            r.getMessage() for r in caplog.records if "could not be read" in r.getMessage()
        ] == [
            "a folder in the import folder could not be read (PermissionError); "
            "its files are not imported",
        ]
        assert [call.args[0] for call in on_file.call_args_list] == [sibling, later]

    def test_the_name_rule_comes_before_any_look_at_the_entry(self, tmp_path: Path) -> None:
        watcher = self._watcher(tmp_path, MagicMock())
        for name in ("cover.jpg", "Artist/back.jpg"):
            self._song(watcher, name)
        asked = []
        real_is_dir = Path.is_dir

        def is_dir(self: Path, *args: object, **kwargs: object) -> bool:
            asked.append(self)
            return real_is_dir(self, *args, **kwargs)

        with patch.object(Path, "is_dir", is_dir):
            assert watcher._candidates(watcher.import_dir) == []

        assert asked == []


def test_a_watcher_is_built_and_stopped_while_the_modules_time_is_replaced(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The look's default wall clock is bound at import: a test that replaces the
    module's ``time`` with a stand-in (as the teardown's deadline tests do) can still
    build and stop a watcher."""
    from types import SimpleNamespace

    monkeypatch.setattr(
        file_watcher, "time", SimpleNamespace(monotonic=time.monotonic, sleep=time.sleep)
    )
    watcher = FileWatcher(
        tmp_path,
        lambda path: ImportOutcome.IMPORTED,
        pool=None,
        threads=1,
        quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
        poll_s=0.2,
    )
    try:
        assert watcher._rescan_clock() > 0
    finally:
        watcher.executor.shutdown(wait=False, cancel_futures=True)

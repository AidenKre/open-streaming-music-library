import functools
import logging
import os
import stat
import threading
import time
from collections.abc import Callable, Iterable, Sequence
from concurrent.futures import Future, wait
from pathlib import Path
from time import time as _wall_clock  # bound at import: a test may replace this module's `time`
from typing import NamedTuple, TypedDict, TypeGuard

from watchdog.events import FileSystemEvent, FileSystemEventHandler
from watchdog.observers import Observer

from app.core.operator_log import operator_logger
from app.services.ffmpeg_runner import ToolOptions
from app.services.import_outcome import (
    AttemptNote,
    EntryKey,
    EntryMemory,
    FileIdentity,
    FileSignature,
    ImportOutcome,
    attempt_note,
    entry_key,
    expected_special_entry,
    file_identity,
    file_signature,
    open_regular_file,
)
from app.services.import_turns import Turn, TurnExecutor, file_turn
from app.services.ingestion import (
    _in_folder,
    is_archive,
    is_macos_companion,
    is_music_file,
    name_unfollowed_link,
)
from app.services.metadata import tool_options
from app.services.waiting_work import WaitingWork
from app.services.work_pool import Slot, WorkPool, WorkSource, acquire_for
from app.services.worker_thread import WorkerThread

logger = logging.getLogger(__name__)
type _Left = FileSignature | None

# The import-folder look walks each watcher's folder again this often: the system can deliver
# no file event for minutes.
RESCAN_INTERVAL_S = 60
# A look leaves out a file changed this recently: it
# is still being copied or its event is on its way.
RESCAN_MIN_AGE_S = 5


class _Unread:
    """``_queue``'s key when the caller has not read it."""


_UNREAD = _Unread()


def is_import_candidate(path: Path) -> bool:
    """The name rule for the import folder: only audio files and archives."""
    return is_music_file(path) or is_archive(path)


def under_dot_folder(path: Path, root: Path) -> bool:
    """True when a directory component of ``path`` below ``root`` starts with a dot."""
    try:
        rel = Path(path).relative_to(root)
    except ValueError:
        return False
    return any(part.startswith(".") for part in rel.parts[:-1])


class LookSignature(NamedTuple):
    size: int
    mtime_ns: int
    ctime_ns: int


class _Wait(NamedTuple):
    started: float  # monotonic
    key: EntryKey | None


class _Ready(NamedTuple):
    ok: bool
    slot: Slot | None = None


def look_signature(path: Path) -> LookSignature | None:
    """The size, mtime and ctime of ``path``, or None when it cannot be read: the regular
    look's record of a version (a repaired permission moves only the change time). A link
    is not followed: its own numbers (its target may be on a mount that does not answer)."""
    try:
        st = os.lstat(path)
    except OSError:
        return None
    return LookSignature(st.st_size, st.st_mtime_ns, st.st_ctime_ns)


class FileWatcher(FileSystemEventHandler):
    def __init__(
        self,
        import_dir: Path,
        on_file: Callable[[Path], ImportOutcome | None],
        *,
        stop_event: threading.Event | None = None,
        pool: WorkPool | None,
        threads: int,
        quiet_window_s: float,
        poll_s: float,
        waiting_work: WaitingWork | None = None,
        rescan_clock: Callable[[], float] | None = None,
        follow_folder_links: bool = False,
        owned_folders: Callable[[], set[str] | None] | None = None,
    ) -> None:
        self.import_dir = import_dir
        # True for the user import folders: a link at the
        # first level is a user's folder kept elsewhere.
        self._follow_folder_links = follow_folder_links
        # The user watcher's answer to "which first-level names are a user's folder" (case-folded);
        # None from it, or no callable, means every link is followed.
        self._owned_folders = owned_folders
        self.on_file = on_file
        self.pool = pool
        self.quiet_window_s = quiet_window_s
        self.poll_s = poll_s
        self.observer = None
        self.executor = TurnExecutor(threads, self._turn_of)
        # Track already-seen paths to avoid double-processing duplicate FS events.
        self.processed: set[Path] = set()
        self._stopping = stop_event or threading.Event()
        self._futures: set[Future[bool]] = set()
        self._submit_lock = threading.Lock()
        # path -> identity of a file an attempt left in the folder unchanged
        self._left_behind: dict[Path, FileIdentity] = {}
        # path -> the waiting version, and its lines already written on their own logger
        self._logged: dict[Path, tuple[FileSignature, frozenset[str]]] = {}
        # A queued file, and a file that is tried again after its last attempt (it keeps its
        # first start however often it is fed again; another file at the path starts anew).
        self._waiting: dict[Path, _Wait] = {}
        # Guards ``_waiting``: the watcher's threads change it, the monitor's thread counts it.
        self._waiting_lock = threading.Lock()
        # Entries that are no regular file, handed over once (by their entry_key).
        self._skipped = EntryMemory()
        # The application's list of waiting work (None: a
        # file left behind waits for a change or a scan).
        self._waiting_work = waiting_work
        # path -> look_signature of the version an attempt took up (or refused) in this run:
        # the regular look leaves it alone until it changes (pruned to what is in the folder).
        self._taken_up: dict[Path, LookSignature] = {}
        # The look's clock (wall seconds, compared with a file's mtime; tests inject it).
        self._rescan_clock = rescan_clock or _wall_clock
        self._look_failures: set[str] = set()  # the failed looks and folders already warned about
        # path -> look_signature of the version the operator was told cannot be opened
        self._told_unreadable: dict[Path, LookSignature | None] = {}

    def on_created(self, event: FileSystemEvent) -> None:
        if event.is_directory:
            return

        self._on_event(Path(os.fsdecode(event.src_path)))

    def on_moved(self, event: FileSystemEvent) -> None:
        """A rename into (or inside) the folder, e.g. ``.a.tmp`` -> ``a.flac``,
        is a create at the destination; a source in the folder is gone."""
        if event.is_directory:
            return
        source = Path(os.fsdecode(event.src_path))
        if source.is_relative_to(self.import_dir):
            self._source_gone(source)
        dest = Path(os.fsdecode(event.dest_path))
        if dest.is_relative_to(self.import_dir):
            self._on_event(dest)

    def on_deleted(self, event: FileSystemEvent) -> None:
        """A file that is gone no longer waits (one queued for an attempt ends its own wait)."""
        if event.is_directory:
            return
        self._source_gone(Path(os.fsdecode(event.src_path)))

    def _source_gone(self, path: Path) -> None:
        if file_signature(path) is not None:
            return  # a late event: the file was put back, or replaced, since
        gone = _is_gone(path)
        with self._submit_lock:
            if path in self.processed:
                return  # its attempt may have moved it, and settles its wait at the end
            self._forget_wait(path)
            if gone:  # no longer left behind either
                self._left_behind.pop(path, None)
            self._end_wait(path)

    def on_modified(self, event: FileSystemEvent) -> None:
        """Retry a file whose earlier import failed (e.g. a slow copy that passed the stability
        check early). In-flight paths are ignored by ``_submit_new``."""
        if event.is_directory:
            return
        self._on_event(Path(os.fsdecode(event.src_path)))

    def _on_event(self, path: Path) -> bool:
        """Event entry point: ignore names that are neither audio nor archives (``scan_existing``
        shares that name rule) and a file an earlier attempt left behind that is still the same
        one, unchanged (the scan does not apply that rule): the import that puts a file back
        makes a create event of it too. An entry that is no regular file, handed
        over before and still the same entry, is not attempted again. True when the file was
        queued."""
        if not is_import_candidate(path):
            return False
        if path in self._skipped:
            if self._skipped.knows(path, entry_key(path)):
                return False
            self._skipped.forget(path)
        left = self._left_behind.get(path)
        if left is not None:
            if file_identity(path) == left:
                return False
            self._left_behind.pop(path, None)
        return self._submit_new(path)

    def _submit_new(self, path: Path, *, found_by_scan: bool = False) -> bool:
        """Mark ``path`` processed and queue it, unless already seen; True when queued."""
        if under_dot_folder(path, self.import_dir):
            return False
        if is_macos_companion(path):
            logger.debug("skipped a macOS companion file")
            return False
        key = entry_key(path)  # read before the lock: a read stuck on one path holds no other
        with self._submit_lock:
            if self._stopping.is_set() or path in self.processed:
                return False
            self.processed.add(path)
            if not self._queue(path, found_by_scan=found_by_scan, key=key):
                self.processed.discard(path)
                return False
        return True

    def _queue(
        self, path: Path, *, found_by_scan: bool = False, key: EntryKey | _Unread | None = _UNREAD
    ) -> bool:
        """Queue ``process_file_after_stable``; False if the executor is shut down.
        ``key``: the path's ``entry_key``, when the caller read it already."""
        if isinstance(key, _Unread):
            key = entry_key(path)
        with self._waiting_lock:
            known = self._waiting.get(path)
            if known is None or known.key != key:
                self._waiting[path] = _Wait(time.monotonic(), key)
        try:
            scan = {"found_by_scan": True} if found_by_scan else {}
            future = self.executor.submit(self.process_file_after_stable, path, **scan)
        except RuntimeError:
            self._end_wait(path)
            return False
        self._futures.add(future)
        future.add_done_callback(self._futures.discard)
        return True

    def _turn_of(self, fn: Callable[..., object], path: object = None, *_: object) -> Turn:
        if fn != self.process_file_after_stable or not isinstance(path, Path):
            return Turn()
        return file_turn(path, self.import_dir if self._follow_folder_links else None)

    def scan_existing(self, directory: Path | None = None) -> None:
        """Feed every existing entry but a folder under ``directory`` (default: the import dir)
        through the same path as a newly created file (a FIFO or a link too: the ingest says once
        why it is skipped); names that are neither audio nor archives are skipped."""
        root = directory or self.import_dir
        if not root.is_dir():
            return
        for path in self._candidates(root):
            self._submit_new(path, found_by_scan=True)

    def _candidates(self, root: Path) -> list[Path]:
        """Every entry but a folder under ``root`` whose name is audio or an archive, sorted.
        A folder whose files ``_submit_new`` refuses by the dot-folder rule is not walked.
        A watcher told to follow folder links also walks each link at the first level of its
        import folder as a root of its own, its paths below the link's own name (the link itself
        is no entry)."""
        entries = []
        roots = [root]
        linked: set[Path] = set()
        if self._follow_folder_links and root == self.import_dir:
            linked = set(self._linked_folders(root))
            roots.extend(sorted(linked))
        for top in roots:
            for folder, folders, names in top.walk(on_error=self._folder_unreadable):
                if self._stopping.is_set():
                    return []  # a walk ended by a stop is partial: it proves nothing
                folders[:] = [
                    name
                    for name in folders
                    if not under_dot_folder(folder / name / "file", self.import_dir)
                ]
                entries.extend(folder / name for name in names if folder / name not in linked)
                # Path.walk does not enter a link to a folder and lists it among the names.
                self._name_unfollowed_links(
                    path
                    for path in (folder / name for name in names + folders)
                    if path not in linked
                )
        found = []
        for path in sorted(entries):
            if self._stopping.is_set():
                return []
            if is_import_candidate(path) and not self._is_folder_itself(path):
                found.append(path)
        return found

    def _linked_folders(self, root: Path) -> list[Path]:
        """The links at the first level of ``root`` that lead to a folder (a user's import
        folder kept elsewhere) and are not under a dot-folder rule. Looked at with ``lstat``
        first; only a link is followed, once, to see that it ends at a folder. When the watcher
        knows the users' folders, only a link named after one is kept; the others are named to
        the operator by ``_name_unfollowed_links``."""
        found = []
        owned = self._owned_folders() if self._owned_folders is not None else None
        try:
            entries = sorted(root.iterdir())
        except OSError as exc:
            self._folder_unreadable(exc)
            return []
        for path in entries:
            if self._stopping.is_set():
                return []
            if under_dot_folder(path / "file", root):
                continue
            try:
                if owned is not None and path.name.casefold() not in owned:
                    continue
                if stat.S_ISLNK(os.lstat(path).st_mode) and stat.S_ISDIR(os.stat(path).st_mode):
                    found.append(path)
            except OSError:
                continue
        return found

    @staticmethod
    def _is_folder_itself(path: Path) -> bool:
        """True when ``path`` is a folder, read with ``lstat``: a link is not followed (its
        target may be on a mount that does not answer). A path that cannot be read is dropped."""
        try:
            return stat.S_ISDIR(os.lstat(path).st_mode)
        except OSError:
            return True

    def _name_unfollowed_links(self, paths: Iterable[Path]) -> None:
        """A symbolic link whose name is neither audio nor an archive is never followed:
        say so once per link (looked at with ``lstat`` only)."""
        for path in paths:
            try:
                if not stat.S_ISLNK(os.lstat(path).st_mode):
                    continue
            except OSError:
                continue
            if not is_import_candidate(path):
                name_unfollowed_link(path, self.import_dir)

    def _folder_unreadable(self, exc: OSError) -> None:
        """The walk's answer to a folder it cannot list (it goes on with the others):
        one warning per folder."""
        folder = Path(exc.filename)
        if f"folder {folder}" not in self._look_failures:
            self._look_failures.add(f"folder {folder}")
            base = self.import_dir.parent if folder == self.import_dir else self.import_dir
            logger.warning(
                "a folder could not be read: %s (%s); its files are not imported",
                _in_folder(folder, base),
                type(exc).__name__,
            )

    def look_again(self) -> int:
        """The regular look: walks the folder as the start-up scan does and offers each
        file this watcher has not taken up in this run at its current signature to the
        path an event takes (as a modify event would); returns how many it handed in.
        A file changed less than ``RESCAN_MIN_AGE_S`` ago is left to its event or the next look."""
        if self._stopping.is_set() or not self.import_dir.is_dir():
            return 0
        paths = self._candidates(self.import_dir)
        if self._stopping.is_set():
            return 0  # the walk may have been cut short: it cannot show that a path is gone
        now = self._rescan_clock()
        found = 0
        for path in paths:
            if self._stopping.is_set():
                break
            signature = look_signature(path)
            if signature is None or self._taken_up.get(path) == signature:
                continue
            # A file dated in the future goes to the worker, which waits its whole quiet window.
            if 0 <= now - signature.mtime_ns / 1e9 < RESCAN_MIN_AGE_S:
                continue
            if self._on_event(path):
                found += 1
        # The record holds only what is in the folder.
        seen = set(paths)
        for record in (self._taken_up, self._told_unreadable):
            for path in list(record):
                if path not in seen and _is_gone(path):
                    record.pop(path, None)
        if found == 1:
            operator_logger.warning(
                "1 file in the import folder was taken up by the regular look, not by a file event."
            )
        elif found:
            operator_logger.warning(
                "%d files in the import folder were taken up by the regular look, "
                "not by a file event.",
                found,
            )
        return found

    def _look_once(self) -> int:
        """One look; one that raises writes one warning per kind of failure, and the next
        look still runs."""
        try:
            return self.look_again()
        # Reason: A look that raises warns once per failure type, and the next look still runs.
        except Exception as exc:  # noqa: BLE001
            kind = type(exc).__name__
            if kind not in self._look_failures:
                self._look_failures.add(kind)
                logger.warning("the regular look at the import folder failed (%s)", kind)
            return 0

    def start_file_watcher(self) -> None:
        if self.observer is None or not self.observer.is_alive():
            observer = Observer()
            observer.schedule(self, str(self.import_dir), recursive=True)
            observer.start()
            # Kept only once it runs: stopping never meets an observer that never started.
            self.observer = observer
            operator_logger.info("File watcher started")

    def stop_file_watcher(self, timeout: float = 30.0) -> set[Future[bool]]:
        return stop_watchers([self], timeout)

    def handle_new_file(self, path: Path) -> ImportOutcome | None:
        return self.on_file(path)

    def waiting_count(self) -> tuple[int, float | None]:
        """The queued files plus those tried again after their last attempt, and the
        oldest one's wait start (monotonic seconds) or None. The record is counted as it is,
        with no look at the folder per file: a file removed by hand whose delete event was
        not seen stays counted until its record ends. A stopped watcher counts nothing."""
        if self._stopping.is_set():
            return 0, None
        with self._waiting_lock:
            starts = [started for started, _ in self._waiting.values()]
        return len(starts), min(starts, default=None)

    def _record_taken_up(self, path: Path) -> None:
        """The look leaves this version alone from now on (an attempt started or was refused)."""
        taken = look_signature(path)
        if taken is not None:
            self._taken_up[path] = taken

    def _tell_unreadable(self, path: Path) -> None:
        """One operator line per file and version the server cannot open for reading."""
        version = look_signature(path)
        if path in self._told_unreadable and self._told_unreadable[path] == version:
            return
        self._told_unreadable[path] = version
        operator_logger.warning(
            "The file %s in an import folder cannot be opened for reading by the "
            "server, so it was not imported; it is looked at again when it changes.",
            _in_folder(path, self.import_dir),
        )

    def _end_wait(self, path: Path) -> None:
        with self._waiting_lock:
            self._waiting.pop(path, None)

    def process_file_after_stable(self, path: Path, *, found_by_scan: bool = False) -> bool:
        """``found_by_scan``: a file the start-up or sign-up scan found may skip the quiet
        window when it was last changed longer ago than the window; a file an event announced
        waits the whole window whatever its modification time says."""
        key = entry_key(path)
        if _is_special(key):
            return self._hand_over_special(path, key)
        ready = self._await_ready(path, found_by_scan)
        if not ready.ok:
            return False
        stable = file_signature(path)
        self._record_taken_up(path)
        attempted = self._attempt(path, ready.slot)
        if attempted is None:
            return False
        self._after_changes(path, stable, *attempted)
        return True

    def _give_up(self, path: Path) -> None:
        """Forget ``path``: a later event or scan feeds it again."""
        self._end_wait(path)
        self.processed.discard(path)

    def _hand_over_special(self, path: Path, key: EntryKey) -> bool:
        """A FIFO, a link, a socket or a device: handed to the ingest at once,
        never waited on or opened (a FIFO would hold this worker)."""
        token = expected_special_entry.set(key)
        self._record_taken_up(path)
        try:
            self.handle_new_file(path)
        # Reason: Any ingest error for a special entry is logged and the entry given up.
        except Exception as exc:  # noqa: BLE001
            self._log_raised(path, exc)
            self._give_up(path)
            return False
        finally:
            expected_special_entry.reset(token)
        self._give_up(path)
        if entry_key(path) == key:
            self._skipped.remember(path, key)
        elif not self._stopping.is_set():
            self._submit_new(path)  # another entry now (a new file): the normal path, with its wait
        return True

    def _await_ready(self, path: Path, found_by_scan: bool) -> _Ready:
        """The quiet window, then (a loose file on a pool) one bulk slot; not ``ok`` when
        the path was given up or queued again."""
        while True:
            before = file_signature(path)
            quiet = wait_until_ready(
                path,
                stop=self._stopping,
                quiet_window=self.quiet_window_s,
                interval=self.poll_s,
                trust_age=found_by_scan,
            )
            if not quiet:
                self._not_ready(path, before)
                return _Ready(False)
            if self._stopping.is_set():
                self._give_up(path)
                return _Ready(False)
            if self.pool is None or is_archive(path):
                # An archive takes its own slots in the ingest: the unpack slot
                # first, with no pool slot held, then its one pool slot.
                return _Ready(True)
            # The import itself runs under one bulk slot. The re-check compares with what
            # the quiet window's last look saw.
            slot = acquire_for(
                self.pool, WorkSource.IMPORT_FOLDER, should_stop=self._stopping.is_set
            )
            if slot is None:
                # Stopped while waiting: forget it so the next start's scan feeds it again.
                self._give_up(path)
                return _Ready(False)
            if file_signature(path) == quiet:
                return _Ready(True, slot)
            # Changed while it waited for the slot: the slot
            # is given back and the file goes through the quiet window again.
            slot.release()

    def _not_ready(self, path: Path, before: FileSignature | None) -> None:
        """The wait timed out on a file still being written: its events were
        dropped while it waited, so it is queued again (still processed)."""
        after = file_signature(path)
        if (
            after is not None
            and after != before
            and not self._stopping.is_set()
            and self._queue(path)
        ):
            return
        # Not handled: forget it so a later scan feeds it again. A file gone is
        # no longer left behind nor waiting; one still there (unreadable now)
        # keeps the wait it was handed back from.
        self._end_wait(path)
        now = file_signature(path)
        if now is None:
            self._forget_wait(path)
            self._left_behind.pop(path, None)
        else:
            if not can_open_for_read(path):
                self._record_taken_up(path)  # refused: offered again once it changes
                self._tell_unreadable(path)
            if self._waiting_work is not None:
                self._waiting_work.again(path, now)
        self.processed.discard(path)

    def _attempt(
        self, path: Path, slot: Slot | None
    ) -> tuple[ImportOutcome | None, AttemptNote] | None:
        """One import of ``path``, with what it noted;
        None when it raised (the path is given up)."""
        outcome = None
        note = AttemptNote()
        token = attempt_note.set(note)
        try:
            if slot is None:
                outcome = self.handle_new_file(path)
            else:
                with tool_options(ToolOptions(held=slot, low_priority=True)):
                    outcome = self.handle_new_file(path)
        # Reason: Any ingest error is logged and the file may be tried again later.
        except Exception as exc:  # noqa: BLE001
            self._log_raised(path, exc)
            self._end_wait(path)
            self._after_attempt(path, None, note, None)
            self.processed.discard(path)
            return None
        finally:
            attempt_note.reset(token)
            if slot is not None:
                # Released once; a stopped job did not do its work and is not counted finished.
                slot.release(finished=outcome is not ImportOutcome.STOPPED)
        return outcome, note

    def _after_changes(
        self,
        path: Path,
        stable: FileSignature | None,
        outcome: ImportOutcome | None,
        note: AttemptNote,
    ) -> None:
        """Modify events during the attempt were dropped while the path was in
        ``processed``; a file still there but changed is tried again."""
        # Read first: a file that takes the name after this look is never recorded as left behind.
        identity = file_identity(path)
        after = file_signature(path)
        # A file tried again goes on waiting, but only while it is there (its delete event
        # met it in flight).
        if after is None or not note.is_tried_again(outcome):
            self._end_wait(path)
        if identity is not None and after is not None and after == stable:
            self._left_behind[path] = identity
        else:
            self._left_behind.pop(path, None)
        self._after_attempt(path, outcome, note, after if after == stable else None)
        if (
            after is not None
            and after != stable
            and not self._stopping.is_set()
            and self._queue(path)
        ):
            return
        self.processed.discard(path)
        # A modify event between that look and the discard was dropped: look once more.
        if file_signature(path) != after and not self._stopping.is_set():
            self._left_behind.pop(path, None)
            self._submit_new(path)

    def _after_attempt(
        self, path: Path, outcome: ImportOutcome | None, note: AttemptNote, left: _Left
    ) -> None:
        """A file left behind unchanged (``left``: its signature) by one of the outcomes that
        pass waits on the list, whose one line is the attempt's; any other end ends its wait, and
        the attempt's lines are written now, but for the sentences that promise a later try."""
        if self._waiting_work is not None and left is not None and note.is_tried_again(outcome):
            room = note.room if outcome is ImportOutcome.NO_SPACE else None
            self._waiting_work.wait(
                path,
                left,
                tuple(note.lines),
                functools.partial(self._feed_waiting, path, left),
                room=room,
                own=tuple(note.promises) or None,
            )
            # The lines on their own logger: each once per version while it waits.
            version, told = self._logged.get(path, (left, frozenset()))
            if version != left:
                told = frozenset()
            for own_logger, line in note.logged_lines:
                if line not in told:
                    own_logger.warning("%s", line)
            self._logged[path] = (left, told.union(line for _, line in note.logged_lines))
            return
        self._forget_wait(path)
        for own_logger, line in note.logged_lines:
            own_logger.warning("%s", line)
        # No wait was registered (the file is gone or changed, or the list is not
        # there): a line that says it is tried again later would not be true.
        for line in note.kept_lines():
            operator_logger.warning("%s", line)

    def _feed_waiting(self, path: Path, version: _Left) -> None:
        """The list's hand-back (on the list's own thread): the file, still there
        and the same, is submitted as an event for it would be; one gone or replaced
        no longer waits at this version (a changed file is the event path's)."""
        now = file_signature(path)
        if now is None and not _is_gone(path):
            # A look that failed (a mount that does not answer now) proves no change: it waits on.
            if self._waiting_work is not None:
                self._waiting_work.again(path, version)
            return
        if now != version:
            if self._waiting_work is not None:
                self._waiting_work.forget(path, version)
            if now is None and _is_gone(path):  # no longer left behind, nor waiting
                self._left_behind.pop(path, None)
                self._logged.pop(path, None)
                with self._submit_lock:
                    if path not in self.processed:
                        self._end_wait(path)
            return
        self._submit_new(path)

    def _forget_wait(self, path: Path) -> None:
        self._logged.pop(path, None)
        if self._waiting_work is not None:
            self._waiting_work.forget(path)

    def _log_raised(self, path: Path, exc: Exception) -> None:
        # Relative to the watched folder (it begins with the user's folder);
        # the traceback, whose error text may hold full paths, only at DEBUG.
        name = _in_folder(path, self.import_dir)
        logger.warning("import of %s raised %s", name, type(exc).__name__)
        logger.debug("import of %s raised %s", name, type(exc).__name__, exc_info=True)


def _is_gone(path: Path) -> bool:
    """True only when nothing is at ``path``; a look that fails otherwise is not "gone"."""
    try:
        os.lstat(path)
    except FileNotFoundError:
        return True
    except OSError:
        return False
    return False


def _is_special(key: EntryKey | None) -> TypeGuard[EntryKey]:
    """Whether an ``entry_key`` is of something neither a regular file nor a
    folder (a link is not followed). A missing path (None) is False."""
    return key is not None and not (stat.S_ISREG(key.kind) or stat.S_ISDIR(key.kind))


# A file is complete only after its size and mtime stay unchanged this long
# (a slow copy can pause between chunks for about a second).
STABILITY_QUIET_WINDOW_S = 2.0


class _Poll(TypedDict, total=False):
    """``wait_until_stable``'s keywords that ``wait_until_ready`` passes on when given."""

    interval: float
    wall_clock: None


def wait_until_ready(
    path: Path,
    *,
    stop: threading.Event | None = None,
    quiet_window: float | None = None,
    interval: float | None = None,
    trust_age: bool = False,
) -> FileSignature | None:
    """The signature the quiet window last saw, or None when the file did not settle
    or cannot be opened. ``trust_age``: a file last changed longer ago than the window
    may skip it (only the scan's files)."""
    # An interval left out keeps ``wait_until_stable``'s own default.
    poll: _Poll = {} if interval is None else {"interval": interval}
    if not trust_age:
        poll["wall_clock"] = None
    signature = wait_until_stable(path, stop=stop, quiet_window=quiet_window, **poll)
    if signature is None or not can_open_for_read(path):
        return None
    return signature


def wait_until_stable(
    path: str | Path,
    timeout: int = 60,
    interval: float = 0.2,
    *,
    quiet_window: float | None = None,
    stop: threading.Event | None = None,
    clock: Callable[[], float] = time.monotonic,
    wall_clock: Callable[[], float] | None = time.time,
) -> FileSignature | None:
    """The signature the last look saw once the file held still for the quiet window;
    None when it did not (a stop, the time-out, a file gone, unreadable or a folder)."""
    if quiet_window is None:
        quiet_window = STABILITY_QUIET_WINDOW_S
    operator_logger.debug("Starting stable check for %s", Path(path).name)

    start_time = clock()
    signature = None
    first_seen = start_time
    while clock() - start_time < timeout:
        if stop is not None and stop.is_set():
            return None
        try:
            st = os.stat(path)
        except OSError:
            # Missing, or permission errors / transient filesystem issues.
            return None
        if stat.S_ISDIR(st.st_mode):
            return None

        now = clock()
        current = FileSignature(st.st_size, st.st_mtime_ns)
        if current != signature:
            signature = current
            first_seen = now
        elif now - first_seen >= quiet_window or (
            wall_clock is not None and wall_clock() - st.st_mtime_ns / 1e9 >= quiet_window
        ):
            # Two looks agree, and the file was quiet the whole window (by the clock) or was
            # last changed longer ago than the window (an old file: no window left to wait;
            # with no wall clock, only the window counts).
            operator_logger.debug("File %s is stable", Path(path).name)
            return signature

        if stop is not None:
            if stop.wait(interval):
                return None
        else:
            time.sleep(interval)

    return None


def can_open_for_read(path: Path) -> bool:
    """Whether ``path`` is a regular file that opens for reading, found
    without waiting: never a FIFO, a device, a socket, a link or a folder."""
    try:
        with open_regular_file(path):
            return True
    # Reason: A file that fails to open for any reason is not readable.
    except Exception:  # noqa: BLE001
        return False


class ImportFolderLook(WorkerThread):
    """The regular look of the import folders, one worker for both watchers: every
    ``RESCAN_INTERVAL_S`` it runs each watcher's look in turn, the shared import folder
    first, then the folder of the users' import folders.

    A look that raises is warned about by its watcher (one warning per kind) and the next
    watcher's look still runs. A stop ends the wait at once, and a look between two entries of its
    walk (each look reads the shared import stop flag). A walk that hangs on a dead mount holds up
    the other folder's look too until it returns, and the stop cannot end it. Its join is the
    application's one deadline for its workers."""

    thread_name = "import-folder-look"

    def __init__(
        self, watchers: Iterable[FileWatcher], *, interval_s: float = RESCAN_INTERVAL_S
    ) -> None:
        super().__init__()
        self._watchers = tuple(watchers)
        self._interval_s = interval_s

    def _first_wait_s(self) -> float | None:
        return self._interval_s

    def run_step(self) -> float:
        for watcher in self._watchers:
            if self._stop.is_set():
                break
            watcher._look_once()
        return self._interval_s


def stop_watchers(watchers: Sequence[FileWatcher], timeout: float = 30.0) -> set[Future[bool]]:
    """Stop watchers together: all stop accepting work first, then all running
    ingests are drained against one deadline. Returns the ingests still running."""
    deadline = time.monotonic() + timeout
    for watcher in watchers:
        watcher._stopping.set()
        if watcher.observer is not None:
            watcher.observer.stop()
            watcher.observer.join(timeout=max(0.0, deadline - time.monotonic()))
            if watcher.observer.is_alive():
                # It only feeds a stopped watcher and holds no lock: leave it.
                logger.warning(
                    "File watcher observer did not end within %ss; left running", timeout
                )
            watcher.observer = None
            operator_logger.info("File watcher stopped")
        watcher.executor.shutdown(wait=False, cancel_futures=True)
    pending = {f for w in watchers for f in list(w._futures) if not f.done()}
    not_done: set[Future[bool]] = set()
    if pending:
        logger.info("File watcher waiting for %d running ingest(s)", len(pending))
        _, not_done = wait(pending, timeout=max(0.0, deadline - time.monotonic()))
        if not_done:
            logger.warning(
                "File watcher stop timed out after %ss: %d ingest(s) still running",
                timeout,
                len(not_done),
            )
            return set(not_done)
    for watcher in watchers:
        watcher.executor.shutdown(wait=True)
    return set()

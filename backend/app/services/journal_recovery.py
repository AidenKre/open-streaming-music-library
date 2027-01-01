"""Recovery of the edit journal while the server runs, and the facts both recoveries read.

An ``edit_journal`` row records a change of a track's master file that a writer
(a tag edit, a conversion; ``master_replace``) may not have finished. A
"relocate" row with only ``new_path`` is instead the note of an import. Two
recoveries settle such rows, with different rules:

- **Runtime recovery, here** (``reconcile_one``): before the same track's next
  edit or conversion, under its lock (``finish_track_journal_rows``), and at the
  journal finisher's regular pass (``finish_kept_journal_rows``). It never deletes a
  library file (except an old master this process remembered,
  ``PendingOldMasters``, after a durable point) and never places converted
  bytes; a row that needs that waits for start-up (``JournalRecoveryDeferred``).
- **Start-up recovery** is ``journal_settle``: it settles every row.

Both read the same facts, defined here once: whether a path is a regular file,
whether it is the track's current master, the identity mark, the replay of a
staged copy, and the job a same-file conversion's row belongs to (its id in the
staged file's name). What only start-up recovery needs (the texts it ends such
a job with, and how it ends it) is in ``journal_settle``. ``file_identity``
(which file a name is, with its size and times) is read here and by the
conversion's undo of a refused swap.

``track_editor.py`` also exports the public names (``PendingOldMasters``,
``finish_track_journal_rows``, ``reached_durable_point``,
``JournalOwnershipUnproven``, ``JournalRecoveryDeferred``).
"""

import logging
import os
import stat
import threading
from collections.abc import Callable
from pathlib import Path
from typing import Optional, TypeGuard

from app.core.durable_fs import fsync_file
from app.core.internal_dirs import STAGING
from app.core.operator_log import operator_logger
from app.core.permission_refusal import (
    OPEN_FOR_WRITING,
    permission_refusal,
    report_permission_refusal,
)
from app.database import ANY_OWNER
from app.database.database import Database
from app.library import Library, library_root
from app.services.file_ops import flush_move, prune_empty_dirs
from app.services.identity_wakeup import Notifier
from app.services.keyed_locks import LocksBusy
from app.services.path_sanitize import assert_within
from app.services.track_locks import TrackLocks

# These functions log under track_editor.py's logger name.
logger = logging.getLogger("app.services.track_editor")


def kept_row_subject(database: Database, entry: dict, music_library_dir: Path) -> str:
    """The end of a line about a kept row: its file, its person and what waits."""
    raise NotImplementedError


def finish_track_journal_rows(
    library: Library,
    uuid_id: str,
    music_library_dir: Path,
    identity_signal: Notifier | None,
    pending_old_masters: "PendingOldMasters | None",
) -> PermissionError | None:
    """Finish this track's kept journal rows at runtime (``reconcile_one``).
    The caller holds the track lock; a row that cannot finish stays. Returns the
    first refusal of access that kept one."""
    refusal = None
    for entry in library.list_journal_entries():
        if entry["uuid_id"] != uuid_id:
            continue
        try:
            reconcile_one(
                library.unbound_database,
                entry,
                music_library_dir,
                identity_signal,
                pending_old_masters=pending_old_masters,
            )
        # Reason: One kept journal entry that cannot be finished must not stop the others.
        except Exception as e:  # noqa: BLE001
            logger.warning(
                "could not finish kept journal entry %s: %s",
                entry["id"],
                type(e).__name__,
            )
            refused = permission_refusal(e)
            if refused is not None:
                refusal = refusal or refused
                # Named once per start. The refused file is the old one, whether
                # it was to be replaced or deleted.
                database = library.unbound_database
                report_permission_refusal(
                    user_id=entry["owner_id"],
                    root=library_root(music_library_dir, database.get_user(entry["owner_id"])),
                    path=entry["old_path"],
                    attempt=OPEN_FOR_WRITING,
                    exc=refused,
                )
    return refusal


def reached_durable_point(database: Database, *, wait: bool = True) -> bool:
    """Whether every committed transaction is on disk; a failure counts as no.
    ``wait=False`` asks once without waiting (``make_durable(timeout=0)``)."""
    try:
        if not wait:
            return bool(database.make_durable(timeout=0))
        return bool(database.make_durable())
    # Reason: A durable point that fails for any reason counts as not reached.
    except Exception as e:  # noqa: BLE001
        logger.warning("durable point failed: %s", type(e).__name__)
        return False


def reconcile_one(
    database: Database,
    entry: dict,
    music_library_dir: Path,
    identity_signal: Notifier | None = None,
    *,
    pending_old_masters: Optional["PendingOldMasters"] = None,
) -> None:
    # Recovery while the server is up (startup settles rows in ``journal_settle``):
    # it never deletes a library file and never places converted bytes (rows that
    # need that wait for startup).
    root = row_root(database, entry, music_library_dir)
    intent = entry["intent"]
    if intent == "relocate":
        _reconcile_relocate(
            database,
            entry,
            root,
            identity_signal,
            pending_old_masters=pending_old_masters,
        )
    elif intent == "inplace":
        _reconcile_inplace(database, entry, identity_signal)
    elif intent == "convert":
        # A conversion's extension change (e.g. .flac -> .m4a) is physically
        # the same situation _reconcile_relocate already handles; a
        # same-codec re-encode (path unchanged) is exactly _reconcile_inplace.
        if entry["new_path"] and entry["new_path"] != entry["old_path"]:
            _reconcile_relocate(
                database,
                entry,
                root,
                identity_signal,
                pending_old_masters=pending_old_masters,
            )
        else:
            _reconcile_inplace(database, entry, identity_signal)
    else:
        # Unknown intent (shouldn't happen) — drop it so it can't loop forever.
        database.delete_journal_entry(entry["id"], owner_id=entry["owner_id"])


def row_root(
    database: Database,
    entry: dict,
    music_library_dir: Path,
    check: Callable[[str, Path], None] = assert_within,
) -> Path:
    """The row owner's library root, after ``check`` shows that every path of the
    row lies inside it (the staged copy inside the staging dir); before any disk
    touch. Startup checks the entries themselves (``assert_name_within``): it
    never follows a symlink at a row's path, it settles around it."""
    root = library_root(music_library_dir, database.get_user(entry["owner_id"]))
    for key in ("old_path", "new_path"):
        if entry[key]:
            check(entry[key], root)
    if entry["temp_path"]:
        check(entry["temp_path"], Path(music_library_dir) / STAGING)
    return root


def mark_identity_stale(database: Database, entry: dict, identity_signal: Notifier | None) -> None:
    """Mark by the journal intent (convert -> every layer, else tag_write), in the
    row owner's own short txn, then wake the worker if a row was marked."""
    reason = "conversion" if entry["intent"] == "convert" else "tag_write"
    if (
        database.mark_audio_identity_stale(entry["uuid_id"], reason, owner_id=entry["owner_id"])
        and identity_signal is not None
    ):
        identity_signal.notify()


class PendingOldMasters:
    """Old masters this process kept because the commit that replaced them was not
    yet durable or their deletion was refused, keyed by journal row. Runtime
    recovery deletes one only while the file at its path is still that same file
    object. After a refused deletion its ctime does not count."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._files: dict[tuple, tuple] = {}

    def remember(self, entry: dict, path: str | Path) -> None:
        identity = file_identity(path)
        if identity is not None:
            with self._lock:
                self._files[_row_key(entry)] = identity

    def deletion_refused(self, entry: dict) -> None:
        """Leave ctime out of this file's identity: the repair of the rights that
        allows the deletion (chown, chmod) changes it."""
        with self._lock:
            identity = self._files.get(_row_key(entry))
            if identity is not None:
                self._files[_row_key(entry)] = identity[:4]  # all but ctime

    def holds(self, entry: dict) -> bool:
        with self._lock:
            return _row_key(entry) in self._files

    def is_same_file(self, entry: dict, path: str | Path) -> bool:
        with self._lock:
            identity = self._files.get(_row_key(entry))
        found = file_identity(path)
        return identity is not None and found is not None and found[: len(identity)] == identity

    def forget(self, entry: dict) -> None:
        with self._lock:
            self._files.pop(_row_key(entry), None)


def file_identity(path: str | Path, *, follow: bool = False) -> tuple | None:
    """A regular file's or a symbolic link's own (lstat) device, inode, size,
    mtime, ctime; None otherwise. Removing a link removes only its name.
    ``follow``: those of the file the path reads as (a link's target) instead."""
    try:
        st = os.stat(path) if follow else os.lstat(path)
    except OSError:
        return None
    if not (stat.S_ISREG(st.st_mode) or stat.S_ISLNK(st.st_mode)):
        return None
    return (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)


class JournalOwnershipUnproven(Exception):
    """Recovery could not show that the file at a journal row's ``new_path`` is
    the row's own output, so the file and the row are left as they are."""


class JournalRecoveryDeferred(Exception):
    """A journal row that only startup recovery may finish; it is kept."""


class EarlierChangeRefused(Exception):
    """An earlier file operation on the track could not be finished because
    permission is still refused: the edit was not made."""


class _ConversionFileUnproven(JournalRecoveryDeferred):
    """A same-file convert row whose track's recorded size does not show which
    file is on disk (``_conversion_file_unproven``): kept for the next start."""


def _defer_unlink(path: str, current: str | None, entry: dict) -> None:
    """Runtime recovery never deletes a library file: raise if a file that is not
    the track's master sits at ``path`` (the row waits for startup)."""
    if os.path.lexists(path) and not is_current_master(path, current):
        raise JournalRecoveryDeferred(f"journal entry {entry['id']} waits for startup recovery")


def _finish_old_master_at_runtime(
    database: Database,
    entry: dict,
    old_path: str,
    current: str,
    root: Path,
    pending_old_masters: PendingOldMasters | None,
) -> None:
    """Delete an old master this process remembered, once the commit is durable
    and only while it is still the same file; otherwise defer like any row."""
    if (
        pending_old_masters is not None
        and pending_old_masters.holds(entry)
        and os.path.lexists(old_path)
    ):
        if pending_old_masters.is_same_file(entry, old_path):
            if not reached_durable_point(database):
                raise JournalRecoveryDeferred(
                    f"journal entry {entry['id']} waits for a database flush"
                )
            # Again after the point: an outside change during the checkpoint.
            if pending_old_masters.is_same_file(entry, old_path):
                try:
                    Path(old_path).unlink(missing_ok=True)  # a link: only its name
                except PermissionError:
                    pending_old_masters.deletion_refused(entry)
                    raise
                prune_empty_dirs(Path(old_path).parent, root)
                return
        pending_old_masters.forget(entry)
    _defer_unlink(old_path, current, entry)


def _reconcile_relocate(
    database: Database,
    entry: dict,
    root: Path,
    identity_signal: Notifier | None = None,
    *,
    pending_old_masters: Optional["PendingOldMasters"] = None,
) -> None:
    # Whether the DB commit landed is the source of truth: if file_path == the
    # journal's new_path the move is durable → finish (delete the old master);
    # otherwise the move never committed → revert (delete the new copy, keep old).
    current = database.get_track_file_path(entry["uuid_id"], owner_id=entry["owner_id"])
    old_path, new_path, temp_path = entry["old_path"], entry["new_path"], entry["temp_path"]
    if current is not None and current == new_path:
        if not (is_regular_file(new_path) and not _temp_present(entry)):
            raise JournalOwnershipUnproven("the moved file is not at its new location")
        # Our old master goes, unless another track's master has since landed
        # at that path.
        if (
            old_path
            and not database.track_path_in_use(
                old_path, owner_id=ANY_OWNER, exclude_uuid=entry["uuid_id"]
            )
            and not is_current_master(old_path, current)
        ):
            _finish_old_master_at_runtime(
                database, entry, old_path, current, root, pending_old_masters
            )
        mark_identity_stale(database, entry, identity_signal)
    else:
        if (
            _temp_present(entry) or (new_path and os.path.lexists(new_path))
        ) and not is_regular_file(current):
            raise JournalOwnershipUnproven("the track's file is missing")
        if new_path:
            # Revert: delete the new copy only when it is shown to be this row's own.
            # A staged temp that still exists means the move never happened, so
            # whatever sits at new_path is not ours. A consumed temp means the move
            # happened, which makes the file ours unless a track's master is that
            # path. With no recorded temp nothing shows ownership.
            if temp_path and Path(temp_path).exists():
                pass
            elif temp_path and not database.track_path_in_use(
                new_path, owner_id=ANY_OWNER, exclude_uuid=entry["uuid_id"]
            ):
                # The new copy is this row's own, but a running server never
                # deletes a library file: the row waits for startup (unless the
                # path is another spelling of the track's own master).
                _defer_unlink(new_path, current, entry)
            else:
                raise JournalOwnershipUnproven(
                    "cannot show that the file at the new location is the output of "
                    f"journal entry {entry['id']}"
                )
    # A folder the operation left with nothing in it goes (the old master's, when
    # an interrupted finish removed the file and not the folder; the new path's,
    # when the move is taken back after its folder was made). Only an empty
    # folder is ever removed, and it goes while the row still exists: after the
    # row nothing would tell the next start about it.
    for path in (old_path, new_path):
        if path and not os.path.lexists(path):
            prune_empty_dirs(Path(path).parent, root)
    # Then the row, then its staged copy. Killed between the two, a staged copy
    # no row names is left, which the next start removes. The other order would
    # leave a row without its copy, which recovery reads as "the move happened":
    # a file that later appears at the new path would be removed as this row's
    # own.
    database.delete_journal_entry(entry["id"], owner_id=entry["owner_id"])
    if temp_path:
        Path(temp_path).unlink(missing_ok=True)
    if pending_old_masters is not None:
        pending_old_masters.forget(entry)


def is_regular_file[P: str | os.PathLike[str]](path: P | None) -> TypeGuard[P]:
    """Whether ``path`` is a regular file (a symlink is not)."""
    if not path:
        return False
    try:
        return stat.S_ISREG(os.lstat(path).st_mode)
    except OSError:
        return False


def is_current_master(path: str, current: str | None) -> bool:
    """Whether ``path`` is the same file as the track's current master."""
    if not current:
        return False
    try:
        return os.path.samefile(path, current)
    except OSError:
        return False


def _reconcile_inplace(
    database: Database, entry: dict, identity_signal: Notifier | None = None
) -> None:
    old_path, temp_path = entry["old_path"], entry["temp_path"]
    convert = entry["intent"] == "convert"
    if _swap_job_failed(database, entry):
        # Its job's own swap failed: only the next start may settle the row (it
        # proves the swap, bumps the revision and settles the job), also when the
        # staged file has gone missing meanwhile.
        raise JournalRecoveryDeferred(f"journal entry {entry['id']} waits for startup recovery")
    # The DB is already committed for in-place; only the atomic replace may be
    # pending. If the staged temp still exists, redo it; otherwise it's done.
    if temp_path and old_path and Path(temp_path).exists():
        if convert:
            # Converted bytes change the audio; only startup evicts encoded caches.
            raise JournalRecoveryDeferred(f"journal entry {entry['id']} waits for startup recovery")
        current = database.get_track_file_path(entry["uuid_id"], owner_id=entry["owner_id"])
        if current != old_path:
            # The track moved on (or is gone): the staged bytes are stale and
            # old_path may now hold another track. Drop the temp, write nothing,
            # unless the track's own file is missing: the temp may be its last copy.
            if not is_regular_file(current):
                raise JournalOwnershipUnproven("the track's file is missing")
            logger.warning(
                "journal entry %s: track no longer at its recorded path; "
                "discarding its staged temp",
                entry["id"],
            )
            Path(temp_path).unlink(missing_ok=True)
            database.delete_journal_entry(entry["id"], owner_id=entry["owner_id"])
            return
        if database.track_path_in_use(old_path, owner_id=ANY_OWNER, exclude_uuid=entry["uuid_id"]):
            # Another track's file is at the path (this track's master vanished
            # and something else landed there): never write over it.
            raise JournalOwnershipUnproven("another track's file is at the path")
        if not is_regular_file(temp_path):
            raise JournalOwnershipUnproven("the staged copy is not a regular file")
        replay_staged_copy(Path(temp_path), Path(old_path))
    if convert and _conversion_file_unproven(database, entry):
        # The catalog may hold the converted columns over the original: only the
        # next start, which reads the file, may settle the row (every runtime path).
        raise _ConversionFileUnproven(f"journal entry {entry['id']} waits for startup recovery")
    mark_identity_stale(database, entry, identity_signal)
    database.delete_journal_entry(entry["id"], owner_id=entry["owner_id"], late_file=not convert)


def replay_staged_copy(temp: Path, target: Path) -> None:
    """Redo an in-place row's replace: flush the staged copy, then put it in place."""
    fsync_file(temp)
    os.replace(temp, target)
    flush_move(target, temp)


def _swap_job_failed(database: Database, entry: dict) -> bool:
    """Whether a same-file convert row belongs to a job its own failed swap left
    failed: only startup settles such a row."""
    if entry["intent"] != "convert":
        return False
    if entry["new_path"] and entry["new_path"] != entry["old_path"]:
        return False
    job_id = entry["conversion_job_id"]
    if job_id is None:
        return False
    job = database.get_conversion_job(job_id, owner_id=entry["owner_id"])
    return job is not None and job["uuid_id"] == entry["uuid_id"] and job["status"] == "failed"


def swap_waits_for_start(library: Library, uuid_id: str) -> bool:
    """Whether a kept row of this track is one ``_swap_job_failed`` leaves to
    the next start."""
    return any(
        entry["uuid_id"] == uuid_id and _swap_job_failed(library.unbound_database, entry)
        for entry in library.list_journal_entries()
    )


def finish_kept_journal_rows(
    database: Database,
    music_library_dir: Path,
    track_locks: TrackLocks,
    identity_signal: Notifier | None = None,
    *,
    reported: set[tuple] | None = None,
    pending_old_masters: PendingOldMasters | None = None,
) -> int:
    """Finish journal rows kept after a failed identity mark, in a running server.

    Only a row whose staged temp is gone (empty or missing: the file operation is
    over) is considered, or an in-place (tag edit) row whose staged copy is still
    there (its swap was refused: runtime recovery replays it), and only while no
    writer holds the track's lock (every journal writer holds it, so a held lock
    means one is in flight and the row is skipped). Under the lock the row is
    re-read and re-checked, then finished through runtime recovery
    (``reconcile_one``). A failure leaves the row for the next pass or for
    startup. ``reported`` (a set the caller keeps across passes) logs a row that
    keeps failing once, not on every pass; it is keyed by (id, uuid, created_at),
    and forgets rows that are gone, so it holds only rows still in the journal.
    A row whose track is pending deletion is left for later, and so is the note of
    an import.
    Returns the number of rows finished."""
    finished = 0
    entries = database.list_journal_entries(owner_id=ANY_OWNER)
    if reported is not None:
        reported.intersection_update(_row_key(e) for e in entries)
    for entry in entries:
        # The note of an import: under way, or the next start finishes it.
        if entry["intent"] == "relocate" and entry["old_path"] is None:
            continue
        if _temp_present(entry) and entry["intent"] != "inplace":
            continue
        try:
            with track_locks.lock_all((entry["uuid_id"],), 0):
                current = database.get_journal_entry(entry["id"], owner_id=ANY_OWNER)
                if current is None or (_temp_present(current) and current["intent"] != "inplace"):
                    continue
                if database.is_pending_deletion(current["uuid_id"], owner_id=current["owner_id"]):
                    continue
                reconcile_one(
                    database,
                    current,
                    music_library_dir,
                    identity_signal,
                    pending_old_masters=pending_old_masters,
                )
                finished += 1
        except LocksBusy:
            continue
        except _ConversionFileUnproven:
            # Kept for the next start, which reads the file; nothing changed here.
            if reported is None or _row_key(entry) not in reported:
                operator_logger.warning(
                    "a conversion's unfinished record for one track is kept: the track "
                    "cannot be edited or converted until the server is next started, "
                    "and the start settles it when it can read the file"
                )
                if reported is not None:
                    reported.add(_row_key(entry))
        except Exception as e:  # noqa: BLE001 - the row stays for the next pass or startup
            if reported is None or _row_key(entry) not in reported:
                logger.warning(
                    "journal finish failed for entry %s: %s", entry["id"], type(e).__name__
                )
                if reported is not None:
                    reported.add(_row_key(entry))
    return finished


def _conversion_file_unproven(database: Database, entry: dict) -> bool:
    """Whether a same-file convert row's evidence does not show which file is on
    disk: the track's recorded size is unknown or differs from the file's (one
    read of the track, one lstat). Unknown is not a match; a track that is gone
    has nothing to protect. ``_reconcile_inplace`` asks only for a convert row
    whose staged file is gone and whose job's own swap did not fail."""
    track_file = database.get_track_file(entry["uuid_id"], owner_id=entry["owner_id"])
    if track_file is None:
        return False
    recorded = track_file.size
    if recorded is None:
        return True
    if not entry["old_path"]:
        return True
    try:
        st = os.lstat(entry["old_path"])
    except OSError:
        return True
    return not stat.S_ISREG(st.st_mode) or st.st_size != recorded


def _row_key(entry: dict) -> tuple:
    return (entry["id"], entry["uuid_id"], entry["created_at"])


def _temp_present(entry: dict) -> bool:
    return bool(entry["temp_path"]) and Path(entry["temp_path"]).exists()

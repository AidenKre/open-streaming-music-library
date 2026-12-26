"""The sequence that puts tracks' new master files at new paths.

A tag edit that changes the artist or album, of one track or of a batch
(``TrackEditor``), and a conversion to another extension
(``ConversionOrchestrator``) replace a track's master by a staged copy that ends
up at another path. ``move_all_to_new_paths`` is that sequence, written once, for
any number of tracks and one commit; ``move_to_new_path`` is it for one track.
What differs between the callers is passed in or stays with them: the journal
intent, the database commit, what happens right after the commit (a conversion
evicts the encoded caches), how a released staged copy is dropped (the editor
deletes it at once; the conversion leaves it to its ``finally``, after its lock
and its log line), their error types and log lines, the track locks (the caller
holds them for the whole call) and the checks that every path lies inside the
owner's root.

What the sequence guarantees (the crash matrix ``tests/test_master_replace_*``
stops it before every step):

- no track is given a path another track's row names, even with no file there
  (refused like a file at the path, before the journal row is written; a row
  that comes to name it after that is refused by the database at the commit,
  which is undone like any commit that raises and answered the same way);
- the journal rows exist, all saved in one commit, and one flush of them was tried,
  before a file appears at a new path;
- from the call on the staged copy is the journal's: the caller may drop it
  only when the sequence says so (``release_staged``), which it does only
  after the row is gone or was never written (recovery reads "staged copy
  present" as "the move never happened");
- every move is flushed before the commit, each folder once after the last move;
- a move that fails or a commit that raises undoes every move: the copies go back
  to staging (or are deleted), the rows are deleted, then the staged copies are
  released;
- after the commit an old master is deleted only after a durable point;
  otherwise it stays with its row and is remembered for the running server.

A same-path replace (an edit or a conversion that keeps the path) is not here:
each caller does its own.
"""

import contextlib
import logging
import os
from collections.abc import Callable, Iterable, Iterator, Mapping, Sequence
from dataclasses import dataclass
from itertools import batched
from pathlib import Path, PurePath
from typing import TypeVar

from app.core.operator_log import operator_logger
from app.core.owner import ANY_OWNER
from app.core.permission_refusal import OPEN_FOR_WRITING, report_permission_refusal
from app.database.core import TrackPathTaken, _fold_path
from app.database.database import Database
from app.database.track_writes import JournalRow
from app.library import Library
from app.services.file_ops import (
    flush_moves,
    is_occupied,
    move_back,
    move_file,
    prune_empty_dirs,
)
from app.services.journal_recovery import (
    PendingOldMasters,
    is_current_master,
    reached_durable_point,
)

# These functions log under track_editor.py's logger name.
logger = logging.getLogger("app.services.track_editor")

T = TypeVar("T")

# How many files an edit finishes with one commit and one flush of their folders.
FILES_PER_GROUP = 100


def groups[T](items: Iterable[T]) -> Iterator[tuple[T, ...]]:
    """``items`` in runs of ``FILES_PER_GROUP``."""
    return batched(items, FILES_PER_GROUP)


@dataclass(frozen=True)
class Move:
    """One track's master on its way to a new path: the flushed ``staged`` copy
    goes to ``dest``, in place of the master at ``source``. A conversion's has its job."""

    uuid_id: str
    intent: str
    source: Path
    dest: Path
    staged: Path
    conversion_job_id: int | None = None


class MoveRefused(Exception):
    """The staged copy could not be placed at the new path. Nothing changed: the
    journal row is gone again (or was never written) and the staged copy was
    released. ``reason`` tells why: ``PATH_RECORDED`` when another track's row
    names the new path (at the question or at the commit), ``OCCUPIED`` when
    something no track names lies there or in place of a folder above it,
    ``NOT_PLACED`` when the move itself was refused (an operating-system error).
    ``uuid_id`` is the track whose path or move was refused, ``move`` the one not
    placed. ``refusal`` keeps the system's
    ``PermissionError`` when the move was refused by permission, else None."""

    PATH_RECORDED = "path_recorded"
    OCCUPIED = "occupied"
    NOT_PLACED = "not_placed"

    def __init__(
        self,
        reason: str,
        *,
        uuid_id: str | None = None,
        move: Move | None = None,
        refusal: PermissionError | None = None,
    ) -> None:
        super().__init__(reason)
        self.reason = reason
        self.uuid_id = uuid_id
        self.move = move
        self.refusal = refusal


def _refused_path(error: PermissionError, root: Path, fallback: Path) -> Path:
    """The path a refusal of access names (its ``filename``, else its
    ``filename2``) when it lies under ``root``, the user's library folder;
    else ``fallback``. The server's own staging folder is never named."""
    for name in (error.filename, error.filename2):
        if name is None:
            continue
        try:
            path = PurePath(os.fsdecode(name))
        except TypeError:
            continue
        if path.is_relative_to(PurePath(root)):
            return Path(path)
    return fallback


def report_move_refusal(library: Library, root: Path, dest: Path, refusal: PermissionError) -> None:
    """The operator's line for a ``MoveRefused.refusal``: the path it names
    under ``root``, else ``dest``."""
    report_permission_refusal(
        user_id=library.owner_id,
        root=root,
        path=_refused_path(refusal, root, dest),
        attempt=OPEN_FOR_WRITING,
        exc=refusal,
    )


def _on_each[I](items: Iterable[I], act: Callable[[I], object]) -> list[OSError]:
    """``act`` on every item, also after one is refused; the refusals."""
    refused: list[OSError] = []
    for item in items:
        try:
            act(item)
        except OSError as e:
            refused.append(e)
    return refused


def delete_copies(paths: Iterable[Path]) -> None:
    """Delete every staged copy. One that cannot be deleted does not keep the
    others; the first refusal is raised at the end."""
    refused = _on_each(paths, lambda path: path.unlink(missing_ok=True))
    if refused:
        raise refused[0]


def end_rows[I](
    items: Sequence[I], end: Callable[[Sequence[I]], None], kept: Callable[[I, Exception], None]
) -> list[I]:
    """``end`` the journal rows of all items in one commit. When that is refused,
    each in its own, so only a row whose own commit is refused stays: ``kept``
    gets its item and the error. The items whose rows stayed."""
    if not items:
        return []
    with contextlib.suppress(Exception):
        end(items)
        return []
    stayed: list[I] = []
    for item in items:
        try:
            end((item,))
        # Reason: The files are in place already; a row that stays is settled later.
        except Exception as e:  # noqa: BLE001
            kept(item, e)
            stayed.append(item)
    return stayed


def move_to_new_path[T](
    library: Library,
    move: Move,
    *,
    root: Path,
    commit: Callable[[], T],
    release_staged: Callable[[], None],
    pending_old_masters: PendingOldMasters,
    after_commit: Callable[[], None] = lambda: None,
) -> T:
    """``move_all_to_new_paths`` for one track."""
    return move_all_to_new_paths(
        library,
        [move],
        root=root,
        commit=commit,
        release_staged=lambda _move: release_staged(),
        pending_old_masters=pending_old_masters,
        after_commit=after_commit,
    )


def refuse_taken_paths(library: Library, paths: Iterable[tuple[str, Path]]) -> None:
    """Raise ``MoveRefused`` (``PATH_RECORDED``) when a new path, given as (track,
    path), is another track's: named by its row, or given twice here.

    Any owner's row counts, and any spelling a caseless disk reads as the same
    name, even when no file is there: that track's master is missing, and a
    later deletion of either track would take the other's file."""
    claims = [(uuid_id, str(path)) for uuid_id, path in paths]
    taken = library.unbound_database.uuids_with_path_in_use(claims, owner_id=ANY_OWNER)
    wanted: set[str] = set()
    for uuid_id, path in claims:
        name = _fold_path(path)
        if name in wanted or uuid_id in taken:
            raise MoveRefused(MoveRefused.PATH_RECORDED, uuid_id=uuid_id)
        wanted.add(name)


def move_all_to_new_paths[T](
    library: Library,
    moves: Sequence[Move],
    *,
    root: Path,
    commit: Callable[[], T],
    release_staged: Callable[[Move], None],
    pending_old_masters: PendingOldMasters,
    after_commit: Callable[[], None] = lambda: None,
) -> T:
    """Place every staged copy at its new path, then ``commit`` once: it points
    every track at its ``dest`` in the database, and its answer is returned. The
    caller holds the tracks' locks and has checked the paths. From this call on
    the caller must not drop a staged copy unless ``release_staged`` was called
    for its move (no journal row names it any more, and it was not moved into the
    library). Raises ``MoveRefused`` when a copy cannot be placed or the database
    refuses a ``dest`` at the commit (``TrackPathTaken``), and whatever else
    ``commit`` raises, after undoing every move. No move at all is only the
    commit."""
    entries: dict[Move, int] = {}
    placed: dict[Move, bool] = {}  # the moves tried, and whether each was made

    def undo() -> None:
        _undo_moves(library, moves, entries, placed, root, release_staged)

    # Journal the moves BEFORE doing them: a crash in the move↔commit window is
    # reverted (DB not advanced) or finished (DB advanced) at startup.
    try:
        refuse_taken_paths(library, ((move.uuid_id, move.dest) for move in moves))
        entries.update(_journal_moves(library, moves))
    except BaseException:
        undo()
        raise
    flushed = flush_journal_rows(library.unbound_database, entries)
    try:
        for move in moves:
            placed[move] = False
            answer = move_file(file_path=move.staged, destination_path=move.dest)
            if not answer.moved:
                occupied = answer.refusal is None and is_occupied(move.dest)
                reason = MoveRefused.OCCUPIED if occupied else MoveRefused.NOT_PLACED
                raise MoveRefused(reason, uuid_id=move.uuid_id, move=move, refusal=answer.refusal)
            placed[move] = True
        flush_moves([(move.dest, move.staged) for move in moves], root)
    except Exception:  # anything worse is left as it is, like a kill: recovery undoes it
        undo()
        raise
    try:
        result = commit()
    except BaseException as error:
        undo()
        if isinstance(error, TrackPathTaken):
            # The database's own refusal: another track's row came to name a
            # ``dest`` after the question above. The same answer as there.
            raise MoveRefused(MoveRefused.PATH_RECORDED, uuid_id=error.uuid_id) from error
        raise
    after_commit()
    settle_old_masters(library, entries, root, pending_old_masters, wait=flushed)
    return result


def _journal_moves(library: Library, moves: Sequence[Move]) -> dict[Move, int]:
    """Record the moves, all of them or none; the journal row's id of each."""
    if not moves:
        return {}
    rows = [
        JournalRow(
            m.intent, m.uuid_id, str(m.source), str(m.dest), str(m.staged), m.conversion_job_id
        )
        for m in moves
    ]
    return dict(zip(moves, library.insert_journal_entries(rows), strict=True))


def _undo_moves(
    library: Library,
    moves: Sequence[Move],
    entries: Mapping[Move, int],
    placed: Mapping[Move, bool],
    root: Path,
    release_staged: Callable[[Move], None],
) -> None:
    """Nothing was committed: put every placed copy back in staging, then delete
    the rows and release the staged copies. A copy that cannot be taken back keeps
    its row and does not keep the others where they are, and one that cannot be
    released does not keep the others; the first error is raised at the end."""
    stuck: dict[Move, OSError] = {}
    for move, was_placed in placed.items():
        try:
            # The file at the new path of a move that was refused is not ours.
            if was_placed and not move_back(move.dest, move.staged):
                move.dest.unlink(missing_ok=True)
        except OSError as e:
            stuck[move] = e
    # A folder a move made goes while its row still exists: after the row nothing
    # would tell the next start about the folder.
    for move in placed:
        prune_empty_dirs(move.dest.parent, root)
    # Each staged copy stays until its row is gone: while the row exists it shows
    # recovery that the move never happened, or was undone. Rows that cannot be
    # deleted are left, with their copies, to the running server's next pass.
    refused = list(stuck.values())
    for group in groups(move for move in moves if move not in stuck):
        # Without rows the database is not asked: it may be why the edit failed.
        if rows := [entries[move] for move in group if move in entries]:
            library.delete_journal_entries(rows)
        refused += _on_each(group, release_staged)
    if refused:
        raise refused[0]


def flush_journal_rows(database: Database, entries: Mapping[Move, int]) -> bool:
    """Best-effort durable point between the inserts of the journal rows and the
    file moves; the moves go ahead either way, with one path-free line per row.
    Returns whether the point was reached."""
    if not entries or reached_durable_point(database):
        return True
    for move, entry_id in entries.items():
        operator_logger.warning(
            "journal entry %s for track %s: the file is about to move although it could not be "
            "confirmed just now that database.db holds every saved change (the entry itself is "
            "already on disk)",
            entry_id,
            move.uuid_id,
        )
    return False


def settle_old_masters(
    library: Library,
    entries: Mapping[Move, int],
    root: Path,
    pending_old_masters: PendingOldMasters,
    *,
    wait: bool = True,
) -> None:
    """After the commit that points each track at its ``dest``: delete the old
    masters and the journal rows once the commit is durable. Otherwise, or where a
    deletion is refused for lack of permission, both stay, the old files are
    remembered, and a later edit, conversion or regular pass settles them.
    ``wait=False`` (the first point already failed) asks once without waiting."""
    if not entries:
        return
    if reached_durable_point(library.unbound_database, wait=wait):
        refused: dict[Move, int] = {}
        for group in groups(entries.items()):
            settled: dict[Move, int] = {}
            for move, entry_id in group:
                # A failing step keeps the row (and the old file);
                # the journal finisher or start-up settles both.
                try:
                    # Never delete the new master through another spelling of its path.
                    if not is_current_master(str(move.source), str(move.dest)):
                        move.source.unlink(missing_ok=True)
                        prune_empty_dirs(move.source.parent, root)
                    settled[move] = entry_id
                except PermissionError as e:
                    # The operator is told which file: the next edit's answer names
                    # only the track.
                    report_permission_refusal(
                        user_id=library.owner_id,
                        root=root,
                        path=move.source,
                        attempt=OPEN_FOR_WRITING,
                        exc=e,
                    )
                    refused[move] = entry_id
                except OSError as e:
                    logger.warning("journal row kept for %s: %s", move.uuid_id, type(e).__name__)
            _end_settled_rows(library, settled)
        if refused:
            _remember_old_masters(library, refused, pending_old_masters, deletion_refused=True)
        return
    _remember_old_masters(library, entries, pending_old_masters)
    for move, entry_id in entries.items():
        operator_logger.warning(
            "journal entry %s for track %s: the old file waits for a database flush",
            entry_id,
            move.uuid_id,
        )


def _end_settled_rows(library: Library, settled: Mapping[Move, int]) -> None:
    """Delete the rows of the moves whose old file is gone."""
    end_rows(
        list(settled),
        lambda moves: library.delete_journal_entries([settled[move] for move in moves]),
        lambda move, e: logger.warning(
            "journal row kept for %s: %s", move.uuid_id, type(e).__name__
        ),
    )


def _remember_old_masters(
    library: Library,
    entries: Mapping[Move, int],
    pending_old_masters: PendingOldMasters,
    *,
    deletion_refused: bool = False,
) -> None:
    try:
        rows = {row["id"]: row for row in library.list_journal_entries()}
        for move, entry_id in entries.items():
            if entry_id in rows:
                pending_old_masters.remember(rows[entry_id], move.source)
                if deletion_refused:
                    pending_old_masters.deletion_refused(rows[entry_id])
    # Reason: The old files stay with their rows either way; a failed remember is only logged.
    except Exception as e:  # noqa: BLE001
        for move in entries:
            logger.warning(
                "could not remember the old file of %s: %s", move.uuid_id, type(e).__name__
            )

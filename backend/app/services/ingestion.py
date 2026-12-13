import errno
import gzip
import json
import logging
import os
import signal
import stat
import struct
import tarfile
import threading
from collections.abc import Callable
from contextlib import ExitStack
from dataclasses import dataclass
from pathlib import Path
from typing import BinaryIO

from app.core.media_types import ARCHIVE_EXTENSIONS, AUDIO_EXTENSIONS
from app.core.operator_log import operator_logger
from app.database import DatabaseError
from app.services.ffmpeg_runner import (
    CaptureOverflow,
    CaptureTimeout,
    FfmpegError,
    FfmpegProcessRegistry,
    ToolOptions,
    run_capture,
)
from app.services.file_ops import OpenedSource, left_its_path, opened_source
from app.services.import_archive import (
    ArchiveChanged,
    ArchiveNoSpace,
    ArchiveRefused,
    ArchiveStopped,
    ArchiveUnpacker,
    ArchiveWriteFailed,
    Unpacked,
    default_limits,
    unpack_slot,
)
from app.services.import_outcome import (
    EntryMemory,
    FileIdentity,
    FileSignature,
    ImportOutcome,
    attempt_note,
    entry_key,
    expected_special_entry,
    file_identity,
    file_signature,
    importing_archive_members,
    open_regular_file,
    tell_operator,
)
from app.services.metadata import (
    SHORT_PROBE_MAX_STDOUT_BYTES,
    ProbeUnavailable,  # re-exported: ingestion.ProbeUnavailable
    probe_registration,
    probe_timeout,
    tool_options,
)
from app.services.path_sanitize import PathEscapesRoot, UnsafePathComponent, cut_to_bytes, utf8_len
from app.services.upload_zip import ArchivePlan
from app.services.waiting_work import LOOK_INTERVAL_S
from app.services.work_pool import WIDE_DECODE_SLOTS, Slot, WorkPool, WorkSource, acquire_for

logger = logging.getLogger(__name__)

_Identity = FileIdentity | None
_Sig = FileSignature | None
_Stop = Callable[[], bool] | None

IMPORTED_DIR_NAME = ".imported"

# A set-aside refused for these needs the operator (another filesystem, a link or
# another entry at the folder's name): it is not tried again by itself.
_SET_ASIDE_NEEDS_THE_OPERATOR = frozenset({"EXDEV", "ELOOP", "EEXIST", "ENOTDIR", "ENAMETOOLONG"})

# What a file name may hold on the systems the server runs on, in UTF-8 bytes.
_NAME_MAX_BYTES = 255

# A loose file left behind by these: under the watcher (its list tries it again by
# itself) one line says so; the attempt's other callers write none.
_LOOSE_TRIED_AGAIN = frozenset({ImportOutcome.DATABASE_ERROR, ImportOutcome.MOVE_FAILED})

# A loose file refused for these reasons of its own is set aside in .imported, as a
# refused archive is: the folder then holds only what is still pending.
_LOOSE_SET_ASIDE = frozenset(
    {ImportOutcome.DUPLICATE, ImportOutcome.ALREADY_IN, ImportOutcome.FAILS_CHECK}
)

# The one line of a loose file left behind because a tool could not run (or the
# library file under its name could not be read) while the watcher tries it again.
TOOL_UNAVAILABLE_LINE = (
    "A file in an import folder was not imported now: "
    "a tool it needs could not run or did not finish in time, "
    "or the library file already under its name could not be read. "
    f"It is tried again every {LOOK_INTERVAL_S // 60} minutes while it stays unchanged."
)

# The one line that names a symbolic link to a folder (or any entry in an import folder
# that is a link and no file the import takes): links are refused on purpose.
LINK_NOT_FOLLOWED_LINE = (
    "An entry in an import folder is skipped: %s is a symbolic link; links are not followed. "
    "Move or copy the files into the import folder instead."
)


def _tell_not_imported(fmt: str, name: str, owner: int | None, outcome: ImportOutcome) -> None:
    """The not-imported line, on this module's logger. A file waiting for a tool
    keeps it in the watcher's note, which writes it once per version of the file
    while it waits; every other outcome writes it now."""
    if outcome is ImportOutcome.TOOL_UNAVAILABLE:
        tell_operator(fmt, name, owner, outcome.value, own_logger=logger)
    else:
        logger.warning(fmt, name, owner, outcome.value)


def _never_stop() -> bool:
    return False


@dataclass
class _ArchiveTally:
    """What an archive's import counted, from its unpack to its verdict."""

    planned: int = 0
    other_audio: int = 0
    imported: int = 0  # audio files imported from this archive
    already_in: int = 0  # audio files already in the library, byte for byte
    kept: ImportOutcome | None = None

    @property
    def in_library(self) -> int:
        return self.imported + self.already_in


def _outcome_for_unopenable_folder(e: OSError) -> ImportOutcome:
    if e.errno in (errno.ELOOP, errno.ENOTDIR):
        return ImportOutcome.NOT_AUDIO
    # A folder the server may not read now: tried again later, as a failed move is.
    if e.errno in (errno.EACCES, errno.EPERM):
        return ImportOutcome.MOVE_FAILED
    return ImportOutcome.CHANGED


def _identity_in_own_folder(file_path: Path, import_folder: Path) -> FileIdentity | None:
    """``file_identity`` taken in the file's own opened
    folder; ``OSError`` when it cannot be opened."""
    folder = _open_own_folder(file_path, import_folder)
    try:
        return file_identity(file_path.name, dir_fd=folder)
    finally:
        os.close(folder)


@dataclass(frozen=True)
class IngestorContext:
    workspace_dir: Path
    organize_function: Callable[[Path], ImportOutcome | bool]
    should_stop: Callable[[], bool] = _never_stop
    # The owner's unpacker (the pipeline builds it); None: one without a
    # reservation, with the import-archive defaults.
    archives: ArchiveUnpacker | None = None
    # The quick check runs registered here, so closing it at shutdown ends it.
    probe_registry: FfmpegProcessRegistry | None = None
    # An archive's job runs under one bulk slot of this pool; None: no slot.
    pool: WorkPool | None = None


class _AlreadyRefused(Exception):
    """An unchanged archive refused before: REFUSED, and nothing is logged again."""


class _SkippedEntry(Exception):
    """An entry that is no regular file: NOT_AUDIO, and only its own skip line."""


class Ingestor:
    def __init__(self, ctx: IngestorContext) -> None:
        self.ctx = ctx
        self.organize_function = ctx.organize_function
        self._archives = ctx.archives or ArchiveUnpacker(
            owner_id=None, ledger=None, limits=default_limits
        )
        # Entries that are no regular file, named once (by their entry_key).
        self._skipped = EntryMemory()
        # archive path -> (identity, imported, other_audio, planned): its members are in, only its
        # set-aside failed, for a reason that may pass.
        self._set_aside_due: dict = {}

    def ingest(self, file_path: Path, *, imported_dir: Path) -> ImportOutcome:
        """Why a path was or was not imported. Every attempt that is not
        imported is logged once, here (an entry that is no regular file only
        by its own skip line, once). An archive leaves its folder only when
        every audio file was imported (deleted) or refused for a reason of its
        own (set aside); otherwise it stays for the next scan."""
        # Read before the attempt: only the very file that was refused is set aside.
        identity = None if is_archive(file_path) else file_identity(file_path)
        try:
            outcome = self._ingest(file_path, imported_dir)
        except _AlreadyRefused:
            return ImportOutcome.REFUSED
        except _SkippedEntry:
            return ImportOutcome.NOT_AUDIO
        except ProbeUnavailable:
            outcome = ImportOutcome.TOOL_UNAVAILABLE
        if outcome is not ImportOutcome.IMPORTED:
            name = _in_folder(file_path, imported_dir.parent)  # never a full path
            owner = self._archives.owner_id
            if is_archive(file_path):
                _tell_not_imported("archive kept: %s of user %s (%s)", name, owner, outcome)
            elif (
                identity is not None
                and outcome in _LOOSE_SET_ASIDE
                and self._set_aside_loose(file_path, imported_dir, identity)
            ):
                _tell_not_imported(
                    "%s of user %s was not imported (%s) and was moved to .imported/.",
                    name,
                    owner,
                    outcome,
                )
            else:
                _tell_not_imported("import failed: %s of user %s (%s)", name, owner, outcome)
                note = attempt_note.get()
                if note is not None and outcome in _LOOSE_TRIED_AGAIN:
                    note.promise(
                        f"A file in an import folder of user {owner} was not imported now "
                        f"({outcome.value}); it is tried again later."
                    )
                if note is not None and outcome is ImportOutcome.TOOL_UNAVAILABLE:
                    note.promise(TOOL_UNAVAILABLE_LINE)
        return outcome

    @staticmethod
    def _set_aside_loose(file_path: Path, imported_dir: Path, identity: _Identity) -> bool:
        """True when the refused loose file was moved to ``imported_dir``; a move
        that is refused, or a file that changed, leaves it where it is."""
        try:
            move_to_imported(file_path, imported_dir, identity)
        except (SetAsideChanged, SetAsideRefused):
            return False
        return True

    def _ingest(self, file_path: Path, imported_dir: Path) -> ImportOutcome:
        # A symbolic link (or anything else that is not a regular file) is never
        # imported and never read through: not probed, not unpacked. It stays
        # where it is, like any file that is no audio file. Nor a file reached
        # through a linked folder: it does not lie in this import folder, and
        # moving it would take it from wherever it really is.
        import_folder = imported_dir.parent
        # Handed over by the watcher as an entry that is no regular file: what
        # lies there now (a regular file) is new and gets the watcher's wait.
        expected = expected_special_entry.get()
        if expected is not None and entry_key(file_path) != expected:
            return ImportOutcome.CHANGED
        if _is_no_regular_file(file_path):
            self._name_skipped(file_path, import_folder)
            raise _SkippedEntry()
        linked_folder = _under_a_linked_folder(file_path, import_folder)
        if linked_folder is not None:
            self._name_linked_folder(linked_folder, import_folder)
            raise _SkippedEntry()
        if is_archive(file_path):
            return self._ingest_archive(file_path, imported_dir)
        if not is_music_file(file_path):
            return ImportOutcome.NOT_AUDIO
        # The file's folder is opened from the import folder one folder at a
        # time, never through a link, and the file is moved from that very
        # folder: a folder swapped for a link after the check above cannot
        # hand over a file that lies somewhere else.
        try:
            folder = _open_own_folder(file_path, import_folder)
        except OSError as e:
            return _outcome_for_unopenable_folder(e)
        try:
            identity = file_identity(file_path.name, dir_fd=folder)
            if identity is None:
                return ImportOutcome.CHANGED
            return self._ingest_member(
                file_path, source=OpenedSource(file_path, folder, file_path.name, identity)
            )
        finally:
            os.close(folder)

    def _name_skipped(self, path: Path, import_folder: Path) -> None:
        """Tells the operator once what lies at ``path`` (looked at with
        ``lstat`` only, never opened); again only for a new entry at the name."""
        key = entry_key(path)
        if key is None or self._skipped.knows(path, key):
            return
        self._skipped.remember(path, key)
        operator_logger.warning(
            "An entry in an import folder of user %s is skipped: %s is %s, not a file.",
            self._archives.owner_id,
            _in_folder(path, import_folder),
            _kind_of_entry(key[2]),
        )

    def _ingest_archive(self, file_path: Path, imported_dir: Path) -> ImportOutcome:
        """Unpacks the archive's planned audio files and imports each. An archive
        whose every audio file is in the library is deleted; one with a refused
        track, no audio, or audio the server does not import is set aside in
        ``imported_dir``."""
        shortcut = self._set_aside_if_due(file_path, imported_dir)
        if shortcut is not None:
            return shortcut
        if self._archives.remembered(file_path):  # refused before, unchanged: not even read
            raise _AlreadyRefused()
        before = file_signature(file_path)
        try:
            identity = _identity_in_own_folder(
                file_path, imported_dir.parent
            )  # None for a symlink: never deleted
        except OSError as e:
            return _outcome_for_unopenable_folder(e)
        tally = _ArchiveTally()
        try:
            early = self._copy_and_import(file_path, before, identity, tally)
        except (
            ArchiveRefused,
            ArchiveNoSpace,
            ArchiveWriteFailed,
            ArchiveStopped,
            ArchiveChanged,
        ) as e:
            return self._archive_error_outcome(e)
        finally:
            self._archives.discard_walk(file_path)  # the unpack took it, or it was never reached
        if early is not None:
            return early
        return self._finish_archive(file_path, imported_dir, before, identity, tally)

    def _set_aside_if_due(self, file_path: Path, imported_dir: Path) -> ImportOutcome | None:
        if attempt_note.get() is None:
            return None
        due = self._set_aside_due.pop(file_path, None)
        if due is not None and file_identity(file_path) == due[0]:
            # The watcher feeds it again only when its wait is over: the set-aside
            # alone is repeated, for the very same file (never a second unpack).
            return self._set_aside(file_path, imported_dir, *due)
        return None

    def _copy_and_import(
        self, file_path: Path, before: _Sig, identity: _Identity, tally: _ArchiveTally
    ) -> ImportOutcome | None:
        """Copies the archive's audio files out under an unpack slot, then imports
        them into ``tally`` under the job's pool slot; an outcome when it ends early."""
        # Bounded by the ratio: past it, the inspection refuses the archive.
        max_bytes = self._archives.byte_budget(before[0] if before else 0)
        slot = None  # the job's pool slot: from the inspection to the last member
        stopped = False  # a stopped job did not do its work: not counted finished
        # The unpack slot first, with no pool slot held (so no cycle can
        # form), from the completeness check to the end of the copy.
        with ExitStack() as copying:
            copying.enter_context(unpack_slot(self.ctx.should_stop))
            if not archive_is_complete(
                file_path,
                max_bytes=max_bytes,
                should_stop=self.ctx.should_stop,
                max_headers=self._archives.header_cap(),
                tar_gz=self._archives.tar_gz_is_complete,
            ):
                return ImportOutcome.INCOMPLETE
            if self.ctx.pool is not None:
                # Waiting here reserves nothing: the reservation is made in the unpack.
                slot = acquire_for(
                    self.ctx.pool, WorkSource.IMPORT_FOLDER, should_stop=self.ctx.should_stop
                )
                if slot is None:
                    return ImportOutcome.STOPPED
            try:
                with self._archives.unpack(
                    file_path,
                    self.ctx.workspace_dir,
                    should_stop=self.ctx.should_stop,
                    expected=identity,
                    after_inspection=lambda plan: self._wide_enough(slot, plan),
                ) as unpacked:
                    copying.close()  # the copy has ended: the unpack slot is free again
                    tally.planned, tally.other_audio = len(unpacked.files), unpacked.other_audio
                    if file_signature(file_path) != before:
                        return ImportOutcome.CHANGED
                    if self._import_members(unpacked, slot, tally):
                        stopped = True
                        return ImportOutcome.STOPPED
            except ArchiveStopped:
                stopped = True
                raise
            finally:
                # The pool slot first, then (still held when the copy did
                # not end) the unpack slot.
                if slot is not None:
                    slot.release(finished=not stopped)
        return None

    def _import_members(self, unpacked: Unpacked, slot: Slot | None, tally: _ArchiveTally) -> bool:
        """Imports each copied audio file, counted in ``tally``; True when a stop ended it."""
        with ExitStack() as members:
            if slot is not None:
                # The members' probes and hashes run under the job's slot.
                members.enter_context(tool_options(ToolOptions(held=slot, low_priority=True)))
            members.callback(importing_archive_members.reset, importing_archive_members.set(True))
            for member in unpacked.files:
                if self.ctx.should_stop():
                    return True
                if not member.is_file():
                    tally.kept = tally.kept or ImportOutcome.CHANGED
                    continue
                outcome = self._ingest_member(member, in_archive=True)
                if outcome is ImportOutcome.IMPORTED:
                    tally.imported += 1
                elif outcome is ImportOutcome.ALREADY_IN:
                    tally.already_in += 1
                elif not outcome.belongs_to_file:
                    tally.kept = tally.kept or outcome
        return False

    def _archive_error_outcome(self, e: Exception) -> ImportOutcome:
        owner = self._archives.owner_id
        if isinstance(e, ArchiveRefused):
            if e.remembered:
                raise _AlreadyRefused() from None
            operator_logger.warning(
                "An archive in an import folder of user %s was not unpacked (%s); "
                "it stays in the folder.",
                owner,
                e.code,
            )
            return ImportOutcome.REFUSED
        if isinstance(e, (ArchiveNoSpace, ArchiveWriteFailed)):
            tell_operator(
                "An archive in an import folder of user %s was not unpacked now (%s); "
                "it is tried again later.",
                owner,
                e.code,
                promise=True,
            )
            if isinstance(e, ArchiveNoSpace):
                note = attempt_note.get()
                if note is not None:
                    note.room = e.room
                return ImportOutcome.NO_SPACE
            return ImportOutcome.UNPACK_FAILED
        if isinstance(e, ArchiveStopped):
            return ImportOutcome.STOPPED
        return ImportOutcome.CHANGED

    def _finish_archive(
        self,
        file_path: Path,
        imported_dir: Path,
        before: _Sig,
        identity: _Identity,
        tally: _ArchiveTally,
    ) -> ImportOutcome:
        if tally.kept is not None:
            tell_operator(
                "Archive kept: %d of %d files could not be imported.",
                tally.planned - tally.in_library,
                tally.planned,
            )
            return tally.kept
        if file_signature(file_path) != before:
            return ImportOutcome.CHANGED
        # Delete when every audio file is in the library; otherwise set aside.
        in_library = tally.in_library
        if (
            in_library > 0
            and in_library == tally.planned
            and tally.other_audio == 0
            and identity is not None
        ):
            return self._delete_archive(file_path, imported_dir.parent, identity, in_library)
        # Only the file that was looked at first is moved: checked here (nothing is made
        # in .imported for a changed file) and again in the opened folder.
        if identity is None or file_identity(file_path) != identity:
            return ImportOutcome.CHANGED
        return self._set_aside(
            file_path, imported_dir, identity, in_library, tally.other_audio, tally.planned
        )

    def _set_aside(
        self,
        file_path: Path,
        imported_dir: Path,
        identity: FileIdentity,
        in_library: int,
        other_audio: int,
        planned: int,
    ) -> ImportOutcome:
        # ``in_library`` counts the members imported now or already in the library
        # byte for byte from an earlier attempt.
        owner = self._archives.owner_id
        try:
            target = move_to_imported(file_path, imported_dir, identity)
        except SetAsideChanged:
            return ImportOutcome.CHANGED
        except SetAsideRefused as e:
            line = (
                "An archive in an import folder of user %s could not be set aside in .imported"
                " (%s);"
                " it stays in the folder and is tried again when it changes or when the server"
                " restarts."
            )
            note = attempt_note.get()
            if e.reason in _SET_ASIDE_NEEDS_THE_OPERATOR:
                operator_logger.warning(line, owner, e.reason)
                if note is not None:
                    note.retry = False
            else:
                if note is not None:  # the watcher's list tries the move again by itself
                    note.promise(
                        f"An archive in an import folder of user {owner} could not be set aside"
                        f" in .imported ({e.reason});"
                        " moving it aside is tried again later."
                    )
                else:
                    operator_logger.warning(line, owner, e.reason)
                self._set_aside_due[file_path] = (identity, in_library, other_audio, planned)
            # Not unpacked again in this run while it is unchanged.
            self._archives.remember_kept(file_path, identity, "set_aside_failed")
            return ImportOutcome.MOVE_FAILED
        folder = imported_dir.parent
        if other_audio > 0:
            operator_logger.warning(
                "An archive in an import folder of user %s was kept as %s (it was %s): %s imported,"
                " %s in a format the server cannot import.",
                owner,
                _in_folder(target, folder),
                _in_folder(file_path, folder),
                _songs(in_library),
                _songs(other_audio),
            )
        elif planned == 0:
            operator_logger.info(
                "An archive in an import folder of user %s held no audio and was moved to"
                " .imported as %s"
                " (it was %s).",
                owner,
                _in_folder(target, folder),
                _in_folder(file_path, folder),
            )
        else:
            operator_logger.info(
                "An archive in an import folder of user %s was moved to .imported as %s"
                " (it was %s):"
                " %d imported, %d refused for their own content (already in the library, or not"
                " readable"
                " as audio).",
                owner,
                _in_folder(target, folder),
                _in_folder(file_path, folder),
                in_library,
                planned - in_library,
            )
        return ImportOutcome.IMPORTED

    def _wide_enough(self, slot: Slot | None, plan: ArchivePlan) -> None:
        """After the inspection and before the reservation: when a planned
        member is a ``.flac`` or ``.m4a``, the job's slot asks for
        ``WIDE_DECODE_SLOTS`` once and keeps them for the rest of the job.
        A stop while waiting raises ``ArchiveStopped`` (nothing is then held)."""
        if slot is None or slot.count >= WIDE_DECODE_SLOTS:
            return
        if not any(m.name.lower().endswith((".flac", ".m4a")) for m in plan.members):
            return
        if not slot.reweigh(WIDE_DECODE_SLOTS, should_stop=self.ctx.should_stop):
            raise ArchiveStopped()

    def _delete_archive(
        self, file_path: Path, import_folder: Path, identity: FileIdentity, imported: int
    ) -> ImportOutcome:
        """Removes exactly this one file, and only if it is still the file
        that was imported. A failed removal keeps it: its
        tracks are in, and the watcher remembers the unchanged file.
        The name is checked and removed inside one opened folder: a folder on
        the way swapped for a link in between cannot redirect the removal."""
        owner = self._archives.owner_id
        try:
            folder = _open_own_folder(file_path, import_folder)
        except OSError:
            return ImportOutcome.CHANGED
        try:
            if file_identity(file_path.name, dir_fd=folder) != identity:
                return ImportOutcome.CHANGED
            try:
                os.unlink(file_path.name, dir_fd=folder)
            except OSError as e:
                operator_logger.warning(
                    "An archive in an import folder of user %s was imported in full but could not"
                    " be"
                    " deleted (%s); it stays in the folder.",
                    owner,
                    _errno_name(e),
                )
                return ImportOutcome.IMPORTED
        finally:
            os.close(folder)
        operator_logger.warning(
            "An archive in an import folder of user %s was imported in full (%d audio files)"
            " and deleted.",
            owner,
            imported,
        )
        return ImportOutcome.IMPORTED

    def _ingest_member(
        self, path: Path, *, in_archive: bool = False, source: OpenedSource | None = None
    ) -> ImportOutcome:
        try:
            with tool_options(ToolOptions(registry=self.ctx.probe_registry)):
                passed = does_music_pass_quick_check(path)
        except ProbeUnavailable:
            # This member's environmental outcome: an archive's later members are still tried.
            return ImportOutcome.TOOL_UNAVAILABLE
        if not passed:
            # A file that left its path during the check is an
            # attempt to redo, not a refusal of its content.
            return (
                ImportOutcome.CHANGED if left_its_path(path, source) else ImportOutcome.FAILS_CHECK
            )
        if self.ctx.should_stop():
            return ImportOutcome.STOPPED
        opened = opened_source.set(source)
        try:
            outcome = as_outcome(self.organize_function(path))
            # Only an archive counts a byte-identical copy as in; a loose file is a duplicate.
            if outcome is ImportOutcome.ALREADY_IN and not in_archive:
                return ImportOutcome.DUPLICATE
            return outcome
        except Exception as exc:
            # One member's error is its own outcome: an archive's later members
            # are still tried. The traceback, whose text may hold full paths,
            # only at DEBUG. The type is at WARNING for a loose file as well as
            # an archive member; a loose file's attempt also gets its line from ``ingest``.
            logger.warning("import of a file raised %s", type(exc).__name__)
            logger.debug("import of a file raised %s", type(exc).__name__, exc_info=True)
            if isinstance(exc, DatabaseError):
                return ImportOutcome.DATABASE_ERROR
            if isinstance(exc, (PathEscapesRoot, UnsafePathComponent)):
                # A retry meets the same place: final, and no promise of one.
                tell_operator(
                    "A file in an import folder of user %s was not imported: "
                    "its place in the music library "
                    "leads outside the user's music folder.",
                    self._archives.owner_id,
                )
                return ImportOutcome.FAILS_CHECK
            return ImportOutcome.MOVE_FAILED
        finally:
            opened_source.reset(opened)

    def _name_linked_folder(self, link: Path, import_folder: Path) -> None:
        """Names a linked folder once, with the user's folder in the name: relative to the
        parent of this user's import folder, which is the root the watcher names links from."""
        name_unfollowed_link(link, import_folder.parent)


def _is_no_regular_file(path: Path) -> bool:
    """Whether something is at ``path`` itself (a symbolic link is not
    followed) that is not a regular file. A missing path is False: the
    import's own checks answer for it."""
    try:
        return not stat.S_ISREG(os.lstat(path).st_mode)
    except OSError:
        return False


_ENTRY_KINDS = (
    (stat.S_ISFIFO, "a named pipe"),
    (stat.S_ISLNK, "a symbolic link"),
    (stat.S_ISSOCK, "a socket"),
    (stat.S_ISCHR, "a device"),
    (stat.S_ISBLK, "a device"),
    (stat.S_ISDIR, "a folder"),
)


def _kind_of_entry(mode: int) -> str:
    """What an entry that is no regular file is, in plain words."""
    return next((words for test, words in _ENTRY_KINDS if test(mode)), "a special file")


def _open_own_folder(path: Path, import_folder: Path) -> int:
    """The folder ``path`` lies in, opened from ``import_folder`` (which may be
    reached through a link) one folder at a time, each opened without following
    a link (ELOOP or ENOTDIR for a link on the way). A path not below it: its
    own folder, opened once. The caller closes it."""
    try:
        parts = path.relative_to(import_folder).parts
    except ValueError:
        return os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
    folder = os.open(import_folder, os.O_RDONLY | os.O_DIRECTORY)
    try:
        for part in parts[:-1]:
            inner = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=folder)
            os.close(folder)
            folder = inner
    except BaseException:
        os.close(folder)
        raise
    return folder


def _under_a_linked_folder(path: Path, import_folder: Path) -> Path | None:
    """The first folder between ``import_folder`` and ``path`` that is a symbolic
    link, or None. Neither the import folder itself (an operator may reach it through a
    link) nor the file is looked at. None for a path not below it, and when a
    folder cannot be examined: the import's own checks answer for a path that
    is not there."""
    try:
        parts = path.relative_to(import_folder).parts
    except ValueError:
        return None
    folder = import_folder
    for part in parts[:-1]:
        folder = folder / part
        try:
            if stat.S_ISLNK(os.lstat(folder).st_mode):
                return folder
        except OSError:
            return None
    return None


# Links already named, by path and entry_key, shared by the watcher's look and the ingest: one
# link is named once, whichever of them reaches it first.
_LINKS_NAMED = EntryMemory()


def name_unfollowed_link(link: Path, root: Path) -> None:
    """Tells the operator once that a link is not
    followed; again only for a new link at the name."""
    key = entry_key(link)
    if key is None or _LINKS_NAMED.knows(link, key):
        return
    _LINKS_NAMED.remember(link, key)
    operator_logger.warning(LINK_NOT_FOLLOWED_LINE, _in_folder(link, root))


def _in_folder(path: Path, folder: Path) -> str:
    """The path relative to the import folder (never absolute in a log line);
    outside it, the file name only."""
    try:
        return path.relative_to(folder).as_posix()
    except ValueError:
        return path.name


def _songs(n: int) -> str:
    return "1 song" if n == 1 else f"{n} songs"


def as_outcome(result: ImportOutcome | bool) -> ImportOutcome:
    """Older callables and test doubles return a bool."""
    if isinstance(result, ImportOutcome):
        return result
    return ImportOutcome.IMPORTED if result else ImportOutcome.FAILS_CHECK


# One probe-and-move at a time: the POSIX rename replaces an existing file, so
# two same-named archives set aside at once could destroy one.
_imported_lock = threading.Lock()


class SetAsideRefused(Exception):
    """The archive cannot be set aside in ``.imported``: the folder is a symbolic
    link, something else has its name, it is on another filesystem, or the
    system refused (no permission, read-only, no space). Nothing was moved.
    ``reason`` is short: an errno name."""

    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


class SetAsideChanged(Exception):
    """The archive is no longer the file that was looked at first (its folder
    cannot be opened, another file is at its name, or it is gone): nothing was
    moved, and nothing is kept for a reason of its own."""


def _errno_name(e: OSError) -> str:
    return (None if e.errno is None else errno.errorcode.get(e.errno)) or type(e).__name__


def move_to_imported(archive_path: Path, imported_dir: Path, expected: _Identity) -> Path:
    """Move a handled archive into imported_dir without overwriting anything,
    only if it is still the file of identity ``expected``."""
    with _imported_lock:
        return _move_to_imported(archive_path, imported_dir, expected)


def _move_to_imported(archive_path: Path, imported_dir: Path, expected: _Identity) -> Path:
    # The archive is taken from its folder opened once (a link there is
    # followed: the identity proves the entry), so a folder on the way swapped
    # for a link later cannot hand over another file of the same name.
    try:
        source = os.open(archive_path.parent, os.O_RDONLY | os.O_DIRECTORY)
    except OSError:
        raise SetAsideChanged() from None
    try:
        return _move_from_folder(source, archive_path.name, imported_dir, expected)
    finally:
        os.close(source)


def _move_from_folder(source: int, name: str, imported_dir: Path, expected: _Identity) -> Path:
    if imported_dir.is_symlink():
        raise SetAsideRefused("ELOOP")
    try:
        imported_dir.mkdir(parents=True, exist_ok=True)
    except FileExistsError:  # a dangling link, or a file, put at the name after the look
        raise SetAsideRefused("EEXIST") from None
    except OSError as e:
        raise SetAsideRefused(_errno_name(e)) from None
    lower = name.lower()
    ext = next((e for e in (*ARCHIVE_EXTENSIONS, *AUDIO_EXTENSIONS) if lower.endswith(e)), "")
    stem = name[: len(name) - len(ext)] if ext else name
    suffix = name[len(stem) :]
    # The folder is opened once, never through a link, and the archive is moved
    # into that very folder, so a link put at its name after the look changes
    # nothing; no name found in the folder is replaced.
    try:
        # ELOOP or ENOTDIR: a link put there after the look.
        folder = os.open(imported_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError as e:
        raise SetAsideRefused(_errno_name(e)) from None
    try:
        candidate = name
        n = 2
        while _name_taken(candidate, folder):
            tail = f"-{n}{suffix}"
            candidate = cut_to_bytes(stem, _NAME_MAX_BYTES - utf8_len(tail)) + tail
            n += 1
        if file_identity(name, dir_fd=source) != expected:
            raise SetAsideChanged()
        # EXDEV (the folder is on another filesystem) included: the archive is
        # not moved, and never copied by its name.
        os.rename(name, candidate, src_dir_fd=source, dst_dir_fd=folder)
    except OSError as e:
        if e.errno == errno.ENOENT:  # removed or moved away since the look
            raise SetAsideChanged() from None
        raise SetAsideRefused(_errno_name(e)) from None
    finally:
        os.close(folder)
    return imported_dir / candidate


def _name_taken(name: str, folder: int) -> bool:
    """Whether anything (a dangling link too) has ``name`` in the opened
    ``folder``; a link is never followed."""
    try:
        os.stat(name, dir_fd=folder, follow_symlinks=False)
    except FileNotFoundError:
        return False
    return True


def is_music_file(file_path: Path) -> bool:
    return file_path.suffix.lower() in AUDIO_EXTENSIONS


def is_archive(file_path: Path) -> bool:
    # Match against known archive extensions at the *end* of the filename.
    # This intentionally supports names with extra dots
    # like "my.album.v1.zip" or "backup.2025.12.tar.gz".
    name = file_path.name.lower()
    return any(name.endswith(ext) for ext in ARCHIVE_EXTENSIONS)


def is_macos_companion(file_path: Path) -> bool:
    """An AppleDouble file (``._<name>``) macOS writes beside each file on
    filesystems without extended attributes; it is metadata, never audio."""
    return file_path.name.startswith("._")


def does_music_pass_quick_check(file_path: Path, timeout: float | None = None) -> bool:
    """Whether ffprobe sees an audio stream. Bounded by ``timeout`` (default
    the shared probe bound); a tool that cannot start, a time-out or a SIGKILL
    raises ProbeUnavailable (unreadable for now); any other non-zero exit
    (another signal included, as in identity_reasons.reason_for_exit) is the
    file's own answer (False)."""
    try:
        with probe_registration() as registration:
            completed_process = run_capture(
                [
                    "ffprobe",
                    "-v",
                    "error",
                    "-select_streams",
                    "a",
                    "-hide_banner",
                    "-show_entries",
                    "stream=codec_type",
                    "-read_intervals",
                    "0%+#20",
                    "-of",
                    "json",
                    str(file_path),
                ],
                timeout_s=probe_timeout(timeout),
                max_stdout_bytes=SHORT_PROBE_MAX_STDOUT_BYTES,
                options=registration,
            )
    except CaptureOverflow:
        return False
    except CaptureTimeout as e:
        raise ProbeUnavailable("ffprobe timed out") from e
    except FfmpegError as e:  # not found, or cannot start
        if isinstance(e.__cause__, FileNotFoundError):
            tell_operator(
                "ffprobe was not found on the server's PATH: "
                "install ffmpeg so that files can be imported."
            )
        raise ProbeUnavailable(str(e)) from e
    except OSError as e:  # setting up the pipes failed (e.g. EMFILE): cannot run now
        raise ProbeUnavailable(f"ffprobe cannot run: {e.strerror or type(e).__name__}") from e

    if completed_process.returncode == -signal.SIGKILL:
        # A stop through the registry, the OOM killer: says nothing about the file.
        raise ProbeUnavailable("ffprobe was killed")
    if completed_process.returncode != 0:
        return False

    try:
        output = json.loads(completed_process.stdout.decode("utf-8", errors="replace") or "")
    except json.JSONDecodeError:
        return False

    if not isinstance(output, dict):
        return False

    streams = output.get("streams", [])
    if not isinstance(streams, list):
        return False

    for stream in streams:
        if isinstance(stream, dict) and stream.get("codec_type") == "audio":
            return True
    return False


def archive_is_complete(
    path: Path,
    *,
    max_bytes: int | None = None,
    should_stop: _Stop = None,
    max_headers: int | None = None,
    tar_gz: Callable[..., bool] | None = None,
) -> bool:
    """Whether an archive that may still be being copied has all its bytes.

    Deterministic (no timing): libarchive reads a tar or RAR cut at a member
    boundary as a shorter whole archive, so we walk the headers ourselves and
    call it complete only on the end-of-archive marker (tar: two zero blocks;
    RAR: the end header). Reaching EOF first means incomplete. Anything we
    cannot parse, or that raises while being parsed, is reported complete so the
    inspection decides, as is a path that is not a regular file (it is never
    opened, so a FIFO cannot block the check). A zip needs no check (its
    central directory is written last), and a truncated gzip fails on its
    trailer. A tar walk stops after ``max_bytes`` or ``max_headers``
    (complete: the inspection refuses it by its ratio or header count) and
    when ``should_stop()`` (incomplete: tried again on the next start); a RAR
    walk stops past ``max_headers`` (complete) and, checked every 1,024
    headers, when ``should_stop()`` (incomplete).
    ``tar_gz(path, should_stop=...)``, when given, answers for a .tar.gz in
    the same pass as the inspection's header walk (the unpacker's
    ``tar_gz_is_complete``), so its stream is decompressed once for both.
    """
    name = path.name.lower()
    bounds = {"max_bytes": max_bytes, "should_stop": should_stop, "max_headers": max_headers}
    try:
        if name.endswith(".tar"):
            with open_regular_file(path) as f:
                return _tar_is_complete(f, seek_over_data=True, **bounds)
        if name.endswith(".tar.gz"):
            if tar_gz is not None:
                return tar_gz(path, should_stop=should_stop)
            with open_regular_file(path) as raw, gzip.GzipFile(fileobj=raw, mode="rb") as f:
                return _tar_is_complete(f, **bounds)
        if name.endswith(".rar"):
            with open_regular_file(path) as f:
                return _rar_is_complete(f, should_stop=should_stop, max_headers=max_headers)
    # Reason: Truncated, corrupt or crafted input: libarchive's own failure decides.
    except Exception:  # noqa: BLE001
        # Truncated/corrupt/crafted input: libarchive's own failure decides.
        return True
    return True


def _tar_is_complete(
    f: BinaryIO | gzip.GzipFile,
    *,
    max_bytes: int | None = None,
    should_stop: _Stop = None,
    max_headers: int | None = None,
    seek_over_data: bool = False,
) -> bool:
    """Whether the tar's end-of-archive marker is there. A cut archive is
    incomplete (tried again later); a header it cannot parse or a limit it
    reaches counts as complete, so the inspection decides. ``seek_over_data``: a
    plain file is seeked past each member's data, a gzip stream is read through."""
    read = headers = 0
    while True:
        if max_bytes is not None and read > max_bytes:
            return True
        if should_stop is not None and should_stop():
            return False
        buf = f.read(512)
        read += len(buf)
        if len(buf) < 512:
            return False
        if buf == bytes(512):
            return f.read(512) == bytes(512)
        headers += 1
        if max_headers is not None and headers > max_headers:
            return True
        try:
            info = tarfile.TarInfo.frombuf(buf, "utf-8", "surrogateescape")
        except tarfile.TarError:
            return True
        skip = -(-info.size // 512) * 512
        if seek_over_data:
            # Past the end of a cut file the next header read finds nothing.
            f.seek(skip, os.SEEK_CUR)
            read += skip
            continue
        while skip:
            if should_stop is not None and should_stop():
                return False
            if max_bytes is not None and read > max_bytes:
                return True
            got = len(f.read(min(skip, 1 << 20)))
            if not got:
                return False
            read += got
            skip -= got


def _rar_vint(buf: bytes, pos: int) -> tuple[int, int] | None:
    """(value, next position) of a RAR5 variable-length integer, or None."""
    value = 0
    for i in range(10):
        if pos + i >= len(buf):
            return None
        byte = buf[pos + i]
        value |= (byte & 0x7F) << (7 * i)
        if not byte & 0x80:
            return value, pos + i + 1
    return None


_RAR5_MAX_HEADER = 2 * 1024 * 1024  # the format caps a header at 2 MB


_RAR_STOP_CHECK_EVERY = 1024  # headers between two asks of should_stop


def _rar_is_complete(
    f: BinaryIO, *, should_stop: _Stop = None, max_headers: int | None = None
) -> bool:
    size = os.fstat(f.fileno()).st_size
    sig = f.read(8)
    if sig == b"Rar!\x1a\x07\x01\x00":
        return _rar5_is_complete(f, size, should_stop, max_headers)
    if sig[:7] == b"Rar!\x1a\x07\x00":
        return _rar4_is_complete(f, size, should_stop, max_headers)
    return True


def _rar5_is_complete(f: BinaryIO, size: int, should_stop: _Stop, max_headers: int | None) -> bool:
    pos = 8
    headers = 0
    while pos < size:
        headers += 1
        if max_headers is not None and headers > max_headers:
            return True
        if should_stop is not None and headers % _RAR_STOP_CHECK_EVERY == 0 and should_stop():
            return False
        f.seek(pos)
        head = f.read(4 + 10)
        if len(head) < 5:
            return False
        parsed = _rar_vint(head, 4)
        if parsed is None:
            return len(head) == 14  # a short read ran out at EOF: still being copied
        hsize, body_at = parsed
        if hsize > _RAR5_MAX_HEADER:
            return True  # not a valid header: the extractor fails it
        f.seek(pos + body_at)
        body = f.read(hsize)
        if len(body) < hsize:
            return False
        fields = []
        p = 0
        for _ in range(2):
            parsed = _rar_vint(body, p)
            if parsed is None:
                return True
            fields.append(parsed[0])
            p = parsed[1]
        kind, flags = fields
        if kind == 5:
            return True
        if flags & 0x0001:
            parsed = _rar_vint(body, p)
            if parsed is None:
                return True
            p = parsed[1]
        data = 0
        if flags & 0x0002:
            parsed = _rar_vint(body, p)
            if parsed is None:
                return True
            data = parsed[0]
        pos += body_at + hsize + data
    return False


def _rar4_is_complete(f: BinaryIO, size: int, should_stop: _Stop, max_headers: int | None) -> bool:
    pos = 7
    headers = 0
    while pos < size:
        headers += 1
        if max_headers is not None and headers > max_headers:
            return True
        if should_stop is not None and headers % _RAR_STOP_CHECK_EVERY == 0 and should_stop():
            return False
        f.seek(pos)
        head = f.read(11)
        if len(head) < 7:
            return False
        _crc, kind, flags, hsize = struct.unpack("<HBHH", head[:7])
        if hsize < 7:
            return True
        if kind == 0x7B:
            return True
        add = 0
        if flags & 0x8000:
            if hsize < 11:
                return True
            if len(head) < 11:
                return False
            add = struct.unpack("<I", head[7:11])[0]
            if kind == 0x74 and flags & 0x0100:
                if hsize < 36:
                    return True
                f.seek(pos + 32)
                high = f.read(4)
                if len(high) < 4:
                    return False
                add += struct.unpack("<I", high)[0] << 32
        pos += hsize + add
    return False

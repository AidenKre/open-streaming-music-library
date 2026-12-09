"""Import-folder archives: an archive dropped in an
import folder gets the same inspection as an uploaded ZIP before anything is
extracted. A ZIP goes through ``upload_zip.inspect_archive`` itself; tar,
tar.gz and RAR are listed by libarchive, headers only, and every entry goes
through the same ``upload_zip.check_member`` rules. The extension decides the
reader: a file whose real format differs from its name is invalid.

The limits are those of uploaded ZIPs: ``ArchiveLimits`` has no size or
audio-count cap, only the bomb guards (compression ratio, entry count) and the
disk rule (the reservation and the free-disk floor). What is not bounded by
size is bounded by shape: every member is unpacked flat into a folder of its
own, the names of every format share one budget, and at most
``upload_zip.CONCURRENT_UNPACKS`` archives are inspected and copied at once."""

import errno
import functools
import gzip
import os
import re
import shutil
import stat
import tarfile
import uuid
import zipfile
import zlib
from collections.abc import Callable, Generator, Iterator
from contextlib import closing, contextmanager, nullcontext
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, BinaryIO

import libarchive
from libarchive.exception import ArchiveError
from libarchive.read import ArchiveRead

from app.config import Settings
from app.core import durable_fs
from app.core.disk_blocks import block_size, disk_cost
from app.core.disk_full import is_disk_full
from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.services import upload_errors as errors
from app.services import upload_zip
from app.services.import_outcome import (
    FileIdentity,
    file_identity,
    open_no_follow,
    open_regular_file,
)
from app.services.path_sanitize import (
    PathEscapesRoot,
    UnsafePathComponent,
    assert_within,
    sanitize_file_name,
)
from app.services.storage_ledger import IMPORT_UNPACK, InsufficientStorage, StorageLedger
from app.services.upload_validation import ValidationFailed
from app.services.upload_zip import (
    ArchiveLimits,
    ArchivePlan,
    Member,
    archive_limits,
    check_member,
    copy_declared_member,
    inspect_archive,
    is_other_audio,
    is_transient_read_error,
)
from app.services.waiting_work import RoomNeeded

if TYPE_CHECKING:
    from typing_extensions import TypeIs

_Source = str | os.PathLike[str] | BinaryIO
_Stop = Callable[[], bool] | None


def _name_budget(limits: ArchiveLimits) -> int:
    """The total name bytes an archive may hold: a ZIP's central-directory
    bound, applied to tar and RAR names too (their per-name 64 KiB cap alone
    would let names take gigabytes of memory at the entry guard)."""
    return limits.max_archive_entries * limits.central_directory_bytes_per_member


@dataclass(frozen=True)
class _Reader:
    """How libarchive opens a file, and which filters it must then report:
    libarchive passes data it cannot decode through untouched (a plain tar
    named .tar.gz would otherwise be read). Only the one format reader is
    enabled, so no other format can outbid it."""

    format_name: str
    filter_name: str
    filters: tuple[bytes, ...]


_EXTENSIONS = (".tar", ".tar.gz", ".rar")
_TAR_READERS = {
    ".tar": _Reader("tar", "none", ()),
    ".tar.gz": _Reader("tar", "gzip", (b"gzip",)),
}
# A RAR is read with the reader its signature names (libarchive-c resolves "rar5" itself).
_RAR_READERS = {
    b"Rar!\x1a\x07\x00": _Reader("rar", "none", ()),  # RAR 1.5-4.x
    b"Rar!\x1a\x07\x01\x00": _Reader("rar5", "none", ()),  # RAR5
}
# The tar header walk stops at this many headers per allowed member.
HEADERS_PER_MEMBER = 4


_SPECIAL_HEADER_MAX = 64 * 1024
_META_TYPES = (
    tarfile.GNUTYPE_LONGNAME,
    tarfile.GNUTYPE_LONGLINK,
    tarfile.XHDTYPE,
    tarfile.XGLTYPE,
    tarfile.SOLARIS_XHDTYPE,
)
_NO_DATA_TYPES = (
    tarfile.LNKTYPE,
    tarfile.SYMTYPE,
    tarfile.CHRTYPE,
    tarfile.BLKTYPE,
    tarfile.DIRTYPE,
    tarfile.FIFOTYPE,
)
_CHUNK = 1024 * 1024
_ZERO_BLOCK = bytes(512)
_TAR_RECORD = 10240  # tar's default record size


def _is_path(source: _Source) -> "TypeIs[str | os.PathLike[str]]":
    return isinstance(source, (str, os.PathLike))


def _name(source: _Source) -> str:
    return Path(source if _is_path(source) else source.name).name.lower()


def _ext(name: str) -> str | None:
    return next((ext for ext in _EXTENSIONS if name.endswith(ext)), None)


def _reader(f: BinaryIO, ext: str) -> _Reader:
    """The libarchive reader for an open file: by its extension, or for a
    RAR by its signature (a file without one is invalid)."""
    if ext != ".rar":
        return _TAR_READERS[ext]
    f.seek(0)
    head = f.read(8)
    for signature, reader in _RAR_READERS.items():
        if head.startswith(signature):
            return reader
    raise ValidationFailed(errors.upload_archive_invalid())


@dataclass(frozen=True)
class _TarWalk:
    """A .tar.gz's header walk, done by the completeness check and kept for
    the inspection of the same attempt: ``key`` is the file walked (device,
    inode, size, mtime_ns, ctime_ns) and the limits; ``error`` what the walk raised."""

    key: tuple
    error: Exception | None


def _walk_key(st: os.stat_result, limits: ArchiveLimits) -> tuple:
    return st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns, limits


def inspect(
    source: _Source,
    limits: ArchiveLimits,
    *,
    should_stop: _Stop = None,
    walked: _TarWalk | None = None,
) -> ArchivePlan:
    """The archive's plan (its audio members, the count of skipped entries),
    or ``ValidationFailed``: for a ZIP the refusals of an uploaded ZIP, plus
    the whole-archive ratio over its audio entries.
    ``source`` is a path, or a binary file already open (read, not closed).
    ``should_stop()`` abandons a tar walk or a listing with ``ArchiveStopped``.
    ``walked``: the tar header walk already done for this file (not walked again)."""
    name = _name(source)
    if name.endswith(".zip"):
        plan = inspect_archive(source, limits)
        # Each member passed its own ratio; the whole archive gets the rule of a
        # tar or RAR too (an overlapped ZIP points many entries at one copy).
        declared = sum(m.declared_bytes for m in plan.members)
        if declared:  # nothing declared cannot exceed it: the file is not looked at
            size = (
                os.stat(source).st_size if _is_path(source) else os.fstat(source.fileno()).st_size
            )
            if declared > upload_zip.ratio_budget(limits, size):
                raise ValidationFailed(errors.upload_archive_ratio_exceeded())
        return plan
    ext = _ext(name)
    if ext is None:
        raise ValidationFailed(errors.upload_archive_invalid())
    try:
        with open(source, "rb", buffering=0) if _is_path(source) else nullcontext(source) as f:
            return _list(f, ext, limits, should_stop, walked)
    except (ArchiveError, OSError, ValueError, EOFError, zlib.error, tarfile.TarError) as exc:
        if is_transient_read_error(exc):
            raise ValidationFailed(errors.upload_validation_failed()) from None
        raise ValidationFailed(errors.upload_archive_invalid()) from None


def _walk_tar(
    f: BinaryIO,
    *,
    gz: bool,
    size: int,
    budget: int,
    max_headers: int,
    name_budget: int,
    should_stop: _Stop = None,
) -> bool:
    """Walks the tar headers in Python before libarchive sees the file;
    True when the end-of-archive marker (two zero blocks) is there.
    libarchive reads a long-name or pax body into memory whole, so a special
    header over 64 KiB is refused; it also stops at the first end-of-archive
    marker, so anything but zero padding after it (a second tar appended)
    would hide entries from the plan; and an entry type without data that
    declares data would make libarchive and this walk disagree on where the
    next header is. The work is bounded: the declared data by the ratio
    budget, the headers by their count and (on their own) by the budget,
    the special headers' bodies (long names, pax records) by the name budget,
    and ``should_stop()`` is checked per header and per chunk read.
    """

    def stop_check() -> None:
        if should_stop is not None and should_stop():
            raise ArchiveStopped()

    f.seek(0)
    stream = gzip.GzipFile(fileobj=f, mode="rb") if gz else f
    total, headers, names, next_size = 0, 0, 0, None

    def read(n: int) -> bytes:
        data = b""
        while len(data) < n:
            chunk = stream.read(min(n - len(data), _CHUNK))
            if not chunk:
                break
            data += chunk
        return data

    while True:
        stop_check()
        block = read(512)
        if not block:  # no end marker: nothing can follow it (the completeness check ran first)
            return False
        if len(block) < 512:
            raise ValidationFailed(errors.upload_archive_invalid())
        if block == _ZERO_BLOCK:
            break
        headers += 1
        if headers > max_headers:
            raise ValidationFailed(errors.upload_archive_too_many_members())
        if headers * 512 > budget + _TAR_RECORD:  # one record free: a small archive's headers
            raise ValidationFailed(errors.upload_archive_ratio_exceeded())
        info = tarfile.TarInfo.frombuf(block, "utf-8", "surrogateescape")
        declared = info.size if next_size is None or info.type in _META_TYPES else next_size
        if info.type in _META_TYPES:
            if declared > _SPECIAL_HEADER_MAX:
                raise ValidationFailed(errors.upload_archive_invalid())
            names += declared
            if names > name_budget:
                raise ValidationFailed(errors.upload_archive_too_many_members())
        elif info.type in _NO_DATA_TYPES and declared > 0:
            raise ValidationFailed(errors.upload_archive_invalid())
        total += declared
        if total > budget:
            raise ValidationFailed(errors.upload_archive_ratio_exceeded())
        padded = -(-declared // 512) * 512
        if info.type == tarfile.XHDTYPE:  # a pax "size" record overrides the next entry's
            body = read(padded)
            found = re.search(rb"(?:^|\n)\d+ size=(\d+)\n", body[:declared])
            next_size = int(found.group(1)) if found else None
            continue
        if info.type not in _META_TYPES:
            next_size = None
        if not gz:  # a plain file: seek over the data
            if f.seek(padded, os.SEEK_CUR) > size:
                raise ValidationFailed(errors.upload_archive_invalid())
            continue
        while padded:
            stop_check()
            got = len(read(min(padded, _CHUNK)))
            if not got:
                raise ValidationFailed(errors.upload_archive_invalid())
            padded -= got
    # The zero padding to the record size is bounded too: the budget plus one read.
    trailing = 0
    while chunk := stream.read(_CHUNK):
        trailing += len(chunk)
        if chunk.count(0) != len(chunk):
            raise ValidationFailed(errors.upload_archive_invalid())
        if trailing > budget + _CHUNK:
            raise ValidationFailed(errors.upload_archive_ratio_exceeded())
    return trailing >= 512


def _walk_tar_under(
    f: BinaryIO, ext: str, limits: ArchiveLimits, should_stop: _Stop = None
) -> bool:
    size = os.fstat(f.fileno()).st_size
    return _walk_tar(
        f,
        gz=ext == ".tar.gz",
        size=size,
        budget=upload_zip.ratio_budget(limits, size),
        max_headers=HEADERS_PER_MEMBER * limits.max_archive_entries,
        name_budget=_name_budget(limits),
        should_stop=should_stop,
    )


def _list(
    f: BinaryIO,
    ext: str,
    limits: ArchiveLimits,
    should_stop: _Stop = None,
    walked: _TarWalk | None = None,
) -> ArchivePlan:
    """The Python pre-checks first (the RAR signature, the tar header walk),
    so libarchive never parses what they refuse. Then one pass over the
    headers; moving to the next header lets libarchive skip the data, so
    nothing is decompressed beyond what the ratio allows. Tar and RAR give no
    per-entry compressed size, so the ratio is checked for the whole archive:
    the declared sizes of every entry so far against the file's size, at each
    header before the next one is read."""
    size = os.fstat(f.fileno()).st_size
    name_budget = _name_budget(limits)
    budget = upload_zip.ratio_budget(limits, size)
    reader = _reader(f, ext)
    if ext != ".rar":
        if walked is None:
            _walk_tar_under(f, ext, limits, should_stop)
        elif walked.error is not None:
            raise walked.error
    seen: set[str] = set()
    candidates: list[Member] = []
    skipped = other_audio = declared_total = names = 0
    os.lseek(f.fileno(), 0, os.SEEK_SET)
    with libarchive.fd_reader(
        f.fileno(), format_name=reader.format_name, filter_name=reader.filter_name
    ) as archive:
        for index, entry in enumerate(archive):
            if should_stop is not None and should_stop():
                raise ArchiveStopped()
            if index == 0:
                _check_reader(archive, reader)
            if index >= limits.max_archive_entries:
                raise ValidationFailed(errors.upload_archive_too_many_members())
            if not isinstance(entry.pathname, str):  # missing or not decodable
                raise ValidationFailed(errors.upload_archive_invalid())
            names += len(entry.pathname.encode("utf-8", "surrogatepass"))
            if names > name_budget:
                raise ValidationFailed(errors.upload_archive_too_many_members())
            declared = entry.size or 0
            # links, devices, fifos, sockets
            unsafe = entry.islnk or not (entry.isreg or entry.isdir)
            name = check_member(
                entry.pathname,
                is_dir=entry.isdir,
                declared=declared,
                compressed=None,
                limits=limits,
                seen=seen,
                refused=errors.upload_archive_unsafe_member() if unsafe else None,
            )
            declared_total += declared
            if declared_total > budget:
                raise ValidationFailed(errors.upload_archive_ratio_exceeded())
            if name is not None:
                candidates.append(Member(index, name, declared, size))
            elif not entry.isdir:
                skipped += 1
                other_audio += is_other_audio(entry.pathname)
        _check_reader(archive, reader)  # also an archive without entries
    return ArchivePlan(tuple(candidates), skipped, other_audio)


def _check_reader(archive: ArchiveRead, reader: _Reader) -> None:
    if tuple(archive.filter_names) != reader.filters:
        raise ValidationFailed(errors.upload_archive_invalid())


# --- the reserved, bounded unpack ----------------------------------------------

_PREFIX = "upload_archive_"
REFUSAL_CODES = frozenset(
    {
        "invalid",
        "corrupt",
        "unsafe_path",
        "unsafe_member",
        "encrypted",
        "unsupported_compression",
        "duplicate_names",
        "nested",
        "too_many_members",
        "ratio_exceeded",
    }
)
# A member name the disk cannot hold (too long, or bytes the filesystem rejects).
_UNWRITABLE_NAME = frozenset({errno.ENAMETOOLONG, errno.EILSEQ, errno.EINVAL})
_UNPACK_DIR = re.compile(r"unpack-[0-9a-f]{32}")
_OWNER_DIR = re.compile(r"u[0-9]+")
_SLOT_POLL_S = 0.5


@contextmanager
def unpack_slot(should_stop: Callable[[], bool]) -> Iterator[None]:
    """One of the shared slots; while waiting, a stop gives up with
    ``ArchiveStopped``. The caller holds it around the completeness check and
    the copy (``Ingestor._ingest_archive``); it may still be held while the job
    waits for a pool slot. An uploaded ZIP that waited
    for a slot goes first."""
    slots = upload_zip.unpack_slots  # read at call time: shared with uploaded ZIPs
    if not slots.take_for_folder():
        while True:
            if should_stop():
                raise ArchiveStopped()
            if slots.take_for_folder(wait_s=_SLOT_POLL_S):
                break
    try:
        yield
    finally:
        slots.release()  # uploaded ZIPs that waited are claimable again


class _Coded(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


class ArchiveRefused(_Coded):
    """Final: the same bytes would be refused again (``code`` in REFUSAL_CODES,
    or ``set_aside_failed`` for a remembered archive that could not be set aside).
    ``remembered``: refused earlier, unchanged since, and not inspected again."""

    def __init__(self, code: str, *, remembered: bool = False) -> None:
        super().__init__(code)
        self.remembered = remembered


class ArchiveNoSpace(_Coded):
    """Environmental: insufficient_storage, free_space_unknown or disk_full.
    ``room``: what a later look asks before the archive is tried again."""

    def __init__(self, code: str, *, room: RoomNeeded | None = None) -> None:
        super().__init__(code)
        self.room = room


class ArchiveWriteFailed(_Coded):
    """Environmental: writing an entry failed for another reason."""

    def __init__(self, code: str = "write_failed") -> None:
        super().__init__(code)


class ArchiveStopped(Exception):
    """The server is stopping; the unpack was abandoned."""


class ArchiveChanged(Exception):
    """The file that was opened is not the file that was looked at first (its
    name, or a folder on the way, now leads elsewhere): nothing was read from it."""


@dataclass(frozen=True)
class Unpacked:
    folder: Path
    files: tuple[Path, ...]  # the audio entries, in plan order (one per planned member)
    other_audio: int = 0  # skipped entries with audio the server does not import


@functools.cache
def default_limits() -> ArchiveLimits:
    """The settings' defaults (no environment read): the limits of an
    unpacker built without the server's settings."""
    return archive_limits(Settings.model_construct())


def _code(exc: ValidationFailed) -> str:
    """The short refusal code; anything unexpected is 'invalid', so only the
    codes in ``REFUSAL_CODES`` ever reach a log line."""
    code = exc.error.code.removeprefix(_PREFIX)
    return code if code in REFUSAL_CODES else "invalid"


class ArchiveUnpacker:
    """Unpacks one owner's import-folder archives: inspected first, the worst
    case (the audio entries' ``disk_cost``) reserved for the copy, only the
    audio entries written, each into a folder of its own (``<position>/<file
    name>``: no tree from the archive's paths) inside a fresh folder that
    never outlives the ``with`` block.
    A refusal, or an archive kept because it could not be set aside, is
    remembered by the file's identity and the limits in effect, so an
    unchanged archive is not inspected again on every scan."""

    def __init__(
        self,
        *,
        owner_id: int | None,
        ledger: StorageLedger | None,
        limits: Callable[[], ArchiveLimits],
        chunk_size: int = 1024 * 1024,
    ) -> None:
        self._owner_id = owner_id
        self._ledger = ledger  # None: no reservation (unit tests only)
        self._limits = limits
        self._chunk_size = chunk_size
        self._refused: dict = {}  # archive path -> (identity, limits, code)
        # archive path -> _TarWalk, from its completeness check to its inspection
        self._walks: dict = {}

    @property
    def owner_id(self) -> int | None:
        return self._owner_id

    def remembered(self, archive: Path) -> bool:
        """Whether this unchanged archive was refused under the current
        limits: the caller can skip it without reading it."""
        return self._known(archive, file_identity(archive), self._limits()) is not None

    def remember_kept(self, archive: Path, identity: FileIdentity | None, code: str) -> None:
        """Remembers an archive kept in its folder after its unpack because it
        could not be set aside: ``remembered`` answers True while it and the
        limits are unchanged, so it is not unpacked again in this run."""
        self._refused[archive] = (identity, self._limits(), code)

    def byte_budget(self, size: int) -> int:
        """The most an archive of ``size`` bytes may expand to under the current limits."""
        return upload_zip.ratio_budget(self._limits(), size)

    def header_cap(self) -> int:
        """The most tar headers a walk reads under the current limits."""
        return HEADERS_PER_MEMBER * self._limits().max_archive_entries

    def tar_gz_is_complete(self, archive: Path, *, should_stop: _Stop = None) -> bool:
        """The completeness check of a .tar.gz, done by the inspection's header
        walk in the same pass over the gzip stream; what the walk found is kept
        for this attempt's inspection, which then does not walk again.
        Complete: the end-of-archive marker is there, or the walk refused or
        could not read the archive (the inspection then gives that answer).
        Incomplete: the stream ended before the marker, or a stop.
        ``OSError`` when the file cannot be opened as a regular file."""
        limits = self._limits()
        with open_regular_file(archive) as f:
            key = _walk_key(os.fstat(f.fileno()), limits)
            try:
                if not _walk_tar_under(f, ".tar.gz", limits, should_stop):
                    return False
                error = None
            except ArchiveStopped:
                return False
            # Reason: Any walk error is kept for the unpack, which reports it.
            except Exception as exc:  # noqa: BLE001
                error = exc
        self._walks[archive] = _TarWalk(key, error)
        return True

    def discard_walk(self, archive: Path) -> None:
        """Drops the walk kept for this attempt, when the unpack did not take it."""
        self._walks.pop(archive, None)

    def _known(
        self, archive: Path, identity: FileIdentity | None, limits: ArchiveLimits
    ) -> str | None:
        known = self._refused.get(archive)
        if identity is not None and known is not None and known[:2] == (identity, limits):
            return known[2]
        return None

    @contextmanager
    def unpack(
        self,
        archive: Path,
        workspace_dir: Path,
        *,
        should_stop: Callable[[], bool],
        expected: FileIdentity | None = None,
        after_inspection: Callable[[ArchivePlan], object] | None = None,
    ) -> Iterator[Unpacked]:
        """``after_inspection(plan)``, when given, is called once after the
        inspection passed and before the reservation is asked for; what it
        raises ends the unpack with nothing reserved and nothing unpacked."""
        limits = self._limits()
        identity = file_identity(archive)
        code = self._known(archive, identity, limits)
        if code is not None:
            raise ArchiveRefused(code, remembered=True)
        # The caller holds an unpack slot around this copy (``unpack_slot``).
        folder, files, other_audio = self._unpack(
            archive,
            identity,
            limits,
            workspace_dir,
            should_stop,
            expected if expected is not None else identity,
            after_inspection,
        )
        try:
            self._refused.pop(archive, None)
            yield Unpacked(folder, files, other_audio)
        finally:
            shutil.rmtree(folder, ignore_errors=True)

    def _unpack(
        self,
        archive: Path,
        identity: FileIdentity | None,
        limits: ArchiveLimits,
        workspace_dir: Path,
        should_stop: Callable[[], bool],
        expected: FileIdentity | None,
        after_inspection: Callable[[ArchivePlan], object] | None = None,
    ) -> tuple[Path, tuple[Path, ...], int]:
        """Inspect, reserve, copy: ``(folder, files, other_audio)``. The
        reservation covers the copy only and is released when it ends: once
        the bytes are on disk the free space shows them, so holding it through
        the import would count them twice. On failure the folder is removed
        first, so the release never frees bytes still on disk."""
        try:
            # Opened once: the copy reads the very file that was inspected. It is opened without
            # following a link, and it must be the file that was looked at first.
            # Reason: The open file outlives this block: it is used and closed by the caller.
            source = open(archive, "rb", buffering=0, opener=open_no_follow)  # noqa: SIM115
        except OSError as exc:
            if exc.errno == errno.ELOOP:  # a link put at the name after the look
                raise ArchiveChanged() from None
            # Environmental: tried again later, not remembered.
            if is_transient_read_error(exc):
                raise ArchiveWriteFailed("read_failed") from None
            raise self._refuse(archive, identity, limits, "invalid") from None
        with source:
            st = os.fstat(source.fileno())
            if (
                expected is None
                or not stat.S_ISREG(st.st_mode)
                or (st.st_dev, st.st_ino) != tuple(expected[:2])
            ):
                raise ArchiveChanged()
            walked = self._walks.pop(archive, None)
            if walked is not None and walked.key != _walk_key(st, limits):
                walked = None  # another file, or other limits: walked again
            try:
                plan = inspect(source, limits, should_stop=should_stop, walked=walked)
            except ValidationFailed as exc:
                if exc.error.retryable:  # environmental, never remembered
                    raise ArchiveWriteFailed("read_failed") from None
                raise self._refuse(archive, identity, limits, _code(exc)) from None
            if after_inspection is not None:
                after_inspection(plan)
            reservation = folder = None
            nbytes = 0  # before the estimate: only the floor is asked about later
            try:
                try:
                    workspace_dir.mkdir(parents=True, exist_ok=True)
                    block = block_size(workspace_dir)
                    nbytes = sum(disk_cost(m.declared_bytes, block) for m in plan.members)
                    if self._ledger is not None:
                        try:
                            reservation = self._ledger.reserve(
                                owner_id=not_none(self._owner_id, "a reserving unpacker's owner"),
                                purpose=IMPORT_UNPACK,
                                nbytes=nbytes,
                                subject_ref=None,
                            )
                        except InsufficientStorage as exc:
                            raise ArchiveNoSpace(
                                exc.code, room=self._room(workspace_dir, nbytes)
                            ) from None
                    folder = workspace_dir / f"unpack-{uuid.uuid4().hex}"
                    folder.mkdir()
                    files = self._copy(source, plan, folder, limits, nbytes, should_stop)
                except ValidationFailed as exc:
                    raise self._refuse(archive, identity, limits, _code(exc)) from None
                except (FileExistsError, NotADirectoryError, IsADirectoryError, PathEscapesRoot):
                    raise self._refuse(archive, identity, limits, "invalid") from None
                except OSError as exc:
                    if exc.errno in _UNWRITABLE_NAME:
                        raise self._refuse(archive, identity, limits, "invalid") from None
                    # a folder holds no more subfolders: no retry changes that
                    if exc.errno == errno.EMLINK:
                        raise self._refuse(archive, identity, limits, "too_many_members") from None
                    if is_disk_full(exc):
                        raise ArchiveNoSpace(
                            "disk_full", room=self._room(workspace_dir, nbytes)
                        ) from None
                    raise ArchiveWriteFailed() from None
            except BaseException:
                if folder is not None:
                    shutil.rmtree(folder, ignore_errors=True)
                raise
            finally:
                if reservation is not None:
                    try:
                        not_none(self._ledger, "the ledger").release(reservation)
                    # Reason: never replaces the outcome; the next start reconciles the reservation.
                    except Exception as exc:  # noqa: BLE001
                        operator_logger.warning(
                            "An import unpack reservation was not released: %s", type(exc).__name__
                        )
        return folder, files, plan.other_audio

    def _room(self, workspace_dir: Path, nbytes: int) -> RoomNeeded:
        """The room a later attempt needs: the estimate on the workspace's disk,
        above the ledger's floor (0 without a ledger: unit tests only)."""
        return RoomNeeded(
            workspace_dir, nbytes, self._ledger.floor_bytes if self._ledger is not None else 0
        )

    def _refuse(
        self, archive: Path, identity: FileIdentity | None, limits: ArchiveLimits, code: str
    ) -> ArchiveRefused:
        self._refused[archive] = (identity, limits, code)
        return ArchiveRefused(code)

    def _copy(
        self,
        source: BinaryIO,
        plan: ArchivePlan,
        folder: Path,
        limits: ArchiveLimits,
        reserved: int,
        should_stop: Callable[[], bool],
    ) -> tuple[Path, ...]:
        """Each audio entry through the shared byte counters: never more than
        it declared (more is a corrupt archive, the reservation counted the
        declared size), the ratio, and never more in total than was reserved."""

        def between() -> None:
            if should_stop():
                raise ArchiveStopped()

        files, written = [], 0
        position = {m.index: i for i, m in enumerate(plan.members)}
        try:
            with closing(self._member_reads(source, plan)) as reads:
                for member, read in reads:
                    target, total = self._write_member(
                        member,
                        read,
                        folder,
                        position[member.index],
                        limits,
                        reserved,
                        written,
                        between,
                    )
                    written += total
                    files.append(target)
        except (zipfile.BadZipFile, zlib.error, EOFError, ArchiveError, IndexError):
            raise ValidationFailed(errors.upload_archive_corrupt()) from None
        if len(files) != len(plan.members):  # a planned entry the copy never reached
            raise ValidationFailed(errors.upload_archive_corrupt())
        return tuple(files)

    def _write_member(
        self,
        member: Member,
        read: Callable[[int], bytes],
        folder: Path,
        position: int,
        limits: ArchiveLimits,
        reserved: int,
        written: int,
        between: Callable[[], None],
    ) -> tuple[Path, int]:
        """The member in a folder of its own: its file and the bytes written."""
        own = folder / str(position)
        base = member.name.rsplit("/", 1)[-1]
        try:  # a name too long or odd for the disk must not refuse the whole archive
            safe = sanitize_file_name(base)
        except UnsafePathComponent:
            safe = ""
        target = own / (safe or f"{position}{os.path.splitext(base)[1].lower()}")
        assert_within(target, folder)
        own.mkdir()
        with open(target, "xb") as out:
            total, _ = copy_declared_member(
                read,
                out.write,
                member,
                reserved=reserved,
                written=written,
                ratio=limits.max_compression_ratio,
                chunk_size=self._chunk_size,
                between=between,
            )
        durable_fs.fsync_file(target)  # the archive may be deleted once this member is in
        return target, total

    def _member_reads(
        self, source: BinaryIO, plan: ArchivePlan
    ) -> Generator[tuple[Member, Callable[[int], bytes]]]:
        """Each planned member with what reads its data, in the archive's order."""
        if _name(source).endswith(".zip"):
            source.seek(0)
            with zipfile.ZipFile(source) as zf:
                infos = zf.infolist()
                for member in plan.members:
                    with zf.open(infos[member.index]) as src:
                        yield member, src.read
        elif plan.members:
            yield from self._listed_reads(source, plan)

    def _listed_reads(
        self, source: BinaryIO, plan: ArchivePlan
    ) -> Iterator[tuple[Member, Callable[[int], bytes]]]:
        """tar / tar.gz / RAR: one pass with the inspection's reader, the
        wanted entries found by their ordinal."""
        reader = _reader(source, not_none(_ext(_name(source)), "the archive's extension"))
        wanted = {m.index: m for m in plan.members}
        last = max(wanted)
        os.lseek(source.fileno(), 0, os.SEEK_SET)
        with libarchive.fd_reader(
            source.fileno(), format_name=reader.format_name, filter_name=reader.filter_name
        ) as listing:
            for index, entry in enumerate(listing):
                if index in wanted:
                    blocks = entry.get_blocks(self._chunk_size)
                    # Reason: The consumer reads each entry before the generator moves to the next
                    # one.
                    yield wanted[index], lambda _n: next(blocks, b"")  # noqa: B023
                if index >= last:
                    return


def sweep_workspace(root: Path) -> None:
    """Startup, before any import runs: remove the unpack folders a previous
    run left behind (``u<owner>/unpack-<hex>``, real directories only).
    Anything else is not ours: left in place and counted in one line without
    a path or name. Never raises."""
    try:
        root = Path(root).resolve(strict=True)
    except (OSError, RuntimeError):
        return
    foreign = 0
    try:
        with os.scandir(root) as owners:
            for owner in owners:
                if not (_OWNER_DIR.fullmatch(owner.name) and owner.is_dir(follow_symlinks=False)):
                    foreign += 1
                    continue
                with os.scandir(owner.path) as entries:
                    for entry in entries:
                        if not (
                            _UNPACK_DIR.fullmatch(entry.name)
                            and entry.is_dir(follow_symlinks=False)
                        ):
                            foreign += 1
                            continue
                        try:
                            shutil.rmtree(entry.path)
                        # Reason: One unpack folder that cannot be removed is logged and the sweep
                        # goes on.
                        except Exception as exc:  # noqa: BLE001
                            operator_logger.warning(
                                "An import unpack folder was not removed: %s", type(exc).__name__
                            )
    # Reason: A failed sweep of any kind is logged and must not stop the caller.
    except Exception as exc:  # noqa: BLE001
        operator_logger.warning("The import workspace was not swept: %s", type(exc).__name__)
    if foreign:
        operator_logger.warning(
            "The import workspace holds %d entries the server did not make; "
            "they were left in place.",
            foreign,
        )

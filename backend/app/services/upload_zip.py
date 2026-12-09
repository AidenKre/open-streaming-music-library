"""The bounded ZIP service for uploads: stdlib ``zipfile`` with streamed
member reads, never ``extractall``/``extract``. ``inspect_archive`` vets every
member before anything is extracted; ``copy_member`` streams one member with
actual byte counters."""

import errno
import hashlib
import logging
import os
import re
import stat
import struct
import threading
import time
import unicodedata
import zipfile
import zlib
from collections.abc import Callable, Iterator
from contextlib import ExitStack, contextmanager, nullcontext
from dataclasses import dataclass, field
from pathlib import Path
from typing import TYPE_CHECKING, BinaryIO, NamedTuple, Never, Protocol

import app.database.core as database_core
from app.config import Settings
from app.core.disk_blocks import block_size, disk_cost
from app.core.disk_full import is_disk_full
from app.core.invariant import not_none
from app.core.job_runtime import CancelToken
from app.core.media_types import ARCHIVE_EXTENSIONS, AUDIO_EXTENSIONS, OTHER_AUDIO_EXTENSIONS
from app.core.sqlite_busy import is_sqlite_busy
from app.database.database import Database
from app.services import upload_errors as errors
from app.services.path_sanitize import assert_within
from app.services.storage_ledger import (
    IMPORT_UNPACK,
    UPLOAD_EXPAND,
    UPLOAD_SOURCE,
    InsufficientStorage,
    StorageLedger,
)
from app.services.upload_receipt import (
    ReceiptFiles,
    _item_dir,
    _safe_uuid,
    discard_child_files,
    owner_dir,
    release_staged_source,
    remove_verified,
)
from app.services.upload_validation import CheckOutcome, ValidationFailed, ValidationInterrupted

if TYPE_CHECKING:
    from typing_extensions import TypeIs

log = logging.getLogger(__name__)

_DRIVE = re.compile(r"^[A-Za-z]:")

# Archive unpacks at once, across uploaded ZIPs, import folders and owners:
# a large archive's listing alone takes hundreds of MiB.
CONCURRENT_UNPACKS = 2
# Long enough for a ZIP's checker to come back for a released slot.
ZIP_FIRST_S = 30.0


class _Slots(Protocol):
    def acquire(self, blocking: bool = True) -> bool: ...

    def release(self) -> None: ...


class UnpackSlots:
    """The archive unpack slots shared by uploaded ZIPs and import-folder
    archives. A ZIP never waits: with none free it is marked waiting and its
    check queue is refreshed at the next release. Those ZIPs then go ahead of
    import-folder archives for ``ZIP_FIRST_S``."""

    def __init__(
        self, semaphore: _Slots | None = None, *, clock: Callable[[], float] = time.monotonic
    ) -> None:
        self._slots = (
            semaphore if semaphore is not None else threading.BoundedSemaphore(CONCURRENT_UNPACKS)
        )
        self._clock = clock
        # Guards both dicts and every semaphore call.
        self._lock = threading.Lock()
        self._free = threading.Condition(self._lock)
        # Uploaded ZIPs that found no slot free -> what refreshes the check queue.
        self._waiting: dict[tuple[int, str], Callable[[], None] | None] = {}
        # The same ZIPs -> until when import-folder archives leave a released slot
        # to them (None: no slot released since they waited).
        self._zips_first: dict[tuple[int, str], float | None] = {}

    def _zips_first_locked(self, now: float) -> bool:
        """With the lock held: drops the entries whose time has passed; True
        while an uploaded ZIP that waited may still come for a slot."""
        for key in [
            k for k, until in self._zips_first.items() if until is not None and until <= now
        ]:
            del self._zips_first[key]
        return bool(self._zips_first)

    def take(
        self, owner_id: int, item_uuid: str, *, on_free: Callable[[], None] | None = None
    ) -> bool:
        """For an uploaded ZIP, never waiting: True when taken. Else the item
        waits for an unpack slot (``waiting``) until one is released; the
        check and the mark are one step against a release."""
        with self._lock:
            if self._slots.acquire(blocking=False):
                self._zips_first.pop((owner_id, item_uuid), None)
                self._free.notify_all()
                return True
            self._waiting[(owner_id, item_uuid)] = on_free
            # A fresh wait: its time starts at the next release.
            self._zips_first[(owner_id, item_uuid)] = None
            return False

    def take_for_folder(self, *, wait_s: float = 0.0) -> bool:
        """For an import-folder archive: takes a slot only when no uploaded ZIP
        that waited may still come for it. With ``wait_s``, it first waits
        once, up to that long, for a release or a ZIP's take; it never blocks
        on the slots themselves."""
        with self._free:
            if not self._zips_first_locked(self._clock()) and self._slots.acquire(blocking=False):
                return True
            if wait_s <= 0:
                return False
            self._free.wait(wait_s)
            return not self._zips_first_locked(self._clock()) and self._slots.acquire(
                blocking=False
            )

    def waiting(self) -> frozenset:
        """The uploaded ZIPs the check queue passes over now, as (owner ID, item UUID) pairs."""
        with self._lock:
            return frozenset(self._waiting)

    def release(self) -> None:
        """Gives a slot back, an uploaded ZIP's or an import-folder archive's:
        every ZIP that waited for one is claimable again, and the check queue
        is refreshed so a checker claims it, in users' turns."""
        with self._lock:
            self._slots.release()
            now = self._clock()
            # The ZIPs that never came back leave even with no import-folder archive.
            self._zips_first_locked(now)
            until = now + ZIP_FIRST_S
            for key, value in self._zips_first.items():
                if value is None:
                    self._zips_first[key] = until
            self._free.notify_all()
            refreshes = [f for f in dict.fromkeys(self._waiting.values()) if f is not None]
            self._waiting.clear()
        for refresh in refreshes:
            refresh()


unpack_slots = UnpackSlots()

# Read errors that can pass (an I/O error, no free file descriptor, no memory):
# they say nothing about the archive, so they are a retryable failure, never a refusal.
_TRANSIENT_READ_ERRNOS = frozenset(
    {errno.EIO, errno.EMFILE, errno.ENFILE, errno.ENOMEM, errno.EAGAIN}
)


def is_transient_read_error(exc: BaseException) -> bool:
    """True for an error carrying one of those errnos: an OSError, libarchive's
    ArchiveError (it carries errno too), or a BadZipFile zipfile raised over one."""
    return any(
        getattr(e, "errno", None) in _TRANSIENT_READ_ERRNOS
        for e in (exc, getattr(exc, "__context__", None))
        if e is not None
    )


@dataclass(frozen=True)
class ArchiveLimits:
    """The one rule for an uploaded ZIP and an import-folder archive:
    only the bomb guards, the entry count and the compression ratio. No size or
    audio-count cap. ``central_directory_bytes_per_member`` bounds the ZIP
    central directory read before ``ZipFile`` parses it, per allowed entry: at
    100,000 entries that is about 100 MiB, and it still fits names of several
    hundred characters."""

    max_archive_entries: int
    max_compression_ratio: int
    central_directory_bytes_per_member: int = 1024


def ratio_budget(limits: ArchiveLimits, size: int) -> int:
    """The most an archive of ``size`` bytes may declare in all: the
    compression ratio applied to the whole archive file. One rule for an
    uploaded ZIP and every import-folder archive."""
    return limits.max_compression_ratio * max(size, 1)


def archive_limits(settings: Settings) -> ArchiveLimits:
    return ArchiveLimits(
        max_archive_entries=settings.archive_max_entries,
        max_compression_ratio=settings.archive_max_compression_ratio,
    )


@dataclass(frozen=True)
class Member:
    index: int  # position in zipfile.ZipFile.infolist() (tar/RAR: entry ordinal)
    name: str  # normalized member name, e.g. "disc1/01.flac" (display + order key)
    declared_bytes: int  # ZipInfo.file_size (tar/RAR: the header's size)
    compressed_bytes: int  # ZipInfo.compress_size (tar/RAR: the archive file's size)


@dataclass(frozen=True)
class ArchivePlan:
    # Audio candidates only, in central-directory (infolist) / entry order.
    members: tuple[Member, ...]
    skipped: int  # non-audio regular files (ignored, counted)
    other_audio: int = 0  # of those, audio the server does not import (is_other_audio)


def _bounded_zip(fp: BinaryIO, limits: ArchiveLimits) -> zipfile.ZipFile:
    """A ``ZipFile`` over the open binary file ``fp`` (left open when the ZipFile closes).
    The central directory read before parsing is bounded per allowed entry by
    the limits' ``central_directory_bytes_per_member``."""
    cap = limits.max_archive_entries
    fp.seek(0)
    # Private helper, but it bounds ZipFile's in-memory
    # parse of the central directory before it happens.
    # Reason: zipfile's private end-record reader is not in the stubs.
    endrec = zipfile._EndRecData(fp)  # pyright: ignore[reportAttributeAccessIssue]
    if endrec is None:
        raise ValidationFailed(errors.upload_archive_invalid())
    # Reason: the end record's private index constants are not in the stubs.
    entries = zipfile._ECD_ENTRIES_TOTAL  # pyright: ignore[reportAttributeAccessIssue]
    # Reason: the end record's private index constants are not in the stubs.
    size = zipfile._ECD_SIZE  # pyright: ignore[reportAttributeAccessIssue]
    if endrec[entries] > cap or endrec[size] > cap * limits.central_directory_bytes_per_member:
        raise ValidationFailed(errors.upload_archive_too_many_members())
    fp.seek(0)
    return zipfile.ZipFile(fp)


def _is_open(path: object) -> "TypeIs[BinaryIO]":
    return hasattr(path, "read")


@contextmanager
def _zip_read_errors() -> Iterator[None]:
    """A ZIP that cannot be read is a refusal; an error that can pass is a retryable failure."""
    try:
        yield
    except (
        zipfile.BadZipFile,
        zipfile.LargeZipFile,
        EOFError,
        OSError,
        ValueError,
        struct.error,
        UnicodeDecodeError,
    ) as exc:
        if is_transient_read_error(exc):
            raise ValidationFailed(errors.upload_validation_failed()) from None
        raise ValidationFailed(errors.upload_archive_invalid()) from None


def inspect_archive(path: str | os.PathLike[str] | BinaryIO, limits: ArchiveLimits) -> ArchivePlan:
    """``path`` is a path, or a binary file already open (it is read, not closed)."""
    with (
        _zip_read_errors(),
        nullcontext(path) if _is_open(path) else open(path, "rb") as fp,
        _bounded_zip(fp, limits) as zf,
    ):
        return plan_zip(zf, fp, limits)


def plan_zip(zf: zipfile.ZipFile, fp: BinaryIO, limits: ArchiveLimits) -> ArchivePlan:
    """The plan of the archive ``zf`` is open on, read
    from ``fp``; one parse of the central directory."""
    cap = limits.max_archive_entries
    with _zip_read_errors():
        infos = zf.infolist()
        size = fp.seek(0, os.SEEK_END)
    if len(infos) > cap:
        raise ValidationFailed(errors.upload_archive_too_many_members())

    seen: set[str] = set()
    candidates: list[Member] = []
    skipped = other_audio = 0
    for index, info in enumerate(infos):
        mode = info.external_attr >> 16
        kind = stat.S_IFMT(mode) if mode else 0
        is_dir = info.is_dir() or kind == stat.S_IFDIR
        name = check_member(
            info.filename,
            is_dir=is_dir,
            declared=info.file_size,
            compressed=info.compress_size,
            limits=limits,
            seen=seen,
            refused=_zip_refusal(info, kind),
        )
        if name is None:
            if not is_dir:
                skipped += 1
                other_audio += is_other_audio(info.filename)
            continue
        candidates.append(Member(index, name, info.file_size, info.compress_size))

    # Each member passed its own ratio; the whole archive gets the rule of a tar
    # or RAR too (an overlapped ZIP points many entries at one copy).
    if sum(m.declared_bytes for m in candidates) > ratio_budget(limits, size):
        raise ValidationFailed(errors.upload_archive_ratio_exceeded())
    return ArchivePlan(tuple(candidates), skipped, other_audio)


def _zip_refusal(info: zipfile.ZipInfo, kind: int) -> errors.UploadError | None:
    """The ZIP-only reasons to refuse a member (an UploadError), or None."""
    if kind and kind not in (stat.S_IFREG, stat.S_IFDIR):
        return errors.upload_archive_unsafe_member()
    if info.flag_bits & 0x41:
        return errors.upload_archive_encrypted()
    if info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
        return errors.upload_archive_unsupported_compression()
    return None


def check_member(
    name: str,
    *,
    is_dir: bool,
    declared: int,
    compressed: int | None,
    limits: ArchiveLimits,
    seen: set[str],
    refused: errors.UploadError | None = None,
) -> str | None:
    """The per-member rules every archive format shares (one inspection for
    uploads and import folders). Raises ``ValidationFailed``
    for an unsafe path, a case-insensitive duplicate (``seen`` collects the
    folded names), a nested archive, or an audio member over the ratio cap. Returns the
    normalized name of an audio candidate, or None for a directory
    or a skipped entry (the caller counts the skipped ones).

    ``refused`` is the format's own refusal for this entry (an UploadError),
    raised after the path checks so every format reports in the same order.
    ``compressed`` is None when the format has no per-entry compressed size;
    its caller then checks the ratio for the whole archive."""
    name = name.replace("\\", "/")
    parts = name.split("/")
    if name.startswith("/") or _DRIVE.match(name) or ".." in parts:
        raise ValidationFailed(errors.upload_archive_unsafe_path())
    parts = [p for p in parts if p not in ("", ".")]
    normalized = unicodedata.normalize("NFC", "/".join(parts))
    folded = normalized.casefold()
    if folded in seen:
        raise ValidationFailed(errors.upload_archive_duplicate_names())
    seen.add(folded)
    if refused is not None:
        raise ValidationFailed(refused)
    lower = name.lower()
    if any(lower.endswith(ext) for ext in ARCHIVE_EXTENSIONS):
        raise ValidationFailed(errors.upload_archive_nested())
    if is_dir:
        return None
    suffix, helper = _suffix_and_helper(parts)
    if helper or suffix not in AUDIO_EXTENSIONS:
        return None
    if compressed is not None and declared > limits.max_compression_ratio * max(compressed, 1):
        raise ValidationFailed(errors.upload_archive_ratio_exceeded())
    return normalized


def _suffix_and_helper(parts: list[str]) -> tuple[str, bool]:
    """The entry's lower-cased suffix, and whether it is a macOS helper
    (under ``__MACOSX/`` or named ``._*``), from its non-empty path parts."""
    base = parts[-1] if parts else ""
    suffix = "." + base.rsplit(".", 1)[1].lower() if "." in base else ""
    return suffix, bool(parts and parts[0] == "__MACOSX") or base.startswith("._")


def is_other_audio(name: str) -> bool:
    """A skipped regular entry holding audio the server does not import (not
    a macOS helper): an import-folder archive holding one is never deleted."""
    parts = [p for p in name.replace("\\", "/").split("/") if p not in ("", ".")]
    suffix, helper = _suffix_and_helper(parts)
    return not helper and suffix in OTHER_AUDIO_EXTENSIONS


def copy_member(
    read: Callable[[int], bytes],
    write: Callable[[bytes], object],
    *,
    compressed_bytes: int,
    member_cap: int,
    budget_left: int,
    ratio: int,
    chunk_size: int,
    between: Callable[[], None] | None = None,
) -> tuple[int, str]:
    digest = hashlib.sha256()
    total = 0
    while True:
        if between is not None:
            between()
        try:
            block = read(chunk_size)
        except (zipfile.BadZipFile, zlib.error, EOFError):
            raise ValidationFailed(errors.upload_archive_corrupt()) from None
        if not block:
            return total, digest.hexdigest()
        total += len(block)
        if total > member_cap:
            raise ValidationFailed(errors.upload_archive_corrupt())
        if total > budget_left:
            raise ValidationFailed(errors.upload_archive_corrupt())
        if total > ratio * max(compressed_bytes, 1):
            raise ValidationFailed(errors.upload_archive_ratio_exceeded())
        digest.update(block)
        write(block)


def _staging_error(exc: Exception) -> Exception:
    """The typed error for a failure while staging members, else ``exc`` itself."""
    if isinstance(exc, (zipfile.BadZipFile, zlib.error, EOFError)):
        return ValidationFailed(errors.upload_archive_corrupt())
    if isinstance(exc, OSError):
        return ValidationFailed(
            errors.upload_disk_full() if is_disk_full(exc) else errors.upload_write_failed()
        )
    return exc


def copy_declared_member(
    read: Callable[[int], bytes],
    write: Callable[[bytes], object],
    member: Member,
    *,
    reserved: int,
    written: int,
    ratio: int,
    chunk_size: int,
    between: Callable[[], None] | None = None,
) -> tuple[int, str]:
    """``copy_member`` for both kinds of archive, with the two caps computed
    here and nowhere else: the member's declared size (more is a corrupt
    archive) and what is left of the reservation, which counted each entry's
    declared size."""
    return copy_member(
        read,
        write,
        compressed_bytes=member.compressed_bytes,
        member_cap=member.declared_bytes,
        budget_left=reserved - written,
        ratio=ratio,
        chunk_size=chunk_size,
        between=between,
    )


class _StagedMember(NamedTuple):
    item_uuid: str  # the child item's
    path: str
    nbytes: int
    sha256: str


class _KeptKey(NamedTuple):
    boot_id: str
    owner_id: int
    item_uuid: str  # the archive's
    review_version: int


@dataclass
class _KeptArchive:
    members: dict[str, _StagedMember]  # by child item UUID
    uploads_root: Path
    batch_uuid: str
    files: ReceiptFiles


class KeptMembers:
    """Members staged by a run that met a busy database, unpublished, for the
    next run of the same archive (any checker of this server run): it
    publishes them without copying them again. One entry per archive being
    unpacked at most; an entry dropped has its files removed, so it costs
    only the copy again."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._archives: dict[_KeptKey, _KeptArchive] = {}

    def take(self, key: _KeptKey) -> dict[str, _StagedMember]:
        with self._lock:
            kept = self._archives.pop(key, None)
        return {} if kept is None else kept.members

    def keep(
        self,
        key: _KeptKey,
        staged: list[_StagedMember],
        *,
        uploads_root: Path,
        batch_uuid: str,
        files: ReceiptFiles,
    ) -> None:
        if not staged:
            return  # nothing to keep: another archive's entry stays
        with self._lock:
            while len(self._archives) >= CONCURRENT_UNPACKS:
                dropped_key = next(iter(self._archives))
                dropped = self._archives.pop(dropped_key)
                # A cancel would no longer find these files. They go under the lock, so the
                # archive's next run cannot stage the same fixed names before they are gone.
                for child in dropped.members:
                    discard_child_files(
                        dropped.files,
                        dropped.uploads_root,
                        dropped_key.owner_id,
                        {"batch_uuid": dropped.batch_uuid, "item_uuid": child},
                    )
            self._archives[key] = _KeptArchive(
                {member.item_uuid: member for member in staged},
                uploads_root=uploads_root,
                batch_uuid=batch_uuid,
                files=files,
            )

    def release(
        self,
        uploads_root: Path,
        owner: int,
        item: dict,
        *,
        files: ReceiptFiles | None = None,
        taken: dict[str, _StagedMember] | None = None,
    ) -> None:
        """Remove the members a busy run kept for the archive ``item`` (its row's
        ``item_uuid`` and ``batch_uuid``) and forget them, when its run is given up
        (a cancel, a stale run). ``taken``: the members a run already took. Each file
        is a child's fixed name, its folder built from the archive's own ids."""
        with self._lock:
            keys = [
                key
                for key in self._archives
                if key.owner_id == owner and key.item_uuid == item["item_uuid"]
            ]
            members = [
                member for key in keys for member in self._archives.pop(key).members.values()
            ]
        members += list((taken or {}).values())
        for member in members:
            discard_child_files(
                files or ReceiptFiles(),
                uploads_root,
                owner,
                {"batch_uuid": item["batch_uuid"], "item_uuid": member.item_uuid},
            )


kept_members = KeptMembers()


@dataclass
class _ExpandRun:
    """One expansion's state, read by its failure handler and ``finally`` as it stands."""

    claimed: dict
    kept_key: _KeptKey
    kept: dict[str, _StagedMember]
    staged: list[_StagedMember] = field(default_factory=list)
    published: set[str] = field(default_factory=set)
    reservation: int | None = None
    overhead: int | None = None

    @property
    def owner(self) -> int:
        return self.claimed["owner_id"]

    @property
    def parent(self) -> str:
        return self.claimed["item_uuid"]


def _unpublished(children: list[dict], published: set[str]) -> list[dict]:
    """The children published neither by an earlier run nor by this one."""
    return [c for c in children if c["source_path"] is None and c["item_uuid"] not in published]


class ZipExpander:
    """The validation worker's zip_handler: expands a received ZIP into
    ordered child items, one opaque staged file per audio member."""

    def __init__(
        self,
        database: Database,
        *,
        uploads_root: Path,
        boot_id: str,
        ledger: StorageLedger,
        archive_limits: Callable[[], ArchiveLimits],
        files: ReceiptFiles | None = None,
        clock: Callable[[], float] = time.time,
        chunk_size: int = 1024 * 1024,
    ) -> None:
        self._database = database
        self._root = uploads_root
        self._boot_id = boot_id
        self._ledger = ledger
        self._archive_limits = archive_limits
        self._files = files or ReceiptFiles()
        self._clock = clock
        self._chunk_size = chunk_size

    def __call__(
        self, claimed: dict, *, token: CancelToken, stopping: Callable[[], bool]
    ) -> CheckOutcome:
        owner = claimed["owner_id"]
        if claimed["parent_item_uuid"] is not None:
            raise ValidationFailed(errors.upload_archive_nested())  # a child is never expanded
        limits = self._archive_limits()
        kept_key = _KeptKey(self._boot_id, owner, claimed["item_uuid"], claimed["review_version"])
        run = _ExpandRun(claimed, kept_key, kept_members.take(kept_key))
        opened = ExitStack()  # the archive, opened once for the plan and the unpacking
        try:
            path = Path(claimed["source_path"])
            assert_within(path, owner_dir(self._root, owner))
            zf, plan = self._open_and_plan(path, limits, opened)
            block = block_size(owner_dir(self._root, owner))
            reserved = self._reserve(run, path, plan, block)
            children = self._write_manifest(run, plan)
            if children is None:
                return CheckOutcome.STALE
            by_name = {m.name: m for m in plan.members}
            if {c["member_order_key"] for c in children} != set(by_name) or len(children) != len(
                by_name
            ):
                raise ValidationFailed(errors.upload_validation_failed())
            run.staged = self._stage(
                zf, children, by_name, owner, limits, reserved, token, stopping, run.kept
            )
            opened.close()
            if not self._publish(run, children, by_name, block):
                return CheckOutcome.STALE
            self._after_publish(run, children, path)
            return CheckOutcome.EXPANDED
        # Reason: Any failure is mapped and raised by the failure handler.
        except Exception as exc:  # noqa: BLE001
            self._on_failure(exc, run, token, stopping)
        finally:
            opened.close()
            for held in (run.reservation, run.overhead):
                if held is not None:
                    self._release(held)

    @staticmethod
    def _open_and_plan(
        path: Path, limits: ArchiveLimits, opened: ExitStack
    ) -> tuple[zipfile.ZipFile, ArchivePlan]:
        with _zip_read_errors():
            # Reason: The file is entered into the caller's exit stack, which closes it.
            fp = opened.enter_context(open(path, "rb"))  # noqa: SIM115
            zf = opened.enter_context(_bounded_zip(fp, limits))
            return zf, plan_zip(zf, fp, limits)

    def _reserve(self, run: _ExpandRun, path: Path, plan: ArchivePlan, block: int) -> int:
        """Reserves what is still to unpack, into ``run`` as each is taken; returns
        the disk cost the copy may write."""
        # An earlier run may have published some chunks: only the rest is reserved.
        done = {
            c["member_order_key"]
            for c in self._database.list_upload_children(owner_id=run.owner, item_uuid=run.parent)
            if c["source_path"] is not None
        }
        pending = [m for m in plan.members if m.name not in done]
        unpacked = sum(m.declared_bytes for m in pending)
        reserved = sum(disk_cost(m.declared_bytes, block) for m in pending)
        # Members a busy run kept already took their space from the disk: not asked for again.
        on_disk = [member for member in run.kept.values() if Path(member.path).is_file()]
        fresh = max(0, unpacked - sum(member.nbytes for member in on_disk))
        fresh_cost = max(
            fresh, reserved - sum(disk_cost(member.nbytes, block) for member in on_disk)
        )
        try:
            # The ZIP's own source makes way for what it unpacks into. The owner is
            # counted the declared bytes; the blocks beyond them hold the disk only.
            run.reservation = self._ledger.reserve(
                owner_id=run.owner,
                purpose=UPLOAD_EXPAND,
                nbytes=fresh,
                subject_ref=run.parent,
                counts=unpacked,
                credit=path.stat().st_size,
            )
            # The overhead uses import_unpack: the same flags (floor
            # only, not counted); its subject is the upload item.
            run.overhead = self._ledger.reserve(
                owner_id=run.owner,
                purpose=IMPORT_UNPACK,
                nbytes=fresh_cost - fresh,
                subject_ref=run.parent,
            )
        except InsufficientStorage as exc:
            if exc.code == "storage_limit_exceeded":
                raise ValidationFailed(
                    errors.upload_archive_over_limit(exc, unpacked_bytes=unpacked)
                ) from None
            raise ValidationFailed(errors.upload_storage_refused(exc)) from None
        return reserved

    def _write_manifest(self, run: _ExpandRun, plan: ArchivePlan) -> list[dict] | None:
        """The archive's children, the manifest written in chunks; None when the run is stale."""
        names = [(m.name, m.declared_bytes) for m in plan.members]
        children = None  # the range has at least one start
        for start in range(0, max(len(names), 1), database_core.ROWS_PER_TRANSACTION):
            children = self._database.ensure_upload_manifest(
                owner_id=run.owner,
                item_uuid=run.parent,
                boot_id=self._boot_id,
                review_version=run.claimed["review_version"],
                members=names,
                skipped=plan.skipped,
                now=int(self._clock()),
                start=start,
                chunk=database_core.ROWS_PER_TRANSACTION,
            )
            if children is None:
                kept_members.release(
                    self._root, run.owner, run.claimed, files=self._files, taken=run.kept
                )
                return None
            if children:  # complete: written by this chunk, or by an earlier run
                break
        return children

    def _publish(
        self, run: _ExpandRun, children: list[dict], by_name: dict[str, Member], block: int
    ) -> bool:
        """Publishes the staged children in chunks, into
        ``run.published``; False when the run is stale."""
        costs = {c["item_uuid"]: by_name[c["member_order_key"]].declared_bytes for c in children}
        overheads = {
            c["item_uuid"]: disk_cost(by_name[c["member_order_key"]].declared_bytes, block)
            - costs[c["item_uuid"]]
            for c in children
        }
        staged = run.staged
        for start in range(0, max(len(staged), 1), database_core.ROWS_PER_TRANSACTION):
            done_now = self._database.finish_upload_expansion(
                owner_id=run.owner,
                item_uuid=run.parent,
                boot_id=self._boot_id,
                review_version=run.claimed["review_version"],
                staged=staged[start : start + database_core.ROWS_PER_TRANSACTION],
                reservation_id=not_none(run.reservation, "the expansion's reservation"),
                source_purpose=UPLOAD_SOURCE,
                now=int(self._clock()),
                last=start + database_core.ROWS_PER_TRANSACTION >= len(staged),
                costs=costs,
                overhead_id=run.overhead,
                overheads=overheads,
            )
            if done_now is False:
                # What this run staged and did not publish must not outlive the step.
                self._discard_children(run.owner, _unpublished(children, run.published))
                kept_members.release(self._root, run.owner, run.claimed, files=self._files)
                return False
            run.published |= done_now
        return True

    def _after_publish(self, run: _ExpandRun, children: list[dict], path: Path) -> None:
        # past the flip nothing may reach the failure handler (it would discard published files)
        try:
            # A child cancelled while it was being staged is not published; its file goes.
            self._discard_children(run.owner, _unpublished(children, run.published))
            release_staged_source(  # the path was checked inside the owner's stage above
                self._database,
                item_uuid=run.parent,
                path=path,
                files=self._files,
                within=owner_dir(self._root, run.owner),
                now=int(self._clock()),
                from_states=("expanded",),
                owner_id=run.owner,
                remove=remove_verified,
            )
        # Reason: The archive is expanded; a source not released is only logged.
        except Exception as e:  # noqa: BLE001
            log.warning("expanded archive not released: %s", type(e).__name__)

    def _on_failure(
        self, exc: Exception, run: _ExpandRun, token: CancelToken, stopping: Callable[[], bool]
    ) -> Never:
        """Raises what the step ends with; called while ``exc`` is being handled."""
        if stopping() and not token.cancelled:
            # A restart reuses the manifest and overwrites the files; record nothing.
            if isinstance(exc, ValidationInterrupted):
                # Reason: Only called from an except block, so this re-raises the step's exception.
                raise  # noqa: PLE0704
            raise ValidationInterrupted() from exc
        if is_sqlite_busy(exc):
            # The run is given back and tried again: what
            # it staged and did not publish waits for it.
            kept_members.keep(
                run.kept_key,
                [
                    member
                    for member in (run.staged or run.kept.values())
                    if member.item_uuid not in run.published
                ],
                uploads_root=self._root,
                batch_uuid=run.claimed["batch_uuid"],
                files=self._files,
            )
            # Reason: Only called from an except block, so this re-raises the step's exception.
            raise  # noqa: PLE0704
        try:
            # Published children keep their files while their rows stay; a
            # failure that deletes the rows has the worker remove them.
            self._discard_children(
                run.owner,
                [
                    c
                    for c in self._database.list_upload_children(
                        owner_id=run.owner, item_uuid=run.parent
                    )
                    if c["source_path"] is None
                ],
            )
        # Reason: Never masks the original failure, which is raised below.
        except Exception as e:  # noqa: BLE001
            log.warning("archive child files not discarded: %s", type(e).__name__)
        mapped = _staging_error(exc)
        if mapped is exc:
            # Reason: Only called from an except block, so this re-raises the step's exception.
            raise  # noqa: PLE0704
        raise mapped from None

    def _release(self, reservation_id: int) -> None:
        try:
            self._ledger.release(reservation_id)
        # Reason: Never replaces the step's outcome or skips the other reservation.
        except Exception as e:  # noqa: BLE001
            # Never replaces the step's outcome or skips the other reservation; the
            # next start's reconcile releases the lease of this server run.
            log.warning("expanded archive reservation not released: %s", type(e).__name__)

    def _discard_children(self, owner: int, children: list[dict]) -> None:
        for child in children:
            discard_child_files(self._files, self._root, owner, child)

    def _stage(
        self,
        zf: zipfile.ZipFile,
        children: list[dict],
        by_name: dict[str, Member],
        owner: int,
        limits: ArchiveLimits,
        reserved: int,
        token: CancelToken,
        stopping: Callable[[], bool],
        kept: dict[str, _StagedMember] | None = None,
    ) -> list[_StagedMember]:
        def between() -> None:
            if token.cancelled or stopping():
                raise ValidationInterrupted()

        files, staged, written = self._files, [], 0
        infos = zf.infolist()
        for child in children:
            if child["source_path"] is not None:
                continue  # published by an earlier run: it stays as it is
            if child["state"] != "validating":
                discard_child_files(files, self._root, owner, child)  # cancelled since the last run
                continue
            member = by_name[child["member_order_key"]]
            earlier = (kept or {}).get(child["item_uuid"])
            if earlier is not None and Path(earlier.path).is_file():
                written += earlier.nbytes  # staged by a run a busy database cut short
                staged.append(earlier)
                continue
            folder = _item_dir(self._root, owner, child)
            files.make_dir(folder)
            part = folder / "source.part"
            files.remove(part)
            handle = files.open_part(part)
            try:
                with zf.open(infos[member.index]) as src:
                    total, digest = copy_declared_member(
                        src.read,
                        # Reason: copy_declared_member calls write before it returns, in this
                        # iteration.
                        lambda b: files.write_block(handle, b),  # noqa: B023
                        member,
                        reserved=reserved,
                        written=written,
                        ratio=limits.max_compression_ratio,
                        chunk_size=self._chunk_size,
                        between=between,
                    )
                files.sync_close(handle)
            except BaseException:
                files.close(handle)
                raise
            files.rename(part, folder / "source")
            files.sync_dir(folder)
            written += total
            staged.append(_StagedMember(child["item_uuid"], str(folder / "source"), total, digest))
        return staged


def reconcile_expanded_archives(database: Database, uploads_root: Path) -> int:
    """ZIP startup cleanup: remove leftover archives of expanded parents and
    fixed-name files of cancelled or failed children. Idempotent; a failing
    row is logged by type and skipped. Returns how many archives were released."""
    files, released = ReceiptFiles(), 0
    for row in database.list_expanded_upload_archives():
        try:
            if release_staged_source(
                database,
                item_uuid=row["item_uuid"],
                path=Path(row["source_path"]),
                files=files,
                within=owner_dir(uploads_root, row["owner_id"]),
                now=int(time.time()),
                from_states=("expanded",),
                owner_id=row["owner_id"],
                remove=remove_verified,
            ):
                released += 1
        # Reason: One archive not released is logged and the start-up pass goes on.
        except Exception as e:  # noqa: BLE001
            log.warning("expanded archive not released: %s", type(e).__name__)
    batch_folder_exists: dict[tuple, bool] = {}
    for row in database.list_ended_upload_children():
        try:
            # The janitor removes a batch's folder once no item of it is live, so a
            # missing folder means no child file of that batch can be left.
            batch = (row["owner_id"], row["batch_uuid"])
            if batch not in batch_folder_exists:
                folder = owner_dir(uploads_root, row["owner_id"]) / _safe_uuid(row["batch_uuid"])
                assert_within(folder, uploads_root)
                batch_folder_exists[batch] = os.path.isdir(folder)
            if not batch_folder_exists[batch]:
                continue
            discard_child_files(files, uploads_root, row["owner_id"], row)
        # Reason: One ended child's files not removed is logged and the pass goes on.
        except Exception as e:  # noqa: BLE001
            log.warning("ended child files not removed: %s", type(e).__name__)
    return released

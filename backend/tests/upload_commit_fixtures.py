"""Shared setup for the commit-worker tests.

An accepted commit is written with plain SQL the way the commit route leaves
it (receipt, item ``committing`` with its reserved track uuid, journal
``committing``), so the worker tests never depend on the acceptance code.
Process steps are fakes: the probe returns a detected-metadata dict, the exact
hash follows the file's bytes, and the tag writer copies the source and records
the tags it was asked to write.
"""

import hashlib
import json
import uuid as uuid_mod
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Any, TypedDict

from app.database.database import Database
from app.services.audio_identity import (
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
    compute_exact,
)
from app.services.cover_art_manager import CoverArtAddResult
from app.services.ffmpeg_runner import FfmpegProcessRegistry
from app.services.metadata import write_metadata_tags
from app.services.storage_ledger import StorageLedger
from app.services.upload_commit import UploadCommitWorker, _ComputeExact, _CoverArt
from app.services.upload_validation import staged_identity_columns
from app.services.waiting_work import WaitingWork
from app.services.work_pool import SourceLevel, UserTurns, WorkLevel, WorkPool
from tests.identity_worker_fixtures import sql
from tests.pool_rig import SourcePoolRig
from tests.sqlite_helpers import sql_exec
from tests.tool_call_capture import option_fields, tool_call
from tests.upload_validation_fixtures import (
    BOOT,
    FakeProbe,
    FakeRegistry,
    detected,
    exact_for,
    stage_item,
)

__all__ = ["BOOT", "FakeProbe", "FakeRegistry", "detected", "exact_for", "stage_item"]

NOW = 1_700_000_000
NO_ACKS = '{"library_tracks":[],"staged_items":[]}'


class FreeSpace:
    def __init__(self, free: int | BaseException = 10**12) -> None:
        self.free = free

    def __call__(self, path: Path) -> object:
        class Usage:
            free: int

        usage = Usage()
        if isinstance(self.free, BaseException):
            raise self.free
        usage.free = self.free
        return usage


def make_ledger(
    db: Database, music: Path, *, free: int | BaseException = 10**12, boot_id: str = BOOT
) -> StorageLedger:
    return StorageLedger(
        db,
        path=music,
        floor_bytes=0,
        boot_id=boot_id,
        default_limit_bytes=None,
        disk_usage=FreeSpace(free),
    )


class FakeExact:
    """``compute_exact`` stand-in: the exact hash of the file's bytes, unless
    ``result`` (a value or an exception) is set."""

    def __init__(self) -> None:
        self.calls: list[dict] = []
        self.result: Any = None

    def __call__(
        self, path: Path, codec_hint: str | None, **kwargs: object
    ) -> ExactAudioHash | ExactUnavailable:
        options = tool_call(compute_exact, path, codec_hint, **kwargs)["options"]
        self.calls.append({"path": Path(path), "codec_hint": codec_hint, **option_fields(options)})
        if isinstance(self.result, BaseException):
            raise self.result
        if self.result is not None:
            return self.result
        return exact_for(Path(path).read_bytes())


class FakeTagWriter:
    """``write_metadata_tags`` stand-in: dest = source bytes (+ ``extra``), tags recorded."""

    def __init__(self, extra: bytes = b"") -> None:
        self.calls: list[dict] = []
        self.extra = extra
        self.raises: BaseException | None = None

    def __call__(
        self, source: Path, dest: Path, tags: Mapping[str, str | None], **kwargs: object
    ) -> None:
        options = tool_call(write_metadata_tags, source, dest, tags, **kwargs)["options"]
        self.calls.append(
            {
                "source": Path(source),
                "dest": Path(dest),
                "tags": dict(tags),
                **option_fields(options),
            }
        )
        if self.raises is not None:
            raise self.raises
        Path(dest).write_bytes(Path(source).read_bytes() + self.extra)


class FakeArt:
    """``extract_cover_art_bytes`` stand-in."""

    def __init__(self, data: bytes | None = b"PNG-bytes") -> None:
        self.data = data
        self.calls: list[Path] = []
        self.kwargs: list[dict] = []  # the forced demuxer is visible
        self.raises: BaseException | None = None

    def __call__(self, path: Path, **kwargs: object) -> bytes | None:
        self.calls.append(Path(path))
        self.kwargs.append(kwargs)
        if self.raises is not None:
            raise self.raises
        return self.data


class FakeCoverArt:
    """``CoverArtManager`` stand-in: one art id per distinct image."""

    def __init__(self, first_id: int = 500) -> None:
        self.ids: dict[bytes, int] = {}
        self.next_id = first_id
        self.calls: list[bytes] = []
        self.raises: BaseException | None = None
        self.released: list[int] = []

    def release_if_unreferenced(self, cover_art_id: int) -> bool:
        self.released.append(cover_art_id)
        return True

    def release_for_commit(self, cover_art_id: int, *, owner_id: int, operation_uuid: str) -> bool:
        self.released.append(cover_art_id)
        return True

    def get_album_art(self, cover_art_id: int) -> Path | None:
        raise AssertionError("these tests never read a stored image")

    def add_album_art_with_status(self, image: bytes, *, owner_id: int) -> CoverArtAddResult:
        self.calls.append(image)
        if self.raises is not None:
            raise self.raises
        if image in self.ids:
            return CoverArtAddResult(cover_art_id=self.ids[image], was_created=False)
        self.ids[image] = self.next_id
        self.next_id += 1
        return CoverArtAddResult(cover_art_id=self.ids[image], was_created=True)


def ready_item(
    db: Database,
    uploads_root: Path,
    *,
    meta: object = None,
    # Reason: callers splat untyped option dicts that a typed signature rejects
    identity=None,  # noqa: ANN001
    # Reason: callers splat untyped option dicts that a typed signature rejects
    identity_columns=None,  # noqa: ANN001
    # Reason: callers splat untyped option dicts that a typed signature rejects
    **kwargs,  # noqa: ANN003
) -> dict:
    """A review_ready item with its detected metadata and staged identity (plain SQL)."""
    staged = stage_item(db, uploads_root, state="review_ready", **kwargs)
    content = staged["source"].read_bytes()
    meta = meta or detected()
    sql(
        db,
        "UPDATE upload_items SET detected_metadata = ?, kind = 'audio', duplicate_report = ?"
        " WHERE owner_id = ? AND item_uuid = ?",
        (
            json.dumps(meta),
            '{"v":1,"status":"failed","exact":null,"fingerprint":null,"matches":[]}',
            staged["owner_id"],
            staged["item_uuid"],
        ),
    )
    if identity_columns is None:
        identity = identity or AudioIdentity(
            exact=exact_for(content), tool_versions="ffmpeg 8.1", computed_at=1700
        )
        identity_columns = staged_identity_columns(identity)
    names = list(identity_columns)
    sql(
        db,
        f"INSERT INTO upload_item_audio_identity (owner_id, item_uuid, {', '.join(names)})"
        f" VALUES (?, ?, {', '.join('?' * len(names))})",
        (staged["owner_id"], staged["item_uuid"], *identity_columns.values()),
    )
    return {**staged, "meta": meta, "content": content}


def accept(
    db: Database,
    staged: dict,
    *,
    edits: dict | None = None,
    write_tags: bool = False,
    acks: str = NO_ACKS,
    op: str | None = None,
    track: str | None = None,
    ext: str = ".flac",
    created_at: int = NOW,
    lease: str | None = None,
) -> dict:
    """What an accepted commit leaves: receipt, item committing, journal committing."""
    op = op or str(uuid_mod.uuid4())
    track = track or str(uuid_mod.uuid4())
    owner, item = staged["owner_id"], staged["item_uuid"]
    work = staged["source"].parent / f"work-{op}{ext}"
    sql(
        db,
        "INSERT INTO operation_receipts (owner_id, operation_uuid, kind, request_hash, created_at,"
        " result) VALUES (?, ?, 'upload_commit', ?, ?, ?)",
        (owner, op, hashlib.sha256(op.encode()).hexdigest(), created_at, item),
    )
    sql(
        db,
        "UPDATE upload_items SET state = 'committing', lease_boot_id = ?"
        " WHERE owner_id = ? AND item_uuid = ?",
        (lease, owner, item),
    )
    sql(
        db,
        "INSERT INTO upload_commit_journal (owner_id, operation_uuid, item_uuid, state,"
        " base_review_version, reserved_track_uuid, edits, write_tags, acknowledged_duplicates,"
        " source_path, work_path, lease_boot_id, created_at, updated_at)"
        " VALUES (?, ?, ?, 'committing', 0, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        (
            owner,
            op,
            item,
            track,
            json.dumps(edits or {}),
            int(write_tags),
            acks,
            str(staged["source"]),
            str(work),
            lease,
            created_at,
            created_at,
        ),
    )
    return {**staged, "op": op, "track": track, "work": work}


def import_without_review(db: Database, staged: dict, *, import_duplicates: bool = False) -> dict:
    """Mark the item's upload as Import without review (batch and item), with
    ``import_duplicates`` as one that also imports what the library has."""
    sql_exec(
        db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )
    sql_exec(
        db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    if import_duplicates:
        sql_exec(
            db,
            "UPDATE upload_batches SET import_duplicates = 1 WHERE owner_id = ? AND batch_uuid = ?",
            (staged["owner_id"], staged["batch_uuid"]),
        )
        sql_exec(
            db,
            "UPDATE upload_items SET import_duplicates = 1 WHERE owner_id = ? AND item_uuid = ?",
            (staged["owner_id"], staged["item_uuid"]),
        )
    return staged


def journal(db: Database, commit: dict) -> dict:
    [row] = sql(
        db,
        "SELECT * FROM upload_commit_journal WHERE owner_id = ? AND operation_uuid = ?",
        (commit["owner_id"], commit["op"]),
    )
    return row


def reservations(db: Database, owner_id: int) -> list[dict]:
    return sql(
        db,
        "SELECT purpose, subject_ref, bytes, lease_boot_id FROM storage_reservations"
        " WHERE owner_id = ? ORDER BY id",
        (owner_id,),
    )


def library_root(db: Database, music: Path, owner_id: int) -> Path:
    [user] = sql(db, "SELECT library_folder FROM users WHERE id = ?", (owner_id,))
    return music / user["library_folder"]


class CommitWorkerOptions(TypedDict, total=False):
    after_prepared: Callable[[dict], str] | None
    idle_poll_s: float
    seam: Callable[[str], None] | None
    pool: WorkPool | None
    instance: int
    sources: Mapping[str, SourceLevel] | None
    turns: UserTurns | None
    waiting_work: WaitingWork | None
    unusable_named: set[int] | None


def make_commit_worker(
    db: Database,
    music: Path,
    *,
    probe: Callable[..., dict] | None = None,
    exact: _ComputeExact | None = None,
    tag_writer: Callable[..., None] | None = None,
    art: Callable[..., bytes | None] | None = None,
    cover_art: _CoverArt | None = None,
    ledger: StorageLedger | None = None,
    boot_id: str = BOOT,
    registry: FfmpegProcessRegistry | None = None,
    clock: Callable[[], float] | None = None,
    # Reason: callers splat untyped option dicts that a typed signature rejects
    **kwargs,  # noqa: ANN003
) -> UploadCommitWorker:
    return UploadCommitWorker(
        db,
        uploads_root=music / ".uploads",
        music_library_dir=music,
        boot_id=boot_id,
        ledger=ledger or make_ledger(db, music, boot_id=boot_id),
        cover_art=cover_art or FakeCoverArt(),
        registry=registry or FakeRegistry(),
        clock=clock or (lambda: NOW + 5),
        probe=probe or FakeProbe(),
        compute_exact=exact or FakeExact(),
        write_tags=tag_writer or FakeTagWriter(),
        extract_art=art or FakeArt(None),
        **kwargs,
    )


class CommitPool(SourcePoolRig):
    """The importers' pool: one ``upload_import`` level on ``import_queue_level``;
    its wake wakes every worker built through ``worker``."""

    def __init__(
        self,
        db: Database,
        *,
        hard_maximum: int = 2,
        budget: int | None = None,
        boot_id: str = BOOT,
        query: Callable[[], WorkLevel | None] | None = None,
    ) -> None:

        def queue_level(**kw: str) -> str | None:  # looked up at each call: a test may replace it
            return db.import_queue_level(**kw)

        super().__init__(
            db,
            source="upload_import",
            queue_level=queue_level,
            make_worker=make_commit_worker,
            hard_maximum=hard_maximum,
            budget=budget,
            boot_id=boot_id,
            query=query,
        )


def sha(path: Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def copy_tree_hashes(root: Path) -> dict:
    return {str(p.relative_to(root)): sha(p) for p in sorted(root.rglob("*")) if p.is_file()}

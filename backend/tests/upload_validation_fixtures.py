"""Shared setup for the validation-worker tests.

Rows are written and read with plain SQL (``identity_worker_fixtures.sql``) so
expected state never comes from the code under test. Items are staged the way
the upload PUT leaves them: ``validating``, no lease, a ``source`` file under
``<uploads root>/<owner_id>/<batch>/<item>/`` and one durable ``upload_source``
quota row.
"""

import hashlib
import itertools
import json
import os
import uuid as uuid_mod
from collections.abc import Callable, Hashable, Iterable, Mapping
from pathlib import Path
from typing import Required, TypedDict, Unpack

import pytest

from app import config
from app.config import Settings
from app.core.job_runtime import CancelTokens
from app.database.database import Database
from app.services.audio_identity import (
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
    FingerprintIdentity,
    FingerprintUnavailable,
    compute_identity,
)
from app.services.duplicate_detection import MatcherParams
from app.services.ffmpeg_runner import NO_OPTIONS, FfmpegProcessRegistry, ToolOptions
from app.services.fingerprinter import Fingerprinter, FingerprintFailure, RawFingerprint
from app.services.matching_helper import MatchingHelper
from app.services.storage_ledger import UPLOAD_SOURCE
from app.services.upload_validation import (
    UploadValidationWorker,
    ZipHandler,
    probe_upload,
    upload_check_level,
)
from app.services.waiting_work import WaitingWork
from app.services.work_pool import SourceLevel, UserTurns, WorkLevel, WorkPool
from tests.identity_worker_fixtures import sql
from tests.pool_rig import BOOT, SourcePoolRig
from tests.tool_call_capture import option_fields, tool_call

DEAD_BOOT = "boot-dead"
_counter = itertools.count(1)


def new_uuid() -> str:
    return str(uuid_mod.uuid4())


STAGE_COLUMNS = ("part_path", "updated_at")  # the columns a caller may set in the insert


class StageColumns(TypedDict, total=False):
    part_path: str | None
    updated_at: int


class StageFields(StageColumns, total=False):
    batch_uuid: str | None
    item_uuid: str | None
    lease: str | None
    progress_at: int | None
    batch_created_at: int
    record_source: bool


class ZipStageFields(StageFields, total=False):
    owner_id: int | None
    state: str


class ReadyFields(StageFields, total=False):
    owner_id: int | None
    content: bytes
    filename: str


class StageOptions(ReadyFields, total=False):
    state: str


def stage_item(
    # Reason: callers pass both database kinds; the body reads owner_id unguarded
    db,  # noqa: ANN001
    uploads_root: Path,
    *,
    owner_id: int | None = None,
    content: bytes = b"audio-A",
    batch_uuid: str | None = None,
    item_uuid: str | None = None,
    filename: str = "a.flac",
    state: str = "validating",
    lease: str | None = None,
    progress_at: int | None = None,
    batch_created_at: int = 100,
    record_source: bool = True,
    **columns: object,
) -> dict:
    """One staged item (and its batch, if new) as the upload PUT leaves it. ``columns``
    (only ``STAGE_COLUMNS``) are written with the insert. Without ``record_source``
    the file is still planted and returned, but the row records no ``source_path``
    and no quota row is written."""
    unknown = sorted(set(columns) - set(STAGE_COLUMNS))
    if unknown:
        raise ValueError(f"stage_item cannot set {unknown}")
    owner = owner_id if owner_id is not None else db.owner_id
    batch = batch_uuid or new_uuid()
    item = item_uuid or new_uuid()
    n = next(_counter)
    folder = uploads_root / str(owner) / batch / item
    folder.mkdir(parents=True, exist_ok=True)
    source = folder / "source"
    source.write_bytes(content)
    sql(
        db,
        "INSERT OR IGNORE INTO upload_batches (owner_id, batch_uuid, created_at, updated_at) "
        "VALUES (?, ?, ?, ?)",
        (owner, batch, batch_created_at, batch_created_at),
    )
    row = {"updated_at": 100, **columns}
    extra = [name for name in STAGE_COLUMNS if name in row]
    sql(
        db,
        "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, filename, selection_index, "
        "expected_bytes, expected_sha256, received_bytes, received_sha256, source_path, state, "
        f"lease_boot_id, created_at, progress_at, {', '.join(extra)}) "
        f"VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, {', '.join('?' * len(extra))})",
        (
            owner,
            item,
            batch,
            filename,
            n,
            len(content),
            hashlib.sha256(content).hexdigest(),
            len(content),
            hashlib.sha256(content).hexdigest(),
            str(source) if record_source else None,
            state,
            lease,
            100,
            progress_at if progress_at is not None else 1000 + n,
            *(row[name] for name in extra),
        ),
    )
    if record_source:
        sql(
            db,
            "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, "
            "bytes, lease_boot_id, created_at) VALUES (?, ?, ?, ?, NULL, 0)",
            (owner, UPLOAD_SOURCE, item, len(content)),
        )
    return {"owner_id": owner, "item_uuid": item, "batch_uuid": batch, "source": source}


def stage_archive_file(db: Database, uploads_root: Path, *, content: bytes = b"audio-A") -> dict:
    """A staged file out of an unpacked archive; the archive's item records no source."""
    archive = stage_item(db, uploads_root, state="review_ready", record_source=False)
    sql(
        db,
        "UPDATE upload_items SET state = 'expanded', kind = 'zip' WHERE item_uuid = ?",
        (archive["item_uuid"],),
    )
    staged = stage_item(db, uploads_root, content=content, batch_uuid=archive["batch_uuid"])
    sql(
        db,
        "UPDATE upload_items SET parent_item_uuid = ?, member_order_key = 'a.flac' "
        "WHERE item_uuid = ?",
        (archive["item_uuid"], staged["item_uuid"]),
    )
    return staged


def every_look_raises(monkeypatch: pytest.MonkeyPatch, path: Path, error: OSError) -> None:
    """Every look at ``path`` (``os.lstat`` and ``os.stat``) raises ``error``."""
    for name in ("lstat", "stat"):
        current = getattr(os, name)

        def look(
            target: object,
            *args: object,
            _real: Callable[..., os.stat_result] = current,
            **kwargs: object,
        ) -> os.stat_result:
            if str(target) == str(path):
                raise error
            return _real(target, *args, **kwargs)

        monkeypatch.setattr(os, name, look)


def item_row(db: Database, staged: dict) -> dict:
    [row] = sql(
        db,
        "SELECT * FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return row


def identity_row(db: Database, staged: dict) -> dict | None:
    rows = sql(
        db,
        "SELECT * FROM upload_item_audio_identity WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return rows[0] if rows else None


def report_of(db: Database, staged: dict) -> dict | None:
    text = item_row(db, staged)["duplicate_report"]
    return None if text is None else json.loads(text)


def source_rows(db: Database, staged: dict) -> list[dict]:
    return sql(
        db,
        "SELECT purpose, bytes FROM storage_reservations WHERE owner_id = ? AND subject_ref = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )


def detected(
    codec: str = "flac",
    *,
    duration_s: float | None = 12.5,
    mime: str = "audio/flac",
    container: str = "flac",
    title: str | None = "Airbag",
) -> dict:
    return {
        "v": 1,
        "container": container,
        "codec": codec,
        "mime": mime,
        "duration_s": duration_s,
        "bitrate_kbps": 900.0,
        "sample_rate_hz": 44100,
        "channels": 2,
        "has_album_art": False,
        "tags": {
            "title": title,
            "artist": "Radiohead",
            "album": "OK Computer",
            "album_artist": None,
            "date": None,
            "year": None,
            "genre": None,
            "track_number": None,
            "disc_number": None,
        },
    }


class ProbeKwargs(TypedDict, total=False):
    timeout_s: float
    options: Required[ToolOptions]
    run: Callable[..., object]


class FakeProbe:
    """``probe_upload`` stand-in: returns ``result`` (a dict, or an exception to raise)."""

    def __init__(self, result: dict | BaseException | None = None) -> None:
        self.result = detected() if result is None else result
        self.calls: list[dict] = []
        self.mid: Callable[[], object] | None = (
            None  # runs once inside the probe (a racing request)
        )

    def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> dict:
        options = tool_call(probe_upload, path, **kwargs)["options"]
        self.calls.append({"path": Path(path), **option_fields(options)})
        if self.mid is not None:
            mid, self.mid = self.mid, None
            mid()
        if isinstance(self.result, BaseException):
            raise self.result
        return self.result


def exact_for(content: bytes) -> ExactAudioHash:
    """An exact hash that follows the file's bytes (what the fake decodes)."""
    return ExactAudioHash("pcm_sha256", hashlib.sha256(content).hexdigest(), 44100, 2, 16)


VARIED = tuple(i << 18 for i in range(200))


def print_of(items: Iterable[int] = VARIED, duration_s: float = 200.0) -> FingerprintIdentity:
    return FingerprintIdentity("current", "fakeprint", "chromaprint-2", duration_s, tuple(items))


class FakeCompute:
    """``compute_identity`` stand-in: exact from the file's bytes; the print from
    ``prints[content]`` (default: none when no fingerprinter is passed, else a varied print)."""

    def __init__(self) -> None:
        self.calls: list[dict] = []
        self.prints: dict[bytes, FingerprintIdentity | FingerprintUnavailable] = {}
        self.exact: dict[bytes, ExactAudioHash | ExactUnavailable] = {}
        self.raises: BaseException | None = None
        self.mid: Callable[[], object] | None = None

    def __call__(self, path: Path, codec_hint: str | None, **kwargs: object) -> AudioIdentity:
        call = tool_call(compute_identity, path, codec_hint, **kwargs)
        self.calls.append({**call, "path": Path(path)})
        if self.mid is not None:
            mid, self.mid = self.mid, None
            mid()
        if self.raises is not None:
            raise self.raises
        content = Path(path).read_bytes()
        fingerprint = None
        if call["fingerprinter"] is not None:
            fingerprint = self.prints.get(content, print_of())
        return AudioIdentity(
            exact=self.exact.get(content, exact_for(content)),
            tool_versions="ffmpeg 8.1",
            computed_at=1700,
            fingerprint=fingerprint,
        )


class FakeRegistry(FfmpegProcessRegistry):
    def __init__(self) -> None:
        self.killed: list[Hashable] = []

    def kill(self, job_id: Hashable) -> bool:
        self.killed.append(job_id)
        return True

    def close(self) -> None:
        pass


class _PresentFingerprinter:
    """A "tool present" marker; the fake compute never calls it."""

    name = "present"
    algorithm = "present"
    tool_version = "0"

    def fingerprint(
        self, path: Path, *, max_seconds: int = 120, options: ToolOptions = NO_OPTIONS
    ) -> RawFingerprint | FingerprintFailure:
        raise AssertionError("the fake compute never fingerprints")


FINGERPRINTER = _PresentFingerprinter()


class CheckerOptions(TypedDict, total=False):
    params: MatcherParams | None
    clock: Callable[[], float]
    idle_poll_s: float
    settings: Settings
    pool: WorkPool | None
    instance: int
    sources: Mapping[str, SourceLevel] | None
    turns: UserTurns | None
    matching_helper: MatchingHelper | None
    identity_worker_enabled: bool
    waiting_work: WaitingWork | None


class WorkerOptions(CheckerOptions, total=False):
    zip_handler: ZipHandler | None


def make_worker(
    db: Database,
    uploads_root: Path,
    *,
    probe: Callable[..., dict] | None = None,
    compute: Callable[..., AudioIdentity] | None = None,
    fingerprinter: Fingerprinter | None = None,
    boot_id: str = BOOT,
    tokens: CancelTokens | None = None,
    registry: FfmpegProcessRegistry | None = None,
    # Reason: tests pass stand-in sources and helpers the worker's declared types reject
    **kwargs,  # noqa: ANN003
) -> UploadValidationWorker:
    settings = config.settings.model_copy(update={"music_library_dir": uploads_root.parent})
    kwargs.setdefault("settings", settings)
    return UploadValidationWorker(
        db,
        uploads_root=uploads_root,
        boot_id=boot_id,
        tokens=tokens or CancelTokens(),
        registry=registry or FakeRegistry(),
        fingerprinter=fingerprinter,
        probe=probe or FakeProbe(),
        compute_identity=compute or FakeCompute(),
        **kwargs,
    )


class CheckPool(SourcePoolRig):
    """The checkers' pool: one ``upload_check`` level on ``check_queue_level``;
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
        super().__init__(
            db,
            source="upload_check",
            queue_level=lambda **kw: upload_check_level(db, **kw),
            make_worker=make_worker,
            hard_maximum=hard_maximum,
            budget=budget,
            boot_id=boot_id,
            query=query,
        )

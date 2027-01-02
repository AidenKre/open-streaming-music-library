"""Shared setup for the publish-step tests: a prepared commit and exact
library tracks, all plain SQL (never the code under test)."""

import json
import sqlite3
from collections.abc import Callable, Iterable
from pathlib import Path
from types import EllipsisType
from typing import TypedDict, Unpack

from app.database.database import Database
from app.services.audio_identity import AudioIdentity, identity_to_columns
from app.services.cover_art_manager import CoverArtManager
from app.services.upload_publish import SimulatedCrash, UploadPublisher
from tests.identity_worker_fixtures import add_track, sql
from tests.upload_commit_fixtures import (
    NO_ACKS,
    FakeArt,
    FakeCoverArt,
    accept,
    ready_item,
    reservations,
)
from tests.upload_validation_fixtures import (
    StageFields,
    detected,
    exact_for,
    new_uuid,
    stage_item,
)


def upload_rows(db: Database, commit: dict, purpose: str) -> list[dict]:
    return [
        r
        for r in reservations(db, commit["owner_id"])
        if r["purpose"] == purpose and r["subject_ref"] in (commit["op"], commit["item_uuid"])
    ]


def art_meta() -> dict:
    return {**detected(), "has_album_art": True}


FINAL_METADATA = '{"v":1,"title":"Airbag","artist":"Radiohead"}'


def frozen_acks(library_tracks: Iterable[str] = (), staged_items: Iterable[str] = ()) -> str:
    return json.dumps(
        {"library_tracks": sorted(library_tracks), "staged_items": sorted(staged_items)},
        separators=(",", ":"),
    )


class PreparedFields(StageFields, total=False):
    meta: dict | None
    identity_columns: dict | None
    filename: str


def prepared_commit(
    db: Database,
    music: Path,
    staged: dict | None = None,
    *,
    acks: str | dict[str, Iterable[str]] | None = None,
    identity: AudioIdentity | None = None,
    content: bytes = b"audio-A",
    state: str = "prepared",
    owner_id: int | None = None,
    **ready_kwargs: Unpack[PreparedFields],
) -> dict:
    """An accepted commit turned into a journal in ``state`` (default prepared)
    carrying the journaled identity (default: the exact hash of ``content``)."""
    if staged is None:
        staged = ready_item(
            db, music / ".uploads", content=content, owner_id=owner_id, **ready_kwargs
        )
    if isinstance(acks, dict):
        acks = frozen_acks(acks.get("library_tracks", ()), acks.get("staged_items", ()))
    commit = accept(db, staged, acks=acks or NO_ACKS)
    identity = identity or AudioIdentity(
        exact=exact_for(staged["source"].read_bytes()), tool_versions="ffmpeg 8.1", computed_at=1700
    )
    columns = identity_to_columns(identity)
    names = list(columns)
    final = str(music / "lib" / f"{commit['track']}.flac")
    sql(
        db,
        "UPDATE upload_commit_journal SET state = ?, final_path = ?, final_metadata = ?,"
        " digest_check = 'verified', lease_boot_id = NULL, "
        + ", ".join(f"{n} = ?" for n in names)
        + " WHERE owner_id = ? AND operation_uuid = ?",
        (state, final, FINAL_METADATA, *columns.values(), commit["owner_id"], commit["op"]),
    )
    return commit


def library_track(
    db: Database,
    music: Path,
    content: bytes = b"audio-A",
    *,
    owner_id: int | None = None,
    exact_state: str = "current",
    digest: str | EllipsisType | None = ...,
    identity: dict | None = None,
) -> str:
    """A library track whose exact identity follows ``content`` (override with
    ``digest``/``exact_state``; ``identity`` replaces columns wholesale)."""
    exact = exact_for(content)
    values = {
        "exact_state": exact_state,
        "exact_kind": exact.kind,
        "exact_digest": exact.digest if digest is ... else digest,
        "sample_rate_hz": exact.sample_rate_hz,
        "channels": exact.channels,
        "bits_per_sample": exact.bits_per_sample,
    }
    values.update(identity or {})
    path = music / "lib" / f"t-{new_uuid()}.flac"
    path.parent.mkdir(exist_ok=True)
    path.write_bytes(content)  # a track with no file is no copy of anything
    return add_track(db, path, owner_id=owner_id, identity=values)


def library_copy(
    db: Database,
    music: Path,
    content: bytes = b"audio-A",
    *,
    title: str = "Airbag",
    artist: str = "Radiohead",
    album: str = "OK Computer",
    owner_id: int | None = None,
) -> str:
    """A library track with ``content``'s audio and, by default, the tags ``detected`` gives."""
    track = library_track(db, music, content, owner_id=owner_id)
    sql(
        db,
        "UPDATE trackmetadata SET title = ?, artist = ?, album = ? WHERE uuid_id = ?",
        (title, artist, album, track),
    )
    return track


def import_item(
    db: Database,
    music: Path,
    track_uuid: str,
    *,
    owner_id: int | None = None,
    state: str = "imported",
    acks_for: tuple[str, ...] = (),
) -> dict:
    """Another upload item that published ``track_uuid`` (or, with another
    ``state``, one that did not); ``acks_for`` are item uuids its persisted
    acknowledgement rows list as staged_item subjects."""
    staged = stage_item(db, music / ".uploads", owner_id=owner_id, state="review_ready")
    if state == "imported":
        sql(
            db,
            "UPDATE upload_items SET state = 'imported', result_track_uuid = ?, result_revision = 1"
            " WHERE owner_id = ? AND item_uuid = ?",
            (track_uuid, staged["owner_id"], staged["item_uuid"]),
        )
    for subject in acks_for:
        sql(
            db,
            "INSERT INTO upload_item_acknowledgements (owner_id, item_uuid, "
            "subject_kind, subject_ref) VALUES (?, ?, 'staged_item', ?)",
            (staged["owner_id"], staged["item_uuid"], subject),
        )
    return staged


# ---- publisher construction and observation helpers ----


class FakeSignal:
    """``IdentityWakeup`` stand-in: counts notifies; ``probe`` runs at each one."""

    def __init__(self, probe: Callable[[], object] | None = None) -> None:
        self.notifies = 0
        self.probe = probe
        self.observed: list[object] = []

    def notify(self) -> None:
        self.notifies += 1
        if self.probe is not None:
            self.observed.append(self.probe())


class RecordingSeam:
    """A seam that records its points and raises SimulatedCrash at ``crash_at``."""

    def __init__(self, crash_at: str | None = None) -> None:
        self.points: list[str] = []
        self.crash_at = crash_at

    def __call__(self, name: str) -> None:
        self.points.append(name)
        if name == self.crash_at:
            raise SimulatedCrash(name)


class PublisherOptions(TypedDict, total=False):
    uploads_root: Path
    music_library_dir: Path
    cover_art: FakeCoverArt | CoverArtManager
    identity_signal: object
    fingerprinter_present: bool
    clock: Callable[[], float]
    extract_art: Callable[..., object]
    seam: Callable[[str], object] | None
    copy_floor_bytes: int | None


def make_publisher(
    db: Database,
    music: Path,
    # Reason: callers splat conditional dicts that a typed keyword set rejects
    **overrides,  # noqa: ANN003
) -> UploadPublisher:
    kwargs = {
        "uploads_root": music / ".uploads",
        "music_library_dir": music,
        "cover_art": FakeCoverArt(),
        "identity_signal": FakeSignal(),
        "fingerprinter_present": False,
        "clock": lambda: 1_700_000_100,
        "extract_art": FakeArt(None),
    }
    kwargs.update(overrides)
    return UploadPublisher(db, **kwargs)


def track_row(db: Database, track_uuid: str) -> dict | None:
    rows = sql(db, "SELECT * FROM tracks WHERE uuid_id = ?", (track_uuid,))
    return rows[0] if rows else None


def meta_row(db: Database, track_uuid: str) -> dict:
    [row] = sql(db, "SELECT * FROM trackmetadata WHERE uuid_id = ?", (track_uuid,))
    return row


def identity_of(db: Database, track_uuid: str) -> dict:
    [row] = sql(db, "SELECT * FROM track_audio_identity WHERE uuid_id = ?", (track_uuid,))
    return row


def item_state_via_new_connection(db: Database, commit: dict) -> str | None:
    """The item's state read on a fresh connection (what another reader sees)."""
    conn = sqlite3.connect(db.context.database_path)
    try:
        row = conn.execute(
            "SELECT state FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
            (commit["owner_id"], commit["item_uuid"]),
        ).fetchone()
        return row[0] if row else None
    finally:
        conn.close()

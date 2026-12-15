"""Bulk rows for the tests that need a user with many rows (sizes, plans, lock time)."""

import hashlib
import sqlite3
import uuid

from app.database.database import Database
from app.services.storage_ledger import UPLOAD_SOURCE


def fill_user(
    db: Database,
    *,
    owner_id: int,
    tracks: int = 0,
    items: int = 0,
    reservations: int = 0,
    size: int = 1_000_000,
    prints: bool = False,
) -> None:
    """Insert ``tracks`` tracks, ``items`` upload items and ``reservations`` ledger rows for
    ``owner_id`` in one transaction. Every size is known (``size`` bytes); ``prints`` also
    gives each track an audio identity row with a fingerprint. Rows of other owners are not
    touched, and a second call adds more rows."""
    run = uuid.uuid4().hex[:12]
    conn = sqlite3.connect(db.context.database_path)
    try:
        with conn:
            track_uuids = [f"fill-{run}-t{i}" for i in range(tracks)]
            conn.executemany(
                "INSERT INTO tracks (uuid_id, file_path, file_path_fold, file_folder_fold, "
                "file_size, owner_id) VALUES (?, ?, ?, ?, ?, ?)",
                [
                    (
                        track_uuid,
                        f"/generated/{owner_id}/{track_uuid}.flac",
                        f"/generated/{owner_id}/{track_uuid}.flac",
                        f"/generated/{owner_id}",
                        size,
                        owner_id,
                    )
                    for track_uuid in track_uuids
                ],
            )
            if prints and track_uuids:
                conn.executemany(
                    "INSERT INTO track_audio_identity (uuid_id, exact_state, exact_kind, "
                    "exact_digest, fp_state, fp_algorithm) "
                    "VALUES (?, 'current', 'pcm_sha256', ?, 'current', 'generated')",
                    [(u, f"{i:064x}") for i, u in enumerate(track_uuids)],
                )
                conn.executemany(
                    "INSERT INTO track_audio_fingerprint (uuid_id, backend, algorithm, "
                    "duration_s, item_count, data) VALUES (?, 'generated', "
                    "'generated', 180.0, 4, ?)",
                    [(u, bytes(16)) for u in track_uuids],
                )
            if items:
                batch_uuid = f"fill-{run}-b"
                conn.execute(
                    "INSERT INTO upload_batches (owner_id, batch_uuid, created_at, updated_at) "
                    "VALUES (?, ?, 0, 0)",
                    (owner_id, batch_uuid),
                )
                conn.executemany(
                    "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, kind, filename, "
                    "selection_index, expected_bytes, expected_sha256, state, created_at, "
                    "updated_at, progress_at) "
                    "VALUES (?, ?, ?, 'audio', ?, ?, ?, ?, 'allocated', 0, 0, 0)",
                    [
                        (
                            owner_id,
                            f"fill-{run}-i{i}",
                            batch_uuid,
                            f"file-{i}.flac",
                            i,
                            size,
                            f"{i:064x}",
                        )
                        for i in range(items)
                    ],
                )
            if reservations:
                conn.executemany(
                    "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, "
                    "lease_boot_id, created_at) VALUES (?, 'upload_receive', NULL, ?, NULL, 0)",
                    [(owner_id, size) for _ in range(reservations)],
                )
    finally:
        conn.close()


def upload_page_items(
    db: Database, *, owner_id: int, batch_uuid: str, items: list[dict[str, str | None]]
) -> list[str]:
    """Insert one batch and one upload item per entry of ``items`` in one transaction, as
    ``stage_item`` writes them but with no file behind ``source_path``: the rows the
    list route reads. Each entry gives ``state``, ``duplicate_report`` and
    ``conflict_track_uuids``. A source reservation is added per item. Returns the item
    uuids in order."""
    content = b"audio-A"
    digest = hashlib.sha256(content).hexdigest()
    item_uuids = [str(uuid.uuid4()) for _ in items]
    conn = sqlite3.connect(db.context.database_path)
    try:
        with conn:
            conn.execute(
                "INSERT OR IGNORE INTO upload_batches (owner_id, batch_uuid, "
                "created_at, updated_at) VALUES (?, ?, 100, 100)",
                (owner_id, batch_uuid),
            )
            conn.executemany(
                "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, "
                "filename, selection_index, expected_bytes, expected_sha256, received_bytes, "
                "received_sha256, source_path, state, lease_boot_id, created_at, progress_at, "
                "updated_at, duplicate_report, conflict_track_uuids) "
                "VALUES (?, ?, ?, 'a.flac', ?, ?, ?, ?, ?, ?, ?, NULL, 100, ?, 100, ?, ?)",
                [
                    (
                        owner_id,
                        item_uuid,
                        batch_uuid,
                        position,
                        len(content),
                        digest,
                        len(content),
                        digest,
                        f"/generated/{owner_id}/{item_uuid}/source",
                        entry["state"],
                        1000 + position,
                        entry["duplicate_report"],
                        entry["conflict_track_uuids"],
                    )
                    for position, (item_uuid, entry) in enumerate(
                        zip(item_uuids, items, strict=False)
                    )
                ],
            )
            conn.executemany(
                "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, "
                "bytes, lease_boot_id, created_at) VALUES (?, ?, ?, ?, NULL, 0)",
                [(owner_id, UPLOAD_SOURCE, item_uuid, len(content)) for item_uuid in item_uuids],
            )
    finally:
        conn.close()
    return item_uuids

"""The storage-usage tests: the shared builder of generated rows first."""

import sqlite3
from typing import Any

import pytest

from app.core.storage_purposes import (
    CONVERSION,
    IMPORT_UNPACK,
    UPLOAD_EXPAND,
    UPLOAD_RECEIVE,
    UPLOAD_SOURCE,
    UPLOAD_WORK,
    UPLOAD_WORK_RESERVE,
)
from app.database.core import OwnerUsage, StorageTotals
from tests.database_fixtures import OwnedTestDatabase
from tests.generated_rows import fill_user
from tests.owned_database import add_test_user
from tests.rows import must, set_storage_limit


def _counts(db: OwnedTestDatabase, owner_id: int) -> dict[str, Any]:
    conn = sqlite3.connect(db.context.database_path)
    try:
        tracks = conn.execute(
            "SELECT COUNT(*), COUNT(file_size), COALESCE(SUM(file_size), 0) "
            "FROM tracks WHERE owner_id = ?",
            (owner_id,),
        ).fetchone()
        items = conn.execute(
            "SELECT COUNT(*) FROM upload_items WHERE owner_id = ?", (owner_id,)
        ).fetchone()[0]
        reservations = conn.execute(
            "SELECT COUNT(*), COALESCE(SUM(bytes), 0) FROM storage_reservations WHERE owner_id = ?",
            (owner_id,),
        ).fetchone()
        prints = conn.execute(
            "SELECT COUNT(*) FROM track_audio_identity i JOIN tracks t ON t.uuid_id = i.uuid_id "
            "WHERE t.owner_id = ?",
            (owner_id,),
        ).fetchone()[0]
        return {
            "tracks": tracks[0],
            "tracks_with_size": tracks[1],
            "track_bytes": tracks[2],
            "items": items,
            "reservations": reservations[0],
            "reservation_bytes": reservations[1],
            "prints": prints,
        }
    finally:
        conn.close()


def test_fill_user_leaves_exactly_the_asked_rows_for_that_owner_and_none_for_another(
    db: OwnedTestDatabase,
) -> None:
    other = add_test_user(db, "other")
    fill_user(db, owner_id=other, tracks=1, items=1, reservations=1, size=7)
    before = _counts(db, other)

    fill_user(db, owner_id=db.owner_id, tracks=3, items=2, reservations=4, size=10)

    assert _counts(db, db.owner_id) == {
        "tracks": 3,
        "tracks_with_size": 3,
        "track_bytes": 30,
        "items": 2,
        "reservations": 4,
        "reservation_bytes": 40,
        "prints": 0,
    }
    assert _counts(db, other) == before


def test_fill_user_with_prints_gives_every_track_an_identity_row(db: OwnedTestDatabase) -> None:
    fill_user(db, owner_id=db.owner_id, tracks=2, prints=True)

    counts = _counts(db, db.owner_id)
    assert counts["tracks"] == 2
    assert counts["prints"] == 2
    assert counts["items"] == 0
    assert counts["reservations"] == 0


def test_fill_user_called_twice_adds_rows_without_colliding(db: OwnedTestDatabase) -> None:
    fill_user(db, owner_id=db.owner_id, tracks=2, items=2, reservations=1)
    fill_user(db, owner_id=db.owner_id, tracks=2, items=2, reservations=1)

    counts = _counts(db, db.owner_id)
    assert (counts["tracks"], counts["items"], counts["reservations"]) == (4, 4, 2)


# --- the two sums: what counts for the owner, and what is held off the free disk ---------

# One distinct power of two per purpose, so a sum names the purposes it holds.
_BYTES = {
    UPLOAD_RECEIVE: 1,
    UPLOAD_SOURCE: 2,
    UPLOAD_EXPAND: 4,
    UPLOAD_WORK_RESERVE: 8,
    UPLOAD_WORK: 16,
    CONVERSION: 32,
    IMPORT_UNPACK: 64,
}


def _reserve_every_purpose(db: OwnedTestDatabase, owner_id: int) -> None:
    conn = sqlite3.connect(db.context.database_path)
    try:
        with conn:
            conn.executemany(
                "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, "
                "lease_boot_id, created_at) VALUES (?, ?, NULL, ?, NULL, 0)",
                [(owner_id, purpose, nbytes) for purpose, nbytes in _BYTES.items()],
            )
    finally:
        conn.close()


def _totals(
    db: OwnedTestDatabase,
    owner_id: int,
    *,
    with_owner: bool = True,
    default_limit_bytes: int | None = None,
) -> StorageTotals:
    with db._connection() as conn:
        return db._storage_totals_in(
            conn, owner_id, with_owner=with_owner, default_limit_bytes=default_limit_bytes
        )


def test_the_owners_counted_sum_holds_received_source_and_expanded_bytes_only(
    db: OwnedTestDatabase,
) -> None:
    _reserve_every_purpose(db, db.owner_id)

    totals = _totals(db, db.owner_id, default_limit_bytes=10**9)

    assert must(totals.owner).counted == 1 + 2 + 4


def test_the_reserved_sum_leaves_out_the_purposes_whose_bytes_are_on_disk(
    db: OwnedTestDatabase,
) -> None:
    _reserve_every_purpose(db, db.owner_id)

    totals = _totals(db, db.owner_id)

    assert totals.reserved == sum(_BYTES.values()) - _BYTES[UPLOAD_SOURCE] - _BYTES[UPLOAD_WORK]


def test_the_counted_sum_is_the_owners_own_and_reserved_is_every_owners(
    db: OwnedTestDatabase,
) -> None:
    other = add_test_user(db, "other")
    _reserve_every_purpose(db, db.owner_id)
    _reserve_every_purpose(db, other)

    totals = _totals(db, db.owner_id, default_limit_bytes=10**9)

    assert must(totals.owner).counted == 7
    assert totals.reserved == 2 * (sum(_BYTES.values()) - 2 - 16)


def test_without_the_owner_no_library_sum_is_read_and_the_owner_is_unknown(
    db: OwnedTestDatabase,
) -> None:
    fill_user(db, owner_id=db.owner_id, tracks=2, reservations=1, size=5)

    totals = _totals(db, db.owner_id, with_owner=False)

    assert totals.owner is None
    assert totals.reserved == 5


def test_the_owners_usage_reads_known_sizes_and_counts_the_unknown_ones(
    db: OwnedTestDatabase,
) -> None:
    other = add_test_user(db, "other")
    fill_user(db, owner_id=db.owner_id, tracks=3, reservations=2, size=10)
    fill_user(db, owner_id=other, tracks=5, reservations=5, size=1000)
    conn = sqlite3.connect(db.context.database_path)
    try:
        with conn:
            conn.executemany(
                "INSERT INTO tracks (uuid_id, file_path, file_path_fold, file_folder_fold, "
                "file_size, owner_id) VALUES (?, ?, ?, ?, NULL, ?)",
                [
                    (f"unknown-{i}", f"/u/{i}.flac", f"/u/{i}.flac", "/u", db.owner_id)
                    for i in range(2)
                ],
            )
    finally:
        conn.close()

    usage = db.owner_usage(owner_id=db.owner_id, default_limit_bytes=500)

    assert usage == OwnerUsage(
        library_known=30,
        sizes_unknown=2,
        counted=20,
        limit_bytes=500,
        limit_kind=StorageLimitKind.DEFAULT,
    )


def test_a_user_without_tracks_or_reservations_reads_zero_known_and_no_unknown(
    db: OwnedTestDatabase,
) -> None:
    usage = db.owner_usage(owner_id=db.owner_id, default_limit_bytes=None)

    assert usage == OwnerUsage(
        library_known=0,
        sizes_unknown=0,
        counted=0,
        limit_bytes=None,
        limit_kind=StorageLimitKind.DEFAULT,
    )


def test_the_owner_usage_needs_an_owner(db: OwnedTestDatabase) -> None:
    with pytest.raises(TypeError):
        # Reason: the call leaves the owner out on purpose.
        db.owner_usage(default_limit_bytes=None)  # pyright: ignore[reportCallIssue]


# --- the user's own limit -------------------------------------------------------------------

from app.core.storage_limit import StorageLimitKind  # noqa: E402


def test_the_owners_usage_reads_the_users_own_limit(db: OwnedTestDatabase) -> None:
    other = add_test_user(db, "other")
    set_storage_limit(db, db.owner_id, 1234)
    set_storage_limit(db, other, "none")

    assert db.owner_usage(owner_id=db.owner_id, default_limit_bytes=99).limit_bytes == 1234
    assert db.owner_usage(owner_id=other, default_limit_bytes=99).limit_bytes is None


def test_the_limit_is_read_inside_the_totals_only_with_the_owner(db: OwnedTestDatabase) -> None:
    set_storage_limit(db, db.owner_id, 77)

    assert must(_totals(db, db.owner_id, default_limit_bytes=5).owner).limit_bytes == 77
    assert _totals(db, db.owner_id, with_owner=False).owner is None

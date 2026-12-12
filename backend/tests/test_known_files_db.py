"""The lookup of uploaded files the library already knows (``known_uploaded_files``):
which of a list of (sha256, length) pairs are in the caller's library, waiting, or
were refused for their own content; and the codes that count as such a refusal."""

import contextlib
import hashlib
import re
import sqlite3
import uuid
from collections.abc import Callable, Iterable
from pathlib import Path

import pytest

from app.core.upload_states import CONTENT_FAILURE_CODES
from app.database.core import DatabaseCore
from app.database.database import Database
from app.database.track_writes import AudioColumns, ConversionResult, ConversionUndo
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services.audio_identity import identity_from_columns
from tests.database_fixtures import plain_database
from tests.generated_rows import fill_user
from tests.owned_database import add_test_user
from tests.pending_deletion import mark_pending_deletion
from tests.rows import must
from tests.schema_fixtures import connect
from tests.sqlite_helpers import sql_rows, table_count
from tests.test_query_plans import _traced
from tests.track_paths import PATH_COLUMNS, PATH_MARKS, path_values
from tests.upload_commit_fixtures import journal
from tests.upload_publish_fixtures import prepared_commit

_UPLOAD_ERRORS = Path(__file__).resolve().parents[1] / "app" / "services" / "upload_errors.py"
OPUS_96 = AudioColumns("opus", 96.0, 48000, 2)


@pytest.fixture
def kdb(tmp_path: Path) -> Database:
    return plain_database(tmp_path)


SHA_A, SHA_B, SHA_C = "a" * 64, "b" * 64, "c" * 64


def _write(db: Database, statements: Iterable[tuple[str, tuple[object, ...]]]) -> None:
    with contextlib.closing(connect(db.context.database_path)) as conn, conn:
        for sql, values in statements:
            conn.execute(sql, values)


def _track(db: Database, owner_id: int) -> str:
    track_uuid = str(uuid.uuid4())
    _write(
        db,
        [
            (
                (
                    f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, owner_id) VALUES "
                    f"(?, {PATH_MARKS}, ?)"
                ),
                (track_uuid, *path_values(f"/m/{owner_id}/{track_uuid}.flac"), owner_id),
            )
        ],
    )
    return track_uuid


def _remember(db: Database, owner_id: int, sha: str, length: int, track_uuid: str) -> None:
    _write(
        db,
        [
            (
                "INSERT INTO uploaded_files (owner_id, sha256, byte_length, "
                "track_uuid, recorded_at) VALUES (?, ?, ?, ?, 1)",
                (owner_id, sha, length, track_uuid),
            )
        ],
    )


def _item(
    db: Database,
    owner_id: int,
    sha: str,
    length: int,
    state: str,
    *,
    created_at: int = 1,
    error_code: str | None = None,
    result_track_uuid: str | None = None,
    detected_metadata: str | None = None,
) -> str:
    item_uuid = str(uuid.uuid4())
    batch = f"batch-{owner_id}-{db.context.database_path.parent.name}"
    statements = [
        (
            "INSERT OR IGNORE INTO upload_batches (owner_id, batch_uuid, created_at, updated_at)"
            " VALUES (?, ?, 0, 0)",
            (owner_id, batch),
        ),
        (
            "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, kind, filename,"
            " selection_index, expected_bytes, expected_sha256, state, error_code, created_at,"
            " updated_at, progress_at, result_track_uuid, result_revision, duplicate_kind,"
            " detected_metadata)"
            " VALUES (?, ?, ?, 'audio', 'a.flac', 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (
                owner_id,
                item_uuid,
                batch,
                length,
                sha,
                state,
                error_code,
                created_at,
                created_at,
                created_at,
                result_track_uuid,
                1 if state == "imported" else None,
                "exact" if state == "duplicate" else None,
                detected_metadata,
            ),
        ),
    ]
    _write(db, statements)
    return item_uuid


def _lookup(db: Database, owner_id: int, *pairs: tuple[str, int]) -> list[dict]:
    return db.known_uploaded_files(list(pairs), owner_id=owner_id)


def _imported(
    db: Database,
    tmp_path: Path,
    owner: int,
    *,
    content: bytes = b"audio-A",
    acks: str | dict | None = None,
) -> str:
    """The real import of ``content``: its item ends imported (made at 100) and its file
    is remembered. Returns the new track's uuid."""
    music = tmp_path / "music"
    (music / ".uploads").mkdir(parents=True, exist_ok=True)
    commit = prepared_commit(db, music, state="moved", owner_id=owner, content=content, acks=acks)
    row = journal(db, commit)
    track = Track(
        uuid_id=row["reserved_track_uuid"],
        file_path=row["final_path"],
        metadata=TrackMetaData(title="Airbag", artist="Radiohead"),
        created_at=1_700_000_000,
        last_updated=1_700_000_000,
        audio_identity=identity_from_columns(row),
    )
    status, _ = db.publish_upload_commit(
        owner_id=owner,
        operation_uuid=commit["op"],
        track=track,
        stat=(len(content), 1, 1),
        fingerprinter_present=False,
        work_removed=True,
        now=1_700_000_100,
    )
    assert status == "imported"
    return row["reserved_track_uuid"]


def _pair(content: bytes = b"audio-A") -> tuple[str, int]:
    return hashlib.sha256(content).hexdigest(), len(content)


def _convert(db: Database, owner: int, track: str) -> int:
    job_id = db.insert_conversion_job(track, "opus", "ogg", 96, owner_id=owner)
    assert db.mark_conversion_job_running(job_id, owner_id=owner)
    result = ConversionResult(OPUS_96)
    db.complete_conversion_job(job_id, track, result=result, owner_id=owner, file_size=5)
    return job_id


def _track_with_metadata(db: Database, owner_id: int) -> str:
    track = _track(db, owner_id)
    _write(
        db,
        [
            (
                "INSERT INTO trackmetadata (track_id, uuid_id, codec, has_album_art) "
                "SELECT id, uuid_id, 'flac', 0 FROM tracks WHERE uuid_id = ?",
                (track,),
            )
        ],
    )
    return track


def _end_as_duplicate(db: Database, owner_id: int, item: str, track: str, now: int) -> None:
    _write(
        db,
        [
            (
                (
                    "UPDATE upload_items SET duplicate_report = '{}' WHERE owner_id = "
                    "? AND item_uuid = ?"
                ),
                (owner_id, item),
            )
        ],
    )
    with db._connection(commit=True, immediate=True) as conn:
        assert (
            db._end_item_as_duplicate_in(
                conn,
                owner_id=owner_id,
                item_uuid=item,
                from_states=("review_ready",),
                track_uuid=track,
                kind="exact",
                now=now,
            )
            is True
        )


@pytest.fixture
def owner(kdb: Database) -> int:
    return add_test_user(kdb, "sam")


def test_a_file_whose_track_is_in_the_library_answers_in_library_with_the_track(
    kdb: Database, owner: int
) -> None:
    track = _track(kdb, owner)
    _remember(kdb, owner, SHA_A, 10, track)

    assert _lookup(kdb, owner, (SHA_A, 10)) == [
        {"sha256": SHA_A, "byte_length": 10, "status": "in_library", "track_uuid": track}
    ]


def test_a_file_in_the_library_and_in_a_waiting_item_answers_in_library(
    kdb: Database, owner: int
) -> None:
    track = _track(kdb, owner)
    _remember(kdb, owner, SHA_A, 10, track)
    _item(kdb, owner, SHA_A, 10, "review_ready")

    (answer,) = _lookup(kdb, owner, (SHA_A, 10))

    assert answer["status"] == "in_library"
    assert answer["track_uuid"] == track


@pytest.mark.parametrize(
    "state", ["validating", "review_ready", "committing", "duplicate_conflict"]
)
def test_a_waiting_item_answers_waiting_with_its_uuid_and_state(
    kdb: Database, owner: int, state: str
) -> None:
    item = _item(kdb, owner, SHA_A, 10, state)

    assert _lookup(kdb, owner, (SHA_A, 10)) == [
        {"sha256": SHA_A, "byte_length": 10, "status": "waiting", "item_uuid": item, "state": state}
    ]


def test_a_waiting_item_wins_over_a_failed_one_even_when_the_failed_one_is_newer(
    kdb: Database, owner: int
) -> None:
    waiting = _item(kdb, owner, SHA_A, 10, "review_ready", created_at=1)
    _item(kdb, owner, SHA_A, 10, "failed", created_at=2, error_code="upload_invalid_audio")

    (answer,) = _lookup(kdb, owner, (SHA_A, 10))

    assert answer["status"] == "waiting"
    assert answer["item_uuid"] == waiting


def test_the_newest_waiting_item_answers(kdb: Database, owner: int) -> None:
    _item(kdb, owner, SHA_A, 10, "validating", created_at=1)
    newest = _item(kdb, owner, SHA_A, 10, "committing", created_at=3)
    _item(kdb, owner, SHA_A, 10, "review_ready", created_at=2)

    (answer,) = _lookup(kdb, owner, (SHA_A, 10))

    assert (answer["item_uuid"], answer["state"]) == (newest, "committing")


def test_the_length_must_match_as_well_as_the_digest(kdb: Database, owner: int) -> None:
    _item(kdb, owner, SHA_A, 10, "review_ready")
    track = _track(kdb, owner)
    _remember(kdb, owner, SHA_B, 10, track)

    assert _lookup(kdb, owner, (SHA_A, 11), (SHA_B, 11)) == []


@pytest.mark.parametrize("code", sorted(CONTENT_FAILURE_CODES))
def test_a_failed_item_with_a_content_code_answers_failed_before(
    kdb: Database, owner: int, code: str
) -> None:
    _item(kdb, owner, SHA_A, 10, "failed", error_code=code)

    assert _lookup(kdb, owner, (SHA_A, 10)) == [
        {"sha256": SHA_A, "byte_length": 10, "status": "failed_before", "error_code": code}
    ]


@pytest.mark.parametrize(
    "code",
    [
        "upload_archive_ratio_exceeded",
        "upload_archive_too_many_members",
        "storage_limit_exceeded",
        "upload_digest_mismatch",
        "upload_interrupted",
        "upload_invalid_audio",
    ],
)
def test_a_failed_item_with_a_code_outside_the_set_is_unknown(
    kdb: Database, owner: int, code: str
) -> None:
    _item(kdb, owner, SHA_A, 10, "failed", error_code=code)

    assert _lookup(kdb, owner, (SHA_A, 10)) == []


def test_an_expired_item_with_a_content_code_still_answers_failed_before(
    kdb: Database, owner: int
) -> None:
    _item(kdb, owner, SHA_A, 10, "expired", error_code="upload_unsupported_audio")

    assert _lookup(kdb, owner, (SHA_A, 10)) == [
        {
            "sha256": SHA_A,
            "byte_length": 10,
            "status": "failed_before",
            "error_code": "upload_unsupported_audio",
        }
    ]


def test_an_item_that_expired_in_review_after_passing_its_check_is_unknown(
    kdb: Database, owner: int
) -> None:
    _item(
        kdb,
        owner,
        SHA_A,
        10,
        "expired",
        error_code="upload_unsupported_audio",
        detected_metadata='{"v": 1}',
    )

    assert _lookup(kdb, owner, (SHA_A, 10)) == []


def test_an_expired_item_with_a_code_outside_the_set_is_unknown(kdb: Database, owner: int) -> None:
    _item(kdb, owner, SHA_A, 10, "expired", error_code="upload_validation_failed")

    assert _lookup(kdb, owner, (SHA_A, 10)) == []


def test_only_the_newest_item_decides_failed_before(kdb: Database, owner: int) -> None:
    _item(kdb, owner, SHA_A, 10, "failed", created_at=1, error_code="upload_unsupported_audio")
    _item(kdb, owner, SHA_A, 10, "failed", created_at=2, error_code="storage_limit_exceeded")
    _item(kdb, owner, SHA_B, 10, "failed", created_at=1, error_code="storage_limit_exceeded")
    _item(kdb, owner, SHA_B, 10, "failed", created_at=2, error_code="upload_unsupported_audio")

    assert _lookup(kdb, owner, (SHA_A, 10), (SHA_B, 10)) == [
        {
            "sha256": SHA_B,
            "byte_length": 10,
            "status": "failed_before",
            "error_code": "upload_unsupported_audio",
        }
    ]


def test_a_newer_item_that_is_still_being_sent_hides_an_older_refusal(
    kdb: Database, owner: int
) -> None:
    _item(kdb, owner, SHA_A, 10, "failed", created_at=1, error_code="upload_unsupported_audio")
    _item(kdb, owner, SHA_A, 10, "receiving", created_at=2)

    assert _lookup(kdb, owner, (SHA_A, 10)) == []


@pytest.mark.parametrize("state", ["allocated", "receiving"])
def test_an_item_still_allocated_or_receiving_is_unknown(
    kdb: Database, owner: int, state: str
) -> None:
    _item(kdb, owner, SHA_A, 10, state)

    assert _lookup(kdb, owner, (SHA_A, 10)) == []


def test_content_failure_codes_are_exactly_the_contracts_list() -> None:
    assert (
        frozenset(
            {
                "upload_unsupported_audio",
                "upload_archive_corrupt",
                "upload_archive_encrypted",
                "upload_archive_invalid",
                "upload_archive_nested",
                "upload_archive_unsafe_path",
                "upload_archive_unsafe_member",
                "upload_archive_unsupported",
                "upload_archive_unsupported_compression",
                "upload_archive_duplicate_names",
            }
        )
        == CONTENT_FAILURE_CODES
    )


def test_every_content_failure_code_is_a_code_the_server_defines() -> None:
    defined = set(re.findall(r'"([a-z_]+)"', _UPLOAD_ERRORS.read_text()))
    assert defined >= CONTENT_FAILURE_CODES


def test_the_ratio_and_member_count_codes_are_not_content_codes_because_settings_decide_them() -> (
    None
):
    assert "upload_archive_ratio_exceeded" not in CONTENT_FAILURE_CODES
    assert "upload_archive_too_many_members" not in CONTENT_FAILURE_CODES
    assert "storage_limit_exceeded" not in CONTENT_FAILURE_CODES


def test_another_users_digest_is_unknown_for_every_status(kdb: Database, owner: int) -> None:
    other = add_test_user(kdb, "alex")
    track = _track(kdb, other)
    _remember(kdb, other, SHA_A, 10, track)
    _item(kdb, other, SHA_B, 10, "review_ready")
    _item(kdb, other, SHA_C, 10, "failed", error_code="upload_unsupported_audio")

    assert _lookup(kdb, owner, (SHA_A, 10), (SHA_B, 10), (SHA_C, 10)) == []
    assert len(_lookup(kdb, other, (SHA_A, 10), (SHA_B, 10), (SHA_C, 10))) == 3


def test_a_deleted_tracks_row_is_gone_and_its_file_answers_unknown(
    kdb: Database, owner: int
) -> None:
    track = _track(kdb, owner)
    _remember(kdb, owner, SHA_A, 10, track)

    _write(kdb, [("DELETE FROM tracks WHERE uuid_id = ?", (track,))])

    assert table_count(kdb, "uploaded_files") == 0
    assert _lookup(kdb, owner, (SHA_A, 10)) == []


def test_a_track_pending_deletion_answers_unknown(kdb: Database, owner: int) -> None:
    track = _track(kdb, owner)
    _remember(kdb, owner, SHA_A, 10, track)
    mark_pending_deletion(kdb.context.database_path, track)

    assert _lookup(kdb, owner, (SHA_A, 10)) == []


def test_a_kept_second_copy_keeps_the_bytes_known_after_the_first_track_is_deleted(
    kdb: Database, owner: int
) -> None:
    first, second = _track(kdb, owner), _track(kdb, owner)
    _remember(kdb, owner, SHA_A, 10, first)
    _item(kdb, owner, SHA_A, 10, "imported", created_at=1, result_track_uuid=first)
    _item(kdb, owner, SHA_A, 10, "imported", created_at=2, result_track_uuid=second)
    other = add_test_user(kdb, "kim")
    other_track = _track(kdb, other)
    _item(kdb, other, SHA_B, 10, "imported", result_track_uuid=other_track)

    _write(kdb, [("DELETE FROM tracks WHERE uuid_id = ?", (first,))])

    assert table_count(kdb, "uploaded_files") == 0
    assert _lookup(kdb, owner, (SHA_A, 10)) == [
        {"sha256": SHA_A, "byte_length": 10, "status": "in_library", "track_uuid": second}
    ]
    assert _lookup(kdb, owner, (SHA_B, 10)) == []


def test_an_imported_item_whose_track_is_gone_or_pending_deletion_is_unknown(
    kdb: Database, owner: int
) -> None:
    gone, pending = _track(kdb, owner), _track(kdb, owner)
    _item(kdb, owner, SHA_A, 10, "imported", result_track_uuid=gone)
    _item(kdb, owner, SHA_B, 10, "duplicate", result_track_uuid=pending)
    _write(kdb, [("DELETE FROM tracks WHERE uuid_id = ?", (gone,))])
    mark_pending_deletion(kdb.context.database_path, pending)

    assert _lookup(kdb, owner, (SHA_A, 10), (SHA_B, 10)) == []


def test_a_pair_listed_twice_answers_once_and_unknown_pairs_are_left_out(
    kdb: Database, owner: int
) -> None:
    track = _track(kdb, owner)
    _remember(kdb, owner, SHA_A, 10, track)

    answers = _lookup(kdb, owner, (SHA_A, 10), (SHA_B, 10), (SHA_A, 10))

    assert [(a["sha256"], a["status"]) for a in answers] == [(SHA_A, "in_library")]


def test_an_empty_list_answers_an_empty_list(kdb: Database, owner: int) -> None:
    assert _lookup(kdb, owner) == []


def test_the_owner_is_required_by_keyword(kdb: Database) -> None:
    with pytest.raises(TypeError):
        # Reason: the test checks that omitting the owner raises.
        kdb.known_uploaded_files([(SHA_A, 10)])  # pyright: ignore[reportCallIssue]


# ── plans and equal work (500 digests against 5,000 tracks and items) ──


def _vm_steps_of_lookup(
    db: Database, owner_id: int, pairs: list[tuple[str, int]]
) -> tuple[int, list[dict]]:
    steps = [0]
    real_connect: Callable[..., sqlite3.Connection] = sqlite3.connect

    def counting_connect(*args: object, **kwargs: object) -> sqlite3.Connection:
        conn = real_connect(*args, **kwargs)

        def tick() -> int:
            steps[0] += 1
            return 0

        conn.set_progress_handler(tick, 10)
        return conn

    from unittest.mock import patch

    with patch("app.database.core.sqlite3.connect", side_effect=counting_connect):
        answers = db.known_uploaded_files(pairs, owner_id=owner_id)
    return steps[0], answers


# Reason: the test name alone is over the line limit
def test_500_digests_are_looked_up_through_the_indexes_and_cost_the_same_for_a_small_and_a_large_user(  # noqa: E501
    kdb: Database,
) -> None:
    small, large = add_test_user(kdb, "small"), add_test_user(kdb, "large")
    fill_user(kdb, owner_id=small, tracks=50, items=500)
    fill_user(kdb, owner_id=large, tracks=5_000, items=5_000)
    # Every list below is of digests that the generated items carry, plus the library side.
    pairs = [(f"{i:064x}", 1_000_000) for i in range(500)]
    track = _track(kdb, large)
    _remember(kdb, large, pairs[0][0], 1_000_000, track)

    statements, tracing = _traced(kdb)
    with tracing:
        kdb.known_uploaded_files(pairs, owner_id=large)
    reads = [s for s in statements if s.lstrip().upper().startswith("SELECT")]
    conn = sqlite3.connect(kdb.context.database_path)
    try:
        plans = "\n".join(
            row[3] for read in set(reads) for row in conn.execute("EXPLAIN QUERY PLAN " + read)
        )
    finally:
        conn.close()
    assert "idx_upload_items_digest" in plans
    assert "sqlite_autoindex_uploaded_files_1" in plans
    assert "SCAN upload_items" not in plans and "SCAN uploaded_files" not in plans
    assert "SCAN tracks" not in plans
    assert "idx_conversion_jobs_uuid" in plans
    assert "SCAN conversion_jobs" not in plans

    small_steps, small_answers = _vm_steps_of_lookup(kdb, small, pairs)
    large_steps, large_answers = _vm_steps_of_lookup(kdb, large, pairs)

    assert small_answers == [] and [a["status"] for a in large_answers] == ["in_library"]
    # 5,000 rows against 500: a scan would cost ten times more per digest.
    assert large_steps <= small_steps * 1.2 + 200, (small_steps, large_steps)


def _record(
    db: Database, owner_id: int, sha: str, length: int, track_uuid: str, now: int = 5
) -> None:
    with db._connection(commit=True, immediate=True) as conn:
        DatabaseCore._record_uploaded_file_in(
            conn, owner_id=owner_id, sha256=sha, byte_length=length, track_uuid=track_uuid, now=now
        )


def test_recording_the_same_bytes_twice_keeps_one_row(kdb: Database, owner: int) -> None:
    track = _track(kdb, owner)

    _record(kdb, owner, SHA_A, 10, track, now=5)
    _record(kdb, owner, SHA_A, 10, track, now=9)

    rows = sql_rows(
        kdb, "SELECT owner_id, sha256, byte_length, track_uuid, recorded_at FROM uploaded_files"
    )
    assert rows == [(owner, SHA_A, 10, track, 5)]


def test_a_file_imported_again_while_its_old_track_is_pending_deletion_is_known_as_the_new_track(
    kdb: Database,
    owner: int,
) -> None:
    old_track = _track(kdb, owner)
    _record(kdb, owner, SHA_A, 10, old_track, now=5)
    mark_pending_deletion(kdb.context.database_path, old_track)
    new_track = _track(kdb, owner)

    _record(kdb, owner, SHA_A, 10, new_track, now=9)
    assert _lookup(kdb, owner, (SHA_A, 10)) == [
        {"sha256": SHA_A, "byte_length": 10, "status": "in_library", "track_uuid": new_track}
    ]

    # The deletion job ends: the old track's row goes, and the file stays known.
    _write(kdb, [("DELETE FROM tracks WHERE uuid_id = ?", (old_track,))])
    assert _lookup(kdb, owner, (SHA_A, 10)) == [
        {"sha256": SHA_A, "byte_length": 10, "status": "in_library", "track_uuid": new_track}
    ]


def test_an_item_ended_as_duplicate_is_known_as_in_library_with_that_track(
    kdb: Database, owner: int
) -> None:
    track = _track(kdb, owner)
    item = _item(kdb, owner, SHA_B, 20, "review_ready")
    _write(
        kdb,
        [
            (
                (
                    "UPDATE upload_items SET duplicate_report = '{}' WHERE owner_id = "
                    "? AND item_uuid = ?"
                ),
                (owner, item),
            )
        ],
    )

    with kdb._connection(commit=True, immediate=True) as conn:
        assert (
            kdb._end_item_as_duplicate_in(
                conn,
                owner_id=owner,
                item_uuid=item,
                from_states=("review_ready",),
                track_uuid=track,
                kind="exact",
                now=7,
            )
            is True
        )

    assert _lookup(kdb, owner, (SHA_B, 20)) == [
        {"sha256": SHA_B, "byte_length": 20, "status": "in_library", "track_uuid": track}
    ]


def test_a_converted_tracks_original_file_is_no_longer_known_but_another_tracks_file_is(
    kdb: Database, owner: int
) -> None:
    converted, other = _track(kdb, owner), _track(kdb, owner)
    with contextlib.closing(connect(kdb.context.database_path)) as conn, conn:
        conn.execute(
            "INSERT INTO trackmetadata (track_id, uuid_id, codec, has_album_art) "
            "SELECT id, uuid_id, 'flac', 0 FROM tracks WHERE uuid_id = ?",
            (converted,),
        )
        DatabaseCore._record_uploaded_file_in(
            conn, owner_id=owner, sha256=SHA_A, byte_length=10, track_uuid=converted, now=1
        )
        DatabaseCore._record_uploaded_file_in(
            conn, owner_id=owner, sha256=SHA_B, byte_length=20, track_uuid=other, now=1
        )
    job_id = kdb.insert_conversion_job(converted, "opus", "ogg", 96, owner_id=owner)
    assert kdb.mark_conversion_job_running(job_id, owner_id=owner)

    kdb.complete_conversion_job(
        job_id, converted, result=ConversionResult(OPUS_96), owner_id=owner, file_size=5
    )

    assert _lookup(kdb, owner, (SHA_A, 10), (SHA_B, 20)) == [
        {"sha256": SHA_B, "byte_length": 20, "status": "in_library", "track_uuid": other}
    ]


# ── a conversion replaces the bytes an imported or skipped item names ──


def test_an_imported_files_track_converted_afterwards_is_not_known(
    kdb: Database, owner: int, tmp_path: Path
) -> None:
    track = _imported(kdb, tmp_path, owner)
    _convert(kdb, owner, track)

    sha, length = _pair()
    assert sql_rows(kdb, "SELECT track_uuid FROM uploaded_files WHERE sha256 = ?", (sha,)) == []
    assert _lookup(kdb, owner, (sha, length)) == []


def test_the_other_kept_copy_stays_known_when_the_remembered_track_is_converted(
    kdb: Database,
    owner: int,
    tmp_path: Path,
) -> None:
    sha, length = _pair()
    t1 = _imported(kdb, tmp_path, owner)
    t2 = _track(kdb, owner)
    _item(kdb, owner, sha, length, "imported", created_at=50, result_track_uuid=t2)

    _convert(kdb, owner, t1)

    assert _lookup(kdb, owner, (sha, length)) == [
        {"sha256": sha, "byte_length": length, "status": "in_library", "track_uuid": t2}
    ]


def test_the_original_imported_again_after_a_conversion_is_sent_once_that_new_track_goes(
    kdb: Database,
    owner: int,
    tmp_path: Path,
) -> None:
    sha, length = _pair()
    t1 = _imported(kdb, tmp_path, owner)
    _convert(kdb, owner, t1)
    t2 = _imported(kdb, tmp_path, owner, acks={"library_tracks": [t1]})

    assert _lookup(kdb, owner, (sha, length)) == [
        {"sha256": sha, "byte_length": length, "status": "in_library", "track_uuid": t2}
    ]

    mark_pending_deletion(kdb.context.database_path, t2)
    assert _lookup(kdb, owner, (sha, length)) == []


def test_a_skipped_file_whose_track_is_converted_afterwards_is_not_known(
    kdb: Database, owner: int
) -> None:
    track = _track_with_metadata(kdb, owner)
    item = _item(kdb, owner, SHA_B, 20, "review_ready", created_at=100)
    _end_as_duplicate(kdb, owner, item, track, now=101)

    # The job finishes at the database's own clock, long after the item was made.
    _convert(kdb, owner, track)

    assert _lookup(kdb, owner, (SHA_B, 20)) == []


def test_a_file_skipped_as_a_copy_of_an_already_converted_track_stays_known(
    kdb: Database, owner: int
) -> None:
    converted = _track_with_metadata(kdb, owner)
    job = _convert(kdb, owner, converted)
    _write(kdb, [("UPDATE conversion_jobs SET updated_at = 50 WHERE id = ?", (job,))])
    holder = _track(kdb, owner)
    _remember(kdb, owner, SHA_B, 20, holder)
    item = _item(kdb, owner, SHA_B, 20, "review_ready", created_at=100)
    _end_as_duplicate(kdb, owner, item, converted, now=101)
    _write(kdb, [("DELETE FROM tracks WHERE uuid_id = ?", (holder,))])

    assert _lookup(kdb, owner, (SHA_B, 20)) == [
        {"sha256": SHA_B, "byte_length": 20, "status": "in_library", "track_uuid": converted}
    ]

    # A conversion finished in the same second as the item counts as after it.
    _write(kdb, [("UPDATE conversion_jobs SET updated_at = 100 WHERE id = ?", (job,))])
    assert _lookup(kdb, owner, (SHA_B, 20)) == []


def test_an_undone_conversion_leaves_the_original_known(
    kdb: Database, owner: int, tmp_path: Path
) -> None:
    sha, length = _pair()
    track = _imported(kdb, tmp_path, owner)
    job = kdb.insert_conversion_job(track, "opus", "ogg", 96, owner_id=owner)
    assert kdb.mark_conversion_job_running(job, owner_id=owner)
    _, journal_id = kdb.complete_conversion_job(
        job,
        track,
        result=ConversionResult(OPUS_96, inplace_journal=("/m/old.flac", "/m/tmp.flac")),
        owner_id=owner,
        file_size=5,
    )

    assert (
        kdb.undo_inplace_conversion(
            job,
            track,
            undo=ConversionUndo(must(journal_id), "undone", AudioColumns("flac", None, 44100, 2)),
            owner_id=owner,
            file_size=7,
        )
        is not None
    )

    assert table_count(kdb, "uploaded_files") == 0
    assert _lookup(kdb, owner, (sha, length)) == [
        {"sha256": sha, "byte_length": length, "status": "in_library", "track_uuid": track}
    ]


def test_another_users_conversion_does_not_change_the_answer(
    kdb: Database, owner: int, tmp_path: Path
) -> None:
    sha, length = _pair()
    converted = _imported(kdb, tmp_path, owner)
    _convert(kdb, owner, converted)
    other = add_test_user(kdb, "kim")
    other_track = _track(kdb, other)
    _item(kdb, other, sha, length, "imported", result_track_uuid=other_track)

    assert _lookup(kdb, other, (sha, length)) == [
        {"sha256": sha, "byte_length": length, "status": "in_library", "track_uuid": other_track}
    ]
    assert _lookup(kdb, owner, (sha, length)) == []

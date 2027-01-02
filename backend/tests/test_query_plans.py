"""The cost of a few hot statements does not grow with the library.

Production opens connections without ``ANALYZE`` data, so the planner's choice
here is the one a real server makes.

The expected plan lines are SQLite's own wording; they pass with SQLite 3.51.0
(Python 3.12.9's ``sqlite3.sqlite_version`` on the machine they were last
checked on). Another SQLite version may word the same plan differently (``SCAN TABLE``
instead of ``SCAN`` before 3.36, for example). When a test here fails on another
version, take the statement's ``EXPLAIN QUERY PLAN`` there, check that it still
reads through the same index with no full scan and no sort the test forbids, and
only then change the expected text.
"""

import re
import sqlite3
from collections.abc import Callable, Iterable, Sequence
from contextlib import AbstractContextManager
from pathlib import Path
from unittest.mock import patch

from app.core.publish_facts import FoundOnDisk
from app.database import ANY_OWNER
from app.database.changes import TrackChange
from app.database.database import Database
from tests.database_fixtures import OwnedTestDatabase
from tests.generated_rows import fill_user
from tests.owned_database import add_test_user
from tests.rows import must
from tests.sqlite_helpers import count_steps, sql_exec, sql_rows, trace_connections
from tests.track_paths import PATH_COLUMNS, PATH_MARKS, path_values

_real_connect: Callable[..., sqlite3.Connection] = sqlite3.connect

type _Item = tuple[str, int, str]
type _DeletionJob = tuple[str, int, list[_Item]]


def _seed_revisions(
    db: OwnedTestDatabase,
    owner_id: int,
    *,
    tracks: Iterable[int] = (),
    tombstones: Iterable[int] = (),
) -> None:
    """Insert catalog and tombstone rows with the given revisions straight into
    the tables, in one transaction (thousands of rows stay fast)."""
    conn = _real_connect(db.context.database_path)
    try:
        with conn:
            conn.executemany(
                f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, change_revision, owner_id)"
                f" VALUES (?, {PATH_MARKS}, ?, ?)",
                [
                    (f"t-{owner_id}-{r}", *path_values(f"/m/{owner_id}/{r}.flac"), r, owner_id)
                    for r in tracks
                ],
            )
            conn.execute(
                "INSERT INTO trackmetadata (track_id, uuid_id, has_album_art, cover_art_unusable)"
                " SELECT rowid, uuid_id, 0, 0 FROM tracks WHERE owner_id = ?",
                (owner_id,),
            )
            conn.executemany(
                "INSERT INTO track_tombstones (uuid_id, deleted_at, revision, owner_id) "
                "VALUES (?, 0, ?, ?)",
                [(f"d-{owner_id}-{r}", r, owner_id) for r in tombstones],
            )
    finally:
        conn.close()


def _steps_of_get_changes(
    db: OwnedTestDatabase, owner_id: int, after_revision: int
) -> tuple[int, list[TrackChange], int]:
    steps, (changes, latest, _) = count_steps(
        lambda: db.get_changes(after_revision=after_revision, limit=100, owner_id=owner_id)
    )
    return steps, changes, latest


def test_an_up_to_date_changes_page_costs_the_same_for_a_small_and_a_large_library(
    db: OwnedTestDatabase,
) -> None:
    small = add_test_user(db, "small")
    large = add_test_user(db, "large")
    _seed_revisions(db, small, tracks=range(1, 11), tombstones=range(11, 13))
    _seed_revisions(db, large, tracks=range(100, 600), tombstones=range(600, 700))

    small_steps, small_changes, small_latest = _steps_of_get_changes(db, small, 12)
    large_steps, large_changes, large_latest = _steps_of_get_changes(db, large, 699)

    assert (small_changes, small_latest) == ([], 12)
    assert (large_changes, large_latest) == ([], 699)
    # 600 rows against 12: a per-row read would cost hundreds of steps more.
    assert large_steps <= small_steps + 50, (small_steps, large_steps)


def test_the_latest_revision_is_the_owners_highest_across_tracks_and_tombstones(
    db: OwnedTestDatabase,
) -> None:
    newest_is_a_tombstone = add_test_user(db, "tomb")
    newest_is_a_track = add_test_user(db, "track")
    only_tombstones = add_test_user(db, "gone")
    only_tracks = add_test_user(db, "live")
    empty = add_test_user(db, "empty")
    _seed_revisions(db, newest_is_a_tombstone, tracks=(3, 7), tombstones=(9, 4))
    _seed_revisions(db, newest_is_a_track, tracks=(5, 20), tombstones=(6,))
    _seed_revisions(db, only_tombstones, tombstones=(11, 2))
    _seed_revisions(db, only_tracks, tracks=(1, 8))
    _seed_revisions(db, db.owner_id, tracks=(30,), tombstones=(31,))  # someone else's higher rows

    expected = {
        newest_is_a_tombstone: 9,
        newest_is_a_track: 20,
        only_tombstones: 11,
        only_tracks: 8,
        empty: 0,
        db.owner_id: 31,
    }
    conn = _real_connect(db.context.database_path)
    try:
        for owner, latest in expected.items():
            _, _, got = _steps_of_get_changes(db, owner, 0)
            assert got == latest, owner
            # A plain UNION ALL over both tables gives the same answer.
            (before,) = conn.execute(
                "SELECT COALESCE(MAX(revision), 0) FROM ("
                "SELECT change_revision AS revision FROM tracks WHERE owner_id = ? UNION ALL "
                "SELECT revision FROM track_tombstones WHERE owner_id = ?)",
                (owner, owner),
            ).fetchone()
            assert before == latest, owner
    finally:
        conn.close()


# ── an archive's children are found through the whole parent index ──


def _traced(db: Database) -> tuple[list[str], AbstractContextManager[object]]:
    """Patch ``sqlite3.connect`` so every statement the database runs is recorded
    (with its values bound in, ready for EXPLAIN QUERY PLAN)."""
    statements: list[str] = []
    tracing_connect = trace_connections(_real_connect, statements)
    return statements, patch("app.database.core.sqlite3.connect", side_effect=tracing_connect)


def _seed_archives(
    db: OwnedTestDatabase,
    owner_id: int,
    archives: list[tuple[str, str, Sequence[str]]],
) -> None:
    """``archives``: (batch, parent, children) triples, all planted over one connection in
    one transaction (a few thousand archives stay fast)."""
    archives = list(archives)
    conn = _real_connect(db.context.database_path)
    try:
        with conn:
            conn.executemany(
                "INSERT OR IGNORE INTO upload_batches (owner_id, batch_uuid, "
                "created_at, updated_at) VALUES (?, ?, 0, 0)",
                [(owner_id, batch) for batch, _, _ in archives],
            )
            conn.executemany(
                "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, "
                "filename, selection_index, expected_bytes, expected_sha256, state, "
                "lease_boot_id, created_at, updated_at, progress_at) VALUES (?, ?, ?, 'a.zip', 0, "
                "10, ?, 'validating', 'boot', 0, 0, 0)",
                [(owner_id, parent, batch, "0" * 64) for batch, parent, _ in archives],
            )
            conn.executemany(
                "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, "
                "parent_item_uuid, filename, selection_index, member_order_key, state, "
                "created_at, updated_at, progress_at) VALUES (?, ?, ?, ?, ?, 0, ?, "
                "'validating', 0, 0, 0)",
                [
                    (owner_id, child, batch, parent, f"{child}.flac", f"{child}.flac")
                    for batch, parent, children in archives
                    for child in children
                ],
            )
    finally:
        conn.close()


def _seed_archive(
    db: OwnedTestDatabase,
    owner_id: int,
    batch: str,
    parent: str,
    *,
    children: Sequence[str] = (),
) -> None:
    _seed_archives(db, owner_id, [(batch, parent, children)])


def test_every_lookup_of_an_archives_children_seeks_within_the_parents_batch(
    db: OwnedTestDatabase,
) -> None:
    import uuid

    def u() -> str:
        return str(uuid.uuid4())

    owner, batch = db.owner_id, u()
    manifest, listed, cancelled, failed = u(), u(), u(), u()
    _seed_archive(db, owner, batch, manifest)
    _seed_archive(db, owner, batch, listed, children=(u(), u()))
    _seed_archive(db, owner, batch, cancelled, children=(u(),))
    _seed_archive(db, owner, batch, failed, children=(u(),))

    statements, tracing = _traced(db)
    with tracing:
        made = must(
            db.ensure_upload_manifest(
                owner_id=owner,
                item_uuid=manifest,
                boot_id="boot",
                review_version=0,
                members=[("a.flac", 1), ("b.flac", 2)],
                skipped=0,
                now=1,
            )
        )
        again = db.ensure_upload_manifest(
            owner_id=owner,
            item_uuid=manifest,
            boot_id="boot",
            review_version=0,
            members=[],
            skipped=0,
            now=1,
        )
        children = db.list_upload_children(owner_id=owner, item_uuid=listed)
        changed, _, cancelled_children = db.cancel_upload_item(
            cancelled, owner_id=owner, from_states=("validating",), now=1
        )
        removed = must(
            db.fail_upload_validation(
                owner_id=owner,
                item_uuid=failed,
                boot_id="boot",
                review_version=0,
                error_code="upload_archive_invalid",
                error_message="x",
                error_retryable=False,
                now=1,
            )
        )

    # The answers themselves (unchanged by the index use).
    assert [c["member_order_key"] for c in made] == ["a.flac", "b.flac"] and again == made
    assert len(children) == 2 and {c["batch_uuid"] for c in children} == {batch}
    assert changed and len(cancelled_children) == 1
    assert len(removed) == 1 and removed[0]["batch_uuid"] == batch

    lookups = [s for s in statements if "parent_item_uuid = '" in s]
    shapes = {re.sub(r"'[^']*'", "?", s) for s in lookups}
    assert len(shapes) == 6, sorted(shapes)  # 2 manifest, 1 list, 1 cancel, 2 fail
    conn = _real_connect(db.context.database_path)
    try:
        for statement in lookups:
            plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + statement)]
            # Every lookup, the cancel walk included, seeks the parent index: a
            # batch of a bulk upload is never walked to find one archive's children.
            expected = (
                "idx_upload_items_parent (owner_id=? AND batch_uuid=? AND parent_item_uuid=?)"
            )
            assert any(expected in step for step in plan if "upload_items" in step), (
                statement,
                plan,
            )
    finally:
        conn.close()


def test_a_batchs_count_of_items_by_state_is_answered_from_the_index_alone(
    db: OwnedTestDatabase,
) -> None:
    import uuid

    owner = db.owner_id
    for size in (3, 5000):
        batch, parent = str(uuid.uuid4()), str(uuid.uuid4())
        _seed_archive(db, owner, batch, parent, children=[str(uuid.uuid4()) for _ in range(size)])

        statements, tracing = _traced(db)
        with tracing:
            answered = must(db.get_upload_batch(batch, owner_id=owner))

        assert answered["state_counts"] == {"validating": size + 1}
        [count] = [s for s in statements if "GROUP BY batch_uuid, state" in s]
        conn = _real_connect(db.context.database_path)
        try:
            plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + count)]
        finally:
            conn.close()
        assert any("USING COVERING INDEX idx_upload_items_parent" in step for step in plan), plan
        assert not any("SCAN upload_items" in step and "COVERING" not in step for step in plan), (
            plan
        )


def test_the_count_of_items_by_state_for_several_batches_is_answered_from_the_index_alone(
    db: OwnedTestDatabase,
) -> None:
    import uuid

    owner = db.owner_id
    batches = [str(uuid.uuid4()) for _ in range(3)]
    for batch in batches:
        _seed_archive(
            db, owner, batch, str(uuid.uuid4()), children=[str(uuid.uuid4()) for _ in range(4)]
        )

    statements, tracing = _traced(db)
    with tracing:
        answered = db.list_upload_batches(owner_id=owner, after=None, limit=10)

    assert [b["state_counts"] for b in answered] == [{"validating": 5}] * 3
    [count] = [s for s in statements if "GROUP BY batch_uuid, state" in s]
    conn = _real_connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + count)]
    finally:
        conn.close()
    assert any("USING COVERING INDEX idx_upload_items_parent" in step for step in plan), plan
    assert not any("SCAN upload_items" in step and "COVERING" not in step for step in plan), plan


def test_the_count_of_items_held_with_import_failed_reads_only_the_items_to_review(
    db: OwnedTestDatabase,
) -> None:
    import uuid

    owner = db.owner_id
    batches = [str(uuid.uuid4()) for _ in range(2)]
    for batch in batches:
        _seed_archive(
            db, owner, batch, str(uuid.uuid4()), children=[str(uuid.uuid4()) for _ in range(4)]
        )
    conn = _real_connect(db.context.database_path)
    try:
        with conn:
            conn.execute(
                "UPDATE upload_items SET state = 'review_ready', hold_reason = 'import_failed',"
                " error_retryable = 1 WHERE owner_id = ? AND parent_item_uuid IS NOT NULL",
                (owner,),
            )
    finally:
        conn.close()

    statements, tracing = _traced(db)
    with tracing:
        answered = db.list_upload_batches(owner_id=owner, after=None, limit=10)

    assert [b["failed_imports"] for b in answered] == [4, 4]
    [count] = [s for s in statements if "hold_reason = 'import_failed'" in s]
    conn = _real_connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + count)]
    finally:
        conn.close()
    assert any("USING INDEX idx_upload_items_parent" in step for step in plan), plan
    assert not any("SCAN upload_items" in step for step in plan), plan


# ── The batch prune seeks the ledger by purpose; the janitor's expiry read seeks its progress ──


def test_the_prune_seeks_each_items_reservations_with_owner_purpose_and_subject_bound(
    db: OwnedTestDatabase,
) -> None:
    import uuid

    owner, batch = db.owner_id, str(uuid.uuid4())
    _seed_archive(
        db, owner, batch, str(uuid.uuid4()), children=[str(uuid.uuid4()) for _ in range(3)]
    )

    statements, tracing = _traced(db)
    with tracing:
        db.prune_upload_batch(owner_id=owner, batch_uuid=batch, updated_before=1, dry_run=True)

    [kept] = [s for s in statements if "storage_reservations r" in s]
    conn = _real_connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + kept)]
    finally:
        conn.close()
    ledger = [step for step in plan if "idx_storage_reservations_owner" in step]
    assert ledger, plan
    assert all("(owner_id=? AND purpose=? AND subject_ref=?)" in step for step in ledger), plan
    assert not any("SCAN r" in step for step in plan), plan


def test_the_janitors_expiry_read_seeks_the_state_index_on_state_and_progress(
    db: OwnedTestDatabase,
) -> None:
    import uuid

    owner = db.owner_id
    _seed_archive(db, owner, str(uuid.uuid4()), str(uuid.uuid4()), children=[str(uuid.uuid4())])

    statements, tracing = _traced(db)
    with tracing:
        db.list_expirable_upload_items(progress_before=1)

    [read] = [s for s in statements if "progress_at <=" in s]
    conn = _real_connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + read)]
    finally:
        conn.close()
    assert any("idx_upload_items_state (state=? AND progress_at<?)" in step for step in plan), plan
    assert not any("SCAN upload_items" in step for step in plan), plan


def _staged_ended_read_plan(db: OwnedTestDatabase, ended: int) -> list[str]:
    import uuid

    owner = db.owner_id
    _seed_archives(db, owner, [(str(uuid.uuid4()), str(uuid.uuid4()), ()) for _ in range(ended)])
    conn = _real_connect(db.context.database_path)
    try:
        conn.execute(
            "UPDATE upload_items SET state = 'imported', result_track_uuid = 't',"
            " result_revision = 1, lease_boot_id = NULL, source_path = NULL"
        )
        conn.commit()
        conn.execute("ANALYZE")
        conn.commit()
    finally:
        conn.close()

    statements, tracing = _traced(db)
    with tracing:
        assert db.list_staged_ended_upload_items() == []

    [read] = [s for s in statements if "part_path IS NOT NULL" in s]
    conn = _real_connect(db.context.database_path)
    try:
        return [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + read)]
    finally:
        conn.close()


def test_the_janitors_stage_read_seeks_the_state_index_the_same_way_in_a_small_and_a_large_table(
    db: OwnedTestDatabase,
) -> None:
    small = _staged_ended_read_plan(db, 2)
    large = _staged_ended_read_plan(db, 2000)

    assert any("idx_upload_items_ended_staged" in step for step in small), small
    assert not any("SCAN upload_items" in step and "USING INDEX" not in step for step in small), (
        small
    )
    assert small == large


# ── The deletion worker's idle poll reads only the pending items ──


def _seed_deletion_jobs(db: OwnedTestDatabase, owner_id: int, jobs: list[_DeletionJob]) -> None:
    """``jobs``: (operation, created_at, items) triples, all planted over one connection in
    one transaction; ``items``: (uuid_id, position, status) rows of one job."""
    jobs = list(jobs)
    conn = _real_connect(db.context.database_path)
    try:
        with conn:
            conn.executemany(
                "INSERT INTO operation_receipts (owner_id, operation_uuid, kind, request_hash,"
                " created_at, result) VALUES (?, ?, 'track_deletion', ?, ?, ?)",
                [
                    (owner_id, operation, "a" * 64, created_at, operation)
                    for operation, created_at, _ in jobs
                ],
            )
            conn.executemany(
                "INSERT INTO deletion_jobs (owner_id, operation_uuid, created_at, status)"
                " VALUES (?, ?, ?, 'accepted')",
                [(owner_id, operation, created_at) for operation, created_at, _ in jobs],
            )
            conn.executemany(
                "INSERT INTO deletion_job_items (owner_id, operation_uuid, uuid_id, position,"
                " base_revision, status, tombstone_revision) VALUES (?, ?, ?, ?, 1, ?, ?)",
                [
                    (
                        owner_id,
                        operation,
                        uuid_id,
                        position,
                        status,
                        None if status == "pending" else 1,
                    )
                    for operation, _, items in jobs
                    for uuid_id, position, status in items
                ],
            )
    finally:
        conn.close()


def _seed_deletion_job(
    db: OwnedTestDatabase, owner_id: int, operation: str, created_at: int, items: list[_Item]
) -> None:
    _seed_deletion_jobs(db, owner_id, [(operation, created_at, items)])


def test_claiming_the_next_deletion_item_reads_only_pending_items(db: OwnedTestDatabase) -> None:
    owner = db.owner_id
    _seed_deletion_job(db, owner, "op-old", 1, [(f"done-{n}", n, "deleted") for n in range(300)])
    _seed_deletion_job(
        db,
        owner,
        "op-new",
        2,
        [("second", 1, "pending"), ("first", 0, "pending"), ("gone", 2, "deleted")],
    )

    statements, tracing = _traced(db)
    with tracing:
        claimed = must(db.claim_next_deletion_item(boot_id="boot"))

    assert (claimed["operation_uuid"], claimed["uuid_id"]) == ("op-new", "first")
    [poll] = [s for s in statements if "FROM deletion_job_items i" in s]
    conn = _real_connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + poll)]
    finally:
        conn.close()
    assert (
        "SEARCH i USING INDEX idx_deletion_job_items_pending (owner_id=? AND operation_uuid=?)"
    ) in plan, plan


def test_looking_for_a_waiting_deletion_reads_only_unfinished_jobs(db: OwnedTestDatabase) -> None:
    owner = db.owner_id
    _seed_revisions(db, owner, tracks=[1])
    _seed_deletion_job(db, owner, "op-old", 1, [(f"done-{n}", n, "deleted") for n in range(300)])
    sql_exec(db, "UPDATE deletion_jobs SET status = 'completed'")
    _seed_deletion_job(db, owner, "op-new", 2, [("other", 0, "pending")])

    statements, tracing = _traced(db)
    with tracing:
        db.get_deletion_preview_facts([f"t-{owner}-1"], owner_id=owner)

    [look] = [s for s in statements if "FROM deletion_jobs j" in s]
    conn = _real_connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + look)]
    finally:
        conn.close()
    assert [line.split(" USING ")[0] for line in plan] == ["SEARCH j", "SEARCH i"], plan
    assert "idx_deletion_jobs_unfinished (owner_id=?)" in plan[0], plan
    assert "(owner_id=? AND operation_uuid=? AND uuid_id=?)" in plan[1], plan


# ── "is this path taken" is one probe of the unique index ──


def _seed_album(db: OwnedTestDatabase, owner_id: int, folder: str, count: int) -> None:
    """``count`` tracks of one owner directly in ``folder``, straight into the table."""
    conn = _real_connect(db.context.database_path)
    try:
        with conn:
            conn.executemany(
                f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, owner_id) VALUES "
                f"(?, {PATH_MARKS}, ?)",
                [
                    (f"{folder}/{n}", *path_values(f"{folder}/{n:05d} Song.flac"), owner_id)
                    for n in range(count)
                ],
            )
    finally:
        conn.close()


def _path_questions(
    db: OwnedTestDatabase, sam: int, alex: int
) -> list[tuple[Callable[[], bool], bool]]:
    """Every shape of the question the product asks, with its answer."""
    taken, free = "/m/sam/Art/Album/00003 Song.flac", "/m/sam/Art/Album/New Upload.flac"
    return [
        (lambda: db.track_path_in_use(free, owner_id=ANY_OWNER), False),
        (lambda: db.track_path_in_use(taken, owner_id=ANY_OWNER), True),
        (lambda: db.track_path_in_use(taken.upper(), owner_id=ANY_OWNER), True),
        (lambda: db.track_path_in_use(taken, owner_id=sam), True),
        (lambda: db.track_path_in_use(taken, owner_id=alex), False),
        (
            lambda: db.track_path_in_use(
                taken, owner_id=ANY_OWNER, exclude_uuid="/m/sam/Art/Album/3"
            ),
            False,
        ),
        (
            lambda: db.track_path_in_use(taken, owner_id=sam, exclude_uuid="/m/sam/Art/Album/4"),
            True,
        ),
    ]


def test_asking_whether_a_path_is_taken_costs_the_same_in_a_small_and_a_large_library(
    db: OwnedTestDatabase,
) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    _seed_album(db, sam, "/m/sam/Art/Album", 12)
    small = [count_steps(ask) for ask, _ in _path_questions(db, sam, alex)]
    _seed_album(db, sam, "/m/sam/Art/Other", 400)
    _seed_album(db, alex, "/m/alex/Art/Album", 200)
    questions = _path_questions(db, sam, alex)
    large = [count_steps(ask) for ask, _ in questions]

    assert [answer for _, answer in small] == [expected for _, expected in questions]
    assert [answer for _, answer in large] == [expected for _, expected in questions]
    # 612 rows against 12: reading a row per track would cost hundreds of steps more.
    for (few, _), (many, _) in zip(small, large, strict=False):
        assert many <= few + 5, (small, large)


def test_asking_whether_a_path_is_taken_probes_the_unique_index(db: OwnedTestDatabase) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    _seed_album(db, sam, "/m/sam/Art/Album", 12)
    questions = _path_questions(db, sam, alex)

    statements, tracing = _traced(db)
    with tracing:
        answers = [ask() for ask, _ in questions]

    assert answers == [expected for _, expected in questions]
    lookups = [s for s in statements if "FROM tracks" in s]
    assert len(lookups) == len(questions), statements
    conn = _real_connect(db.context.database_path)
    try:
        for statement in lookups:
            plan = [
                row[3].replace("COVERING INDEX", "INDEX")
                for row in conn.execute("EXPLAIN QUERY PLAN " + statement)
            ]
            # With an owner, with a track left out: always the one probe, never
            # a walk of the owner's tracks or of the table.
            assert plan == [
                "SEARCH tracks USING INDEX idx_tracks_file_path_fold (file_path_fold=?)"
            ], (statement, plan)
    finally:
        conn.close()


# ── the tracks directly in a folder are one probe of the folder index ──


def _folder_questions(
    db: OwnedTestDatabase, sam: int, alex: int
) -> list[tuple[Callable[[], int], int]]:
    album, top = "/m/sam/Art/Album", "/m/sam"
    return [
        (lambda: len(db.track_identities_in_folder(album, owner_id=ANY_OWNER)), 12),
        (lambda: len(db.track_identities_in_folder(album.upper(), owner_id=ANY_OWNER)), 12),
        (lambda: len(db.track_identities_in_folder(album, owner_id=sam)), 12),
        (lambda: len(db.track_identities_in_folder(album, owner_id=alex)), 0),
        (lambda: len(db.track_identities_in_folder("/m/sam/Art/New", owner_id=ANY_OWNER)), 0),
        # A user's top folder (files with no artist tag are placed there): no
        # track lies directly in it, every track of the user lies below it.
        (lambda: len(db.track_identities_in_folder(top, owner_id=ANY_OWNER)), 0),
        (lambda: len(db.track_identities_in_folder(top, owner_id=sam)), 0),
    ]


def test_reading_a_folders_tracks_costs_the_same_in_a_small_and_a_large_library(
    db: OwnedTestDatabase,
) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    _seed_album(db, sam, "/m/sam/Art/Album", 12)
    small = [count_steps(ask) for ask, _ in _folder_questions(db, sam, alex)]
    _seed_album(db, sam, "/m/sam/Art/Other", 400)
    _seed_album(db, alex, "/m/alex/Art/Album", 200)
    questions = _folder_questions(db, sam, alex)
    large = [count_steps(ask) for ask, _ in questions]

    assert [answer for _, answer in small] == [expected for _, expected in questions]
    assert [answer for _, answer in large] == [expected for _, expected in questions]
    # 612 rows against 12: reading a row per track would cost hundreds of steps more.
    for (few, _), (many, _) in zip(small, large, strict=False):
        assert many <= few + 5, (small, large)


def test_reading_a_folders_tracks_probes_the_folder_index(db: OwnedTestDatabase) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    _seed_album(db, sam, "/m/sam/Art/Album", 12)
    questions = _folder_questions(db, sam, alex)

    statements, tracing = _traced(db)
    with tracing:
        answers = [ask() for ask, _ in questions]

    assert answers == [expected for _, expected in questions]
    lookups = [s for s in statements if "FROM tracks" in s]
    assert len(lookups) == len(questions), statements
    conn = _real_connect(db.context.database_path)
    try:
        for statement in lookups:
            plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + statement)]
            # The folder's own rows through its index, with an owner too; each row's
            # identity, its deletion marker and its waiting deletion through indexes.
            assert plan[0] == (
                "SEARCH t USING INDEX idx_tracks_file_folder_fold (file_folder_fold=?)"
            ), (statement, plan)
            assert len(plan) == 6 and plan[1].startswith("SEARCH i USING INDEX"), (statement, plan)
            assert plan[2].startswith(
                "SEARCH d USING COVERING INDEX sqlite_autoindex_deletion_journal_1"
            ), (statement, plan)
    finally:
        conn.close()


def test_a_folders_tracks_that_wait_for_deletion_are_found_through_the_unfinished_jobs(
    db: OwnedTestDatabase,
) -> None:
    album = "/m/owner/Art/Album"
    _seed_album(db, db.owner_id, album, 3)
    _seed_deletion_job(db, db.owner_id, "op-waiting", 900, [(f"{album}/1", 0, "pending")])

    def live() -> dict[str, int]:
        rows = db.track_identities_in_folder(album, owner_id=db.owner_id)
        return {row["uuid_id"]: row["live"] for row in rows}

    few_steps, few = count_steps(live)
    ended: list[_Item] = [(f"{album}/{n}", n, "conflict") for n in range(3)]
    ended += [(f"gone-{n}", n, "deleted") for n in range(3, 20)]
    _seed_deletion_jobs(db, db.owner_id, [(f"op-{n:03d}", n, ended) for n in range(100)])
    sql_exec(db, "UPDATE deletion_jobs SET status = 'completed' WHERE created_at < 900")
    statements, tracing = _traced(db)
    with tracing:
        live()
    many_steps, many = count_steps(live)

    assert few == many == {f"{album}/0": 1, f"{album}/1": 0, f"{album}/2": 1}
    # 2,000 ended items: a walk of the owner's items or jobs would cost hundreds of steps more.
    assert many_steps <= few_steps + 5, (few_steps, many_steps)
    [lookup] = [s for s in statements if "FROM tracks" in s]
    plan = [row[3] for row in sql_rows(db, "EXPLAIN QUERY PLAN " + lookup)]
    assert plan[-2:] == [
        "SEARCH j USING COVERING INDEX idx_deletion_jobs_unfinished (owner_id=?)",
        "SEARCH p USING INDEX sqlite_autoindex_deletion_job_items_1"
        " (owner_id=? AND operation_uuid=? AND uuid_id=?)",
    ], plan


# ── the storage totals are indexed sums, whatever the size of the tables ──


def _storage_totals_plans(db: OwnedTestDatabase, owner_id: int) -> list[list[str]]:
    """The EXPLAIN QUERY PLAN of every statement ``_storage_totals_in`` runs for the
    owner (the reserved sum, the library sum, the owner's counted sum, the owner's limit)."""
    statements, tracing = _traced(db)
    with tracing:
        db.storage_totals(
            owner_id=owner_id,
            with_owner=True,
            default_limit_bytes=10**12,
        )
    reads = [s for s in statements if s.lstrip().upper().startswith("SELECT")]
    conn = _real_connect(db.context.database_path)
    try:
        return [
            [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + statement)]
            for statement in reads
        ]
    finally:
        conn.close()


def test_the_storage_totals_read_only_through_indexes_and_the_same_way_in_a_large_database(
    db: OwnedTestDatabase,
) -> None:
    sam, alex = add_test_user(db, "sam"), add_test_user(db, "alex")
    fill_user(db, owner_id=sam, tracks=3, reservations=3)
    small = _storage_totals_plans(db, sam)

    fill_user(db, owner_id=sam, tracks=2000, reservations=2000)
    fill_user(db, owner_id=alex, tracks=2000, reservations=2000)
    large = _storage_totals_plans(db, sam)

    assert large == small
    assert len(large) == 4, large
    reserved, limit, library, counted = ("\n".join(plan) for plan in large)
    assert (
        "SEARCH storage_reservations USING COVERING INDEX idx_storage_reservations_purpose"
        in reserved
    )
    assert "SCAN" not in reserved
    assert (
        "SEARCH storage_reservations USING COVERING INDEX idx_storage_reservations_owner" in counted
    )
    assert "SCAN" not in counted
    assert "SEARCH tracks USING COVERING INDEX idx_tracks_owner_size" in library
    assert "SCAN" not in library
    assert "SEARCH users USING INTEGER PRIMARY KEY" in limit
    assert "SCAN" not in limit


# ── the unfinished deletion job list reads the partial index ──


def _unfinished_list_work(
    db: OwnedTestDatabase, owner: int, finished: int, unfinished: int
) -> tuple[int, list[dict], list[str]]:
    """The plan and the VM steps of the first page of the filtered job list,
    after ``finished`` completed jobs and ``unfinished`` accepted ones."""
    _seed_deletion_jobs(
        db,
        owner,
        [
            (f"op-{n:06d}", n, [(f"t-{n}", 0, "deleted" if n < finished else "pending")])
            for n in range(finished + unfinished)
        ],
    )
    conn = _real_connect(db.context.database_path)
    try:
        with conn:
            conn.execute(
                "UPDATE deletion_jobs SET status = 'completed'"
                " WHERE owner_id = ? AND created_at < ?",
                (owner, finished),
            )
    finally:
        conn.close()

    def first_page() -> list[dict]:
        return db.list_deletion_jobs(owner_id=owner, after=None, limit=26, unfinished=True)

    steps, page = count_steps(first_page)
    statements, tracing = _traced(db)
    with tracing:
        first_page()
    [listing] = [s for s in statements if "FROM deletion_jobs" in s and "ORDER BY" in s]
    conn = _real_connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + listing)]
    finally:
        conn.close()
    return steps, page, plan


def test_the_unfinished_job_list_costs_the_same_for_a_few_and_for_thousands_of_jobs(
    db: OwnedTestDatabase,
) -> None:
    small = add_test_user(db, "small")
    large = add_test_user(db, "large")

    small_steps, small_page, small_plan = _unfinished_list_work(
        db, small, finished=0, unfinished=30
    )
    large_steps, large_page, large_plan = _unfinished_list_work(
        db, large, finished=3000, unfinished=30
    )

    assert len(small_page) == len(large_page) == 26
    for plan in (small_plan, large_plan):
        assert any("idx_deletion_jobs_unfinished" in line for line in plan), plan
        assert not any("TEMP B-TREE" in line for line in plan), plan
    # 3,000 finished jobs sit before the unfinished ones: a read of every job would
    # cost thousands of steps more.
    assert large_steps <= small_steps + 50, (small_steps, large_steps)


# ── the server's own reads of track metadata ──


def _seed_tracks_with_metadata(db: OwnedTestDatabase, owner_id: int, n: int) -> None:
    """Plant ``n`` tracks of one owner, each with a ``trackmetadata`` row, by plain
    SQL in one transaction."""
    conn = _real_connect(db.context.database_path)
    try:
        with conn:
            for i in range(1, n + 1):
                cursor = conn.execute(
                    f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, change_revision, owner_id)"
                    f" VALUES (?, {PATH_MARKS}, ?, ?)",
                    (
                        f"m-{owner_id}-{i}",
                        *path_values(f"/m/{owner_id}/meta/{i}.flac"),
                        i,
                        owner_id,
                    ),
                )
                conn.execute(
                    "INSERT INTO trackmetadata (track_id, uuid_id, has_album_art, cover_art_id,"
                    " cover_art_unusable) VALUES (?, ?, ?, ?, ?)",
                    (cursor.lastrowid, f"m-{owner_id}-{i}", i % 2, None, 0),
                )
    finally:
        conn.close()


def test_the_changes_read_of_track_metadata_is_planned_as_seeks_only(db: OwnedTestDatabase) -> None:
    owner = add_test_user(db, "meta")
    _seed_tracks_with_metadata(db, owner, 50)

    statements, tracing = _traced(db)
    with tracing:
        changes, _, _ = db.get_changes(after_revision=0, limit=100, owner_id=owner)

    assert len(changes) == 50
    reads = [s for s in statements if "FROM trackmetadata" in s]
    assert len(reads) == 1, statements
    conn = _real_connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + reads[0])]
    finally:
        conn.close()
    # Each row is found through a key, never by a scan or a sort of the table.
    assert plan and all(line.startswith("SEARCH") for line in plan), plan


def _seed_art_states(
    db: OwnedTestDatabase, owner_id: int, *, waiting: int, without_art: int = 0, resolved: int = 0
) -> None:
    """Plant tracks of one owner by plain SQL: ``waiting`` have art and no
    ``cover_art_id``, ``without_art`` have no art, ``resolved`` have art with a
    ``cover_art_id`` (one planted ``cover_arts`` row)."""
    conn = _real_connect(db.context.database_path)
    try:
        with conn:
            art_id = None
            if resolved:
                art_id = conn.execute(
                    "INSERT INTO cover_arts (sha256, phash, phash_prefix, file_path)"
                    " VALUES (?, ?, ?, ?)",
                    (f"sha-{owner_id}", "0", "0", f"/art/{owner_id}.jpg"),
                ).lastrowid
            kinds = ["waiting"] * waiting + ["none"] * without_art + ["resolved"] * resolved
            for i, kind in enumerate(kinds, 1):
                uuid_id = f"a-{owner_id}-{kind}-{i}"
                track_id = conn.execute(
                    f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, revision, owner_id)"
                    f" VALUES (?, {PATH_MARKS}, ?, ?)",
                    (uuid_id, *path_values(f"/m/{owner_id}/art/{i}.flac"), i, owner_id),
                ).lastrowid
                conn.execute(
                    "INSERT INTO trackmetadata (track_id, uuid_id, has_album_art, cover_art_id,"
                    " cover_art_unusable) VALUES (?, ?, ?, ?, 0)",
                    (
                        track_id,
                        uuid_id,
                        0 if kind == "none" else 1,
                        art_id if kind == "resolved" else None,
                    ),
                )
    finally:
        conn.close()


def test_the_art_backfills_read_starts_from_its_partial_index(db: OwnedTestDatabase) -> None:
    owner = add_test_user(db, "art")
    _seed_art_states(db, owner, waiting=3, without_art=9)

    statements, tracing = _traced(db)
    with tracing:
        waiting = db.get_tracks_missing_cover_art(owner_id=ANY_OWNER)

    assert len(waiting) == 3
    reads = [s for s in statements if "FROM trackmetadata" in s]
    assert len(reads) == 1, statements
    conn = _real_connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + reads[0])]
    finally:
        conn.close()
    assert "idx_tm_art_missing" in plan[0], plan
    assert not any(line.startswith("SCAN") for line in plan), plan


def test_the_art_backfills_read_costs_the_same_in_a_small_and_a_large_library(
    db: OwnedTestDatabase,
) -> None:
    owner = add_test_user(db, "art-size")
    _seed_art_states(db, owner, waiting=3, without_art=9)
    small_steps, small = count_steps(lambda: db.get_tracks_missing_cover_art(owner_id=ANY_OWNER))

    other = add_test_user(db, "art-bulk")
    _seed_art_states(db, other, waiting=0, without_art=2000, resolved=2000)
    large_steps, large = count_steps(lambda: db.get_tracks_missing_cover_art(owner_id=ANY_OWNER))

    assert len(small) == len(large) == 3
    assert {t.uuid_id for t in small} == {t.uuid_id for t in large}
    # 4,000 tracks that are not waiting: a walk over them would cost thousands of steps more.
    assert abs(large_steps - small_steps) <= 50, (small_steps, large_steps)


# ── the publish's write transaction costs the same in any library ──


def _publish_in_a_world(
    tmp_path: Path, name: str, *, tracks: int, items: int
) -> tuple[str, list[str], int, dict[str, list[str]]]:
    """A database whose one owner has ``tracks`` tracks (with fingerprints) and ``items``
    waiting items, and a ``moved`` commit; ``publish_upload_commit`` is run on it with every
    statement and the VM steps recorded. Returns (status, statements, steps, plans)."""
    from app.database.core import open_connection
    from app.models.track import Track
    from app.models.track_meta_data import TrackMetaData
    from app.services.audio_identity import identity_from_columns
    from tests.database_fixtures import make_db
    from tests.upload_publish_fixtures import prepared_commit

    root = tmp_path / name
    root.mkdir()
    db = make_db(root)
    music = root / "music"
    (music / ".uploads").mkdir(parents=True)
    owner = db.owner_id
    fill_user(db, owner_id=owner, tracks=tracks, items=items, prints=True)
    commit = prepared_commit(db, music, state="moved")
    from tests.upload_commit_fixtures import journal

    row = journal(db, commit)
    track = Track(
        uuid_id=row["reserved_track_uuid"],
        file_path=row["final_path"],
        metadata=TrackMetaData(title="Airbag", artist="Radiohead"),
        created_at=1_700_000_000,
        last_updated=1_700_000_000,
        audio_identity=identity_from_columns(row),
    )

    statements, tracing = _traced(db)
    with tracing:
        steps, (status, _) = count_steps(
            lambda: db.publish_upload_commit(
                owner_id=owner,
                operation_uuid=commit["op"],
                track=track,
                found=FoundOnDisk(1000, work_removed=True),
                fingerprinter_present=True,
                now=1_700_000_100,
            )
        )
    conn = open_connection(db.context.database_path)
    try:
        plans = {}
        for s in statements:
            # The full-text index's own reads of its one-row shadow tables are quoted 'main'.name.
            if (
                s.startswith(("SELECT", "UPDATE", "DELETE", "INSERT"))
                and " FROM " in s.upper()
                and "'main'." not in s
            ):
                plans[s] = [r[3] for r in conn.execute("EXPLAIN QUERY PLAN " + s)]
    finally:
        conn.close()
    return status, statements, steps, plans


def _shape(statement: str) -> str:
    """A statement with its bound values taken out, so two runs compare by what they ask."""
    return re.sub(r"'(?:[^']|'')*'|\b\d+(?:\.\d+)?\b", "?", statement)


def test_the_publish_runs_the_same_statements_through_indexes_in_a_small_and_a_large_library(
    tmp_path: Path, record_property: Callable[[str, object], None]
) -> None:
    small = _publish_in_a_world(tmp_path, "small", tracks=5, items=3)
    large = _publish_in_a_world(tmp_path, "large", tracks=5_000, items=200)

    for status, statements, _steps, plans in (small, large):
        assert status == "imported"
        assert "BEGIN IMMEDIATE" in statements
        assert any(line.startswith("SEARCH") for plan in plans.values() for line in plan), plans
        for statement, plan in plans.items():
            assert not any(line.startswith("SCAN") for line in plan), (statement, plan)
    assert [_shape(s) for s in large[1]] == [_shape(s) for s in small[1]]
    assert [[_shape(line) for line in plan] for plan in large[3].values()] == [
        [_shape(line) for line in plan] for plan in small[3].values()
    ]
    # 5,000 tracks against 5: a walk over a table would cost thousands of steps more.
    assert abs(large[2] - small[2]) <= 50, (small[2], large[2])
    record_property("publish_steps_small", small[2])
    record_property("publish_steps_large", large[2])


def test_the_children_still_holding_a_file_are_read_through_the_parent_index(
    db: OwnedTestDatabase,
) -> None:
    import uuid

    def u() -> str:
        return str(uuid.uuid4())

    owner, batch, parent = db.owner_id, u(), u()
    _seed_archive(db, owner, batch, parent, children=(u(), u()))

    statements, tracing = _traced(db)
    with tracing:
        held = db.list_upload_children_holding_sources(owner_id=owner, item_uuid=parent)

    assert held == []
    lookups = [s for s in statements if "parent_item_uuid = '" in s]
    assert len(lookups) == 1, statements
    conn = _real_connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + lookups[0])]
    finally:
        conn.close()
    assert any(
        "SEARCH upload_items" in step and "idx_upload_items_parent" in step for step in plan
    ), plan
    assert not any("SCAN upload_items" in step for step in plan), plan


def test_the_art_index_serves_every_statement_the_art_code_runs_on_the_commit_journal(
    db: OwnedTestDatabase,
) -> None:
    import uuid

    owner = db.owner_id
    art_id = db.insert_cover_art("a" * 64, "0" * 16, "0000", "art/one.jpg")
    # A journal row naming the art keeps both deletes from removing it.
    conn = _real_connect(db.context.database_path)
    try:
        conn.execute(
            "INSERT INTO upload_commit_journal (owner_id, operation_uuid, item_uuid, state,"
            " base_review_version, reserved_track_uuid, edits, write_tags,"
            " acknowledged_duplicates, source_path, cover_art_id, created_at, updated_at)"
            " VALUES (?, ?, ?, 'committing', 0, ?, '{}', 0, '[]', 'in/one.flac', ?, 1, 1)",
            (owner, str(uuid.uuid4()), str(uuid.uuid4()), str(uuid.uuid4()), art_id),
        )
        conn.commit()
    finally:
        conn.close()

    statements, tracing = _traced(db)
    with tracing:
        deleted_any = db.delete_cover_art(art_id, owner_id=ANY_OWNER, keep_if_journaled="any")
        deleted_other = db.delete_cover_art(
            art_id, owner_id=ANY_OWNER, keep_if_journaled=(owner, str(uuid.uuid4()))
        )

    assert (deleted_any, deleted_other) == (False, False)
    journal_statements = [s for s in statements if "upload_commit_journal" in s]
    assert len(journal_statements) == 2, journal_statements
    conn = _real_connect(db.context.database_path)
    try:
        for statement in journal_statements:
            plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + statement)]
            assert any("idx_upload_journal_art" in line for line in plan), (statement, plan)
            # The plan names the journal by its own name or by the alias the statement gives it.
            journal_scans = [
                line
                for line in plan
                if line.startswith("SCAN ")
                and line.split()[1] in ("upload_commit_journal", "j", "o")
            ]
            assert not journal_scans, (statement, plan)
    finally:
        conn.close()

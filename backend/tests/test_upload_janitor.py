"""The expiry janitor, driven by an injected clock. Unconfirmed staged items are
retained for seven days since meaningful user/transfer progress, then marked
expired, and only owned stages are removed; it never deletes
receiving/committing items with a live lease.

- An unconfirmed item (``allocated``, ``review_ready``, ``duplicate_conflict``,
  ``failed``) whose ``progress_at`` is at least 7 days old becomes ``expired``;
  its staged source is removed and, once verifiably gone, its quota row is
  released in the transaction that clears the path.
- ``receiving``, ``validating`` and ``committing`` items are never expired
  (a worker or a transfer owns them), nor are ended items.
- An ended item that still records a source (a removal failed earlier, or a
  crash hit between the state change and the removal) gets it removed.
- Empty folders of ended items go (``rmdir`` only); a folder holding anything
  else stays.
- Finished commit journals are cleaned once they are older than a grace period
  (the publisher may still be finishing a fresh one)."""

import hashlib
import json
import os
import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn, TypedDict, Unpack

import pytest

from app.database import core
from app.services.storage_ledger import UPLOAD_SOURCE
from app.services.upload_janitor import UploadJanitor
from app.services.upload_receipt import ReceiptFiles
from tests.conftest import _OpenOptions
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.manual_clock import ManualClock
from tests.owned_database import add_test_user
from tests.schema_fixtures import allowed_upload_item_states
from tests.sqlite_helpers import database_path, sqlite_error
from tests.upload_commit_fixtures import journal, reservations
from tests.upload_publish_fixtures import library_track, make_publisher, prepared_commit
from tests.upload_recovery_fixtures import World
from tests.upload_validation_fixtures import BOOT, ReadyFields, item_row, new_uuid, stage_item

DAY = 86_400
NOW = 2_000_000_000  # after the wall clock: a janitor reading time.time() fails these tests
EXPIRY = 7 * DAY
OLD = NOW - EXPIRY  # exactly seven days: expired
YOUNG = NOW - EXPIRY + 1


class _JanitorOptions(TypedDict, total=False):
    expiry_s: int
    retention_s: int
    journal_grace_s: int
    interval_s: int
    continue_from: UploadJanitor | None
    expire: bool
    expiry_grace_s: int


_REQUIRED = {
    "failed": ", error_code = 'x', error_retryable = 1",
    "imported": ", result_track_uuid = 't', result_revision = 1",
    "duplicate": ", result_track_uuid = 't', duplicate_kind = 'exact'",
    "expanded": ", kind = 'zip'",
}


def staged_in(
    db: OwnedTestDatabase, music: Path, state: str, **kwargs: Unpack[ReadyFields]
) -> dict:
    """A staged item put into ``state`` with the columns that state requires."""
    staged = stage_item(db, music / ".uploads", state="review_ready", **kwargs)
    sql(
        db,
        f"UPDATE upload_items SET state = ?{_REQUIRED.get(state, '')} WHERE owner_id = "
        "? AND item_uuid = ?",
        (state, staged["owner_id"], staged["item_uuid"]),
    )
    return staged


def janitor(
    db: OwnedTestDatabase,
    music: Path,
    now: float = NOW,
    *,
    world: World | None = None,
    **kwargs: Unpack[_JanitorOptions],
) -> UploadJanitor:
    cover_art = world.cover_art if world is not None else None
    return UploadJanitor(
        db,
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=cover_art,
        clock=lambda: now,
        **kwargs,
    )


def sources(db: OwnedTestDatabase, staged: dict) -> list[str]:
    return [
        r["purpose"]
        for r in reservations(db, staged["owner_id"])
        if r["subject_ref"] == staged["item_uuid"]
    ]


def assert_expired_and_gone(db: OwnedTestDatabase, staged: dict) -> None:
    row = item_row(db, staged)
    assert row["state"] == "expired"
    assert row["source_path"] is None
    assert not staged["source"].exists()
    assert sources(db, staged) == []
    assert not staged["source"].parent.exists()  # the empty item folder goes too


@pytest.mark.parametrize("state", ["review_ready", "duplicate_conflict", "failed"])
def test_an_unconfirmed_item_expires_after_seven_days_without_progress(
    db: OwnedTestDatabase, music: Path, state: str
) -> None:
    staged = staged_in(db, music, state, progress_at=OLD)

    janitor(db, music).run_once()

    assert_expired_and_gone(db, staged)
    assert not staged["source"].parent.parent.exists()  # its batch held nothing else


def test_an_allocated_item_without_bytes_expires(db: OwnedTestDatabase, music: Path) -> None:
    staged = stage_item(db, music / ".uploads", state="allocated", progress_at=OLD)
    staged["source"].unlink()
    sql(
        db, "UPDATE upload_items SET source_path = NULL WHERE item_uuid = ?", (staged["item_uuid"],)
    )
    sql(db, "DELETE FROM storage_reservations WHERE subject_ref = ?", (staged["item_uuid"],))

    janitor(db, music).run_once()

    assert item_row(db, staged)["state"] == "expired"


@pytest.mark.parametrize("state", ["review_ready", "duplicate_conflict", "failed", "allocated"])
def test_an_item_with_recent_progress_is_kept(
    db: OwnedTestDatabase, music: Path, state: str
) -> None:
    staged = staged_in(db, music, state, progress_at=YOUNG)

    janitor(db, music).run_once()

    assert item_row(db, staged)["state"] == state
    assert staged["source"].exists()
    assert sources(db, staged) == ["upload_source"]


@pytest.mark.parametrize(
    "state,lease",
    [
        ("receiving", BOOT),
        ("receiving", None),
        ("validating", BOOT),
        ("validating", None),
        ("committing", BOOT),
        ("committing", None),
    ],
)
def test_an_item_a_worker_or_transfer_may_hold_is_never_expired(
    db: OwnedTestDatabase, music: Path, state: str, lease: str | None
) -> None:
    staged = stage_item(db, music / ".uploads", state=state, lease=lease, progress_at=0)

    janitor(db, music).run_once()

    assert item_row(db, staged)["state"] == state
    assert staged["source"].read_bytes() == b"audio-A"
    assert sources(db, staged) == ["upload_source"]


@pytest.mark.parametrize("state", ["imported", "duplicate", "expanded", "cancelled", "expired"])
def test_an_ended_item_is_not_expired_again(db: OwnedTestDatabase, music: Path, state: str) -> None:
    staged = staged_in(db, music, state, progress_at=0)

    janitor(db, music).run_once()

    assert item_row(db, staged)["state"] == state


def test_only_the_states_that_wait_for_the_person_are_found_and_expired(
    db: OwnedTestDatabase, music: Path
) -> None:
    waiting = {"allocated", "review_ready", "duplicate_conflict", "failed"}
    states = sorted(allowed_upload_item_states())
    idle = {state: staged_in(db, music, state, progress_at=OLD) for state in states}
    just_used = {state: staged_in(db, music, state, progress_at=YOUNG) for state in states}

    def expires(staged: dict) -> bool:
        return db.expire_upload_item(
            staged["item_uuid"], owner_id=staged["owner_id"], progress_before=OLD, now=NOW
        )

    found = {row["item_uuid"] for row in db.list_expirable_upload_items(progress_before=OLD)}
    assert found == {idle[state]["item_uuid"] for state in waiting}
    assert {state for state in states if expires(just_used[state])} == set()
    assert {state for state in states if expires(idle[state])} == waiting


def test_an_import_that_ends_as_a_possible_duplicate_after_six_days_keeps_its_file_seven_more(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = prepared_commit(db, music, progress_at=NOW - 6 * DAY)
    library_track(db, music)
    publish = make_publisher(db, music, clock=lambda: NOW)
    assert publish(journal(db, commit)) == "duplicate_conflict"

    janitor(db, music, NOW + EXPIRY - 1).run_once()
    assert item_row(db, commit)["state"] == "duplicate_conflict"
    assert commit["source"].read_bytes() == commit["content"]

    janitor(db, music, NOW + EXPIRY).run_once()
    assert_expired_and_gone(db, commit)


@pytest.mark.parametrize("state", ["cancelled", "expired", "imported", "duplicate"])
def test_an_ended_item_still_recording_its_source_gives_it_back(
    db: OwnedTestDatabase, music: Path, state: str
) -> None:
    """A cancel whose removal failed, a crash after resolve-duplicate before the
    give-back, a crash after expiry."""
    staged = staged_in(db, music, state, progress_at=NOW)

    janitor(db, music).run_once()

    row = item_row(db, staged)
    assert row["state"] == state
    assert row["source_path"] is None
    assert not staged["source"].exists()
    assert sources(db, staged) == []


def test_an_expanded_archive_still_recording_its_source_gives_it_back(
    db: OwnedTestDatabase, music: Path
) -> None:
    """An archive whose removal failed after its expansion is
    removed and stops counting while the server runs, not only at the next start."""
    staged = staged_in(db, music, "expanded", progress_at=NOW)
    assert sources(db, staged) == ["upload_source"]

    janitor(db, music).run_once()

    row = item_row(db, staged)
    assert row["state"] == "expanded"
    assert row["source_path"] is None
    assert not staged["source"].exists()
    assert sources(db, staged) == []


def test_a_source_that_cannot_be_removed_stays_recorded_and_counted(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = stage_item(db, music / ".uploads", state="review_ready", progress_at=OLD)
    monkeypatch.setattr(
        ReceiptFiles, "remove", lambda self, path: (_ for _ in ()).throw(OSError("busy"))
    )

    janitor(db, music).run_once()

    row = item_row(db, staged)
    assert row["state"] == "expired"
    assert row["source_path"] == str(staged["source"])
    assert sources(db, staged) == ["upload_source"]

    monkeypatch.undo()
    janitor(db, music).run_once()

    assert_expired_and_gone(db, staged)


def test_a_part_that_cannot_be_removed_stays_recorded_while_the_source_still_goes(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = staged_in(db, music, "cancelled", progress_at=NOW)
    part = staged["source"].parent / "leftover.part"
    part.write_bytes(b"part")
    sql(
        db,
        "UPDATE upload_items SET part_path = ? WHERE item_uuid = ?",
        (str(part), staged["item_uuid"]),
    )
    real = ReceiptFiles.remove

    def refuse_part(self: ReceiptFiles, path: Path) -> None:
        if Path(path) == part:
            raise OSError("busy")
        return real(self, path)

    monkeypatch.setattr(ReceiptFiles, "remove", refuse_part)

    janitor(db, music).run_once()

    row = item_row(db, staged)
    assert row["part_path"] == str(part) and part.exists()
    assert row["source_path"] is None and not staged["source"].exists()
    assert sources(db, staged) == []


def test_a_removed_part_is_not_counted_as_stuck(db: OwnedTestDatabase, music: Path) -> None:
    staged = staged_in(db, music, "cancelled", progress_at=NOW)
    part = staged["source"].parent / "leftover.part"
    part.write_bytes(b"part")
    sql(
        db,
        "UPDATE upload_items SET part_path = ? WHERE item_uuid = ?",
        (str(part), staged["item_uuid"]),
    )
    run = janitor(db, music)

    run.run_once()

    assert not part.exists() and item_row(db, staged)["part_path"] is None
    assert run._stuck_files == 0


def test_a_leftover_part_the_janitor_cannot_remove_keeps_its_reservation(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = staged_in(db, music, "cancelled", progress_at=NOW)
    part = staged["source"].parent / "leftover.part"
    part.write_bytes(b"part")
    sql(
        db,
        "UPDATE upload_items SET part_path = ? WHERE item_uuid = ?",
        (str(part), staged["item_uuid"]),
    )
    sql(
        db,
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, "
        "lease_boot_id, created_at) VALUES (?, 'upload_receive', ?, 4, NULL, 0)",
        (staged["owner_id"], staged["item_uuid"]),
    )
    real = ReceiptFiles.remove

    def refuse_part(self: ReceiptFiles, path: Path) -> None:
        if Path(path) == part:
            raise OSError("busy")
        return real(self, path)

    monkeypatch.setattr(ReceiptFiles, "remove", refuse_part)

    janitor(db, music).run_once()

    assert item_row(db, staged)["part_path"] == str(part) and part.exists()
    assert sources(db, staged) == ["upload_receive"]

    monkeypatch.undo()
    janitor(db, music).run_once()

    assert item_row(db, staged)["part_path"] is None and not part.exists()
    assert sources(db, staged) == []


def test_a_recorded_path_outside_the_owners_stage_is_never_removed(
    db: OwnedTestDatabase, music: Path
) -> None:
    other = add_test_user(db, "other")
    theirs = stage_item(
        db,
        music / ".uploads",
        owner_id=other,
        state="review_ready",
        progress_at=NOW,
        content=b"theirs",
    )
    mine = stage_item(db, music / ".uploads", state="review_ready", progress_at=OLD)
    sql(
        db,
        "UPDATE upload_items SET source_path = ? WHERE owner_id = ? AND item_uuid = ?",
        (str(theirs["source"]), mine["owner_id"], mine["item_uuid"]),
    )

    janitor(db, music).run_once()

    assert theirs["source"].read_bytes() == b"theirs"
    assert item_row(db, theirs)["state"] == "review_ready"
    assert item_row(db, mine)["state"] == "expired"


def test_another_users_young_items_are_untouched(db: OwnedTestDatabase, music: Path) -> None:
    other = add_test_user(db, "other")
    theirs = stage_item(
        db, music / ".uploads", owner_id=other, state="review_ready", progress_at=YOUNG
    )
    mine = stage_item(db, music / ".uploads", state="review_ready", progress_at=OLD)

    janitor(db, music).run_once()

    assert item_row(db, theirs)["state"] == "review_ready"
    assert theirs["source"].exists()
    assert_expired_and_gone(db, mine)


def test_a_folder_holding_an_unknown_file_stays(db: OwnedTestDatabase, music: Path) -> None:
    staged = stage_item(db, music / ".uploads", state="review_ready", progress_at=OLD)
    stray = staged["source"].parent / "stray.bin"
    stray.write_bytes(b"?")

    janitor(db, music).run_once()

    assert item_row(db, staged)["state"] == "expired"
    assert stray.read_bytes() == b"?"


def test_a_live_items_empty_folder_and_its_batch_stay(db: OwnedTestDatabase, music: Path) -> None:
    ended = stage_item(db, music / ".uploads", state="review_ready", progress_at=OLD)
    live = stage_item(
        db, music / ".uploads", state="allocated", progress_at=YOUNG, batch_uuid=ended["batch_uuid"]
    )
    live["source"].unlink()  # a transfer about to start: empty folder
    sql(db, "UPDATE upload_items SET source_path = NULL WHERE item_uuid = ?", (live["item_uuid"],))

    janitor(db, music).run_once()

    assert not ended["source"].parent.exists()
    assert live["source"].parent.is_dir()
    assert live["source"].parent.parent.is_dir()


def test_running_twice_changes_nothing_more(db: OwnedTestDatabase, music: Path) -> None:
    staged = stage_item(db, music / ".uploads", state="review_ready", progress_at=OLD)
    janitor(db, music).run_once()
    before = item_row(db, staged)

    janitor(db, music).run_once()

    assert item_row(db, staged) == before


# ── the folder pass follows new work, not every retained item ─────────────


def janitor_on(db: OwnedTestDatabase, music: Path, clock: ManualClock) -> UploadJanitor:
    return UploadJanitor(
        db, uploads_root=music / ".uploads", music_library_dir=music, cover_art=None, clock=clock
    )


def ended_without_source(db: OwnedTestDatabase, music: Path, batch_uuid: str | None = None) -> dict:
    """An imported item whose source is gone (its folder is empty), last updated long
    ago, in a batch young enough that retention leaves it alone."""
    staged = staged_in(db, music, "imported", batch_uuid=batch_uuid, batch_created_at=NOW - DAY)
    staged["source"].unlink()
    sql(
        db,
        "UPDATE upload_items SET source_path = NULL WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return staged


def ended_without_sources(
    db: OwnedTestDatabase, music: Path, batch_sizes: tuple[int, int] | tuple[int]
) -> list[dict]:
    """``sum(batch_sizes)`` items shaped like ``ended_without_source`` makes them (imported,
    no recorded source or part, an empty item folder, old row stamps, the upload-source
    reservation), one batch per size, written in one transaction."""
    owner, content = db.owner_id, b"audio-A"
    digest = hashlib.sha256(content).hexdigest()
    staged_items, batches, items, reservations_ = [], [], [], []
    for size in batch_sizes:
        batch = new_uuid()
        batches.append((owner, batch, NOW - DAY, NOW - DAY))
        for _ in range(size):
            item = new_uuid()
            folder = music / ".uploads" / str(owner) / batch / item
            folder.mkdir(parents=True)
            n = len(items)
            items.append(
                (
                    owner,
                    item,
                    batch,
                    "a.flac",
                    n,
                    len(content),
                    digest,
                    len(content),
                    digest,
                    "imported",
                    100,
                    1000 + n,
                    100,
                    "t",
                    1,
                )
            )
            reservations_.append((owner, UPLOAD_SOURCE, item, len(content)))
            staged_items.append(
                {
                    "owner_id": owner,
                    "item_uuid": item,
                    "batch_uuid": batch,
                    "source": folder / "source",
                }
            )
    conn = sqlite3.connect(database_path(db))
    try:
        conn.executemany(
            "INSERT INTO upload_batches (owner_id, batch_uuid, created_at, updated_at) "
            "VALUES (?, ?, ?, ?)",
            batches,
        )
        conn.executemany(
            "INSERT INTO upload_items (owner_id, item_uuid, batch_uuid, filename, selection_index, "
            "expected_bytes, expected_sha256, received_bytes, received_sha256, "
            "source_path, part_path, state, lease_boot_id, created_at, progress_at, updated_at, "
            "result_track_uuid, result_revision) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, NULL, "
            "?, NULL, ?, ?, ?, ?, ?)",
            items,
        )
        conn.executemany(
            "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, "
            "lease_boot_id, created_at) VALUES (?, ?, ?, ?, NULL, 0)",
            reservations_,
        )
        conn.commit()
    finally:
        conn.close()
    return staged_items


@pytest.fixture
def counted(monkeypatch: pytest.MonkeyPatch) -> tuple[list[str], list[Path]]:
    """Every statement on the database's own connections and every folder removal tried."""
    statements: list[str] = []
    removals: list[Path] = []
    real_open, real_rmdir = core.open_connection, os.rmdir

    def open_traced(path: str | os.PathLike[str], **kw: Unpack[_OpenOptions]) -> sqlite3.Connection:
        conn = real_open(path, **kw)
        conn.set_trace_callback(statements.append)
        return conn

    def rmdir(path: str | os.PathLike[str], *args: object, **kw: object) -> None:
        removals.append(Path(path))
        return real_rmdir(path, *args, **kw)

    monkeypatch.setattr(core, "open_connection", open_traced)
    monkeypatch.setattr(os, "rmdir", rmdir)
    return statements, removals


def test_a_second_pass_with_nothing_new_visits_no_retained_item(
    db: OwnedTestDatabase, music: Path, counted: tuple[list[str], list[Path]]
) -> None:
    statements, removals = counted
    items = ended_without_sources(db, music, (100, 100))
    clock = ManualClock(now=NOW)
    pool = janitor_on(db, music, clock)
    pool.run_once()
    assert not any(staged["source"].parent.parent.exists() for staged in items)

    statements.clear()
    removals.clear()
    clock.now = NOW + 3600
    pool.run_once()

    assert removals == []
    assert len(statements) < 20


def test_an_item_that_ends_between_two_passes_is_visited_by_the_second(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = stage_item(db, music / ".uploads", state="validating", batch_created_at=NOW - DAY)
    staged["source"].unlink()
    sql(
        db,
        "UPDATE upload_items SET source_path = NULL WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    clock = ManualClock(now=NOW)
    pool = janitor_on(db, music, clock)
    pool.run_once()
    assert staged["source"].parent.is_dir()  # live: its folder stays

    sql(
        db,
        "UPDATE upload_items SET state = 'cancelled', updated_at = ? WHERE owner_id = "
        "? AND item_uuid = ?",
        (NOW + 10, staged["owner_id"], staged["item_uuid"]),
    )
    clock.now = NOW + 3600
    pool.run_once()

    assert not staged["source"].parent.exists()
    assert not staged["source"].parent.parent.exists()


def _ended_between_passes(
    db: OwnedTestDatabase, music: Path, stamp: int
) -> tuple[dict, UploadJanitor]:
    """A live item, a first pass at NOW that leaves its folder, then the item ends
    with ``stamp`` as its update time; returns the item and the janitor."""
    staged = stage_item(db, music / ".uploads", state="validating", batch_created_at=NOW - DAY)
    staged["source"].unlink()
    sql(
        db,
        "UPDATE upload_items SET source_path = NULL WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    clock = ManualClock(now=NOW)
    pool = janitor_on(db, music, clock)
    pool.run_once()
    assert staged["source"].parent.is_dir()  # live: its folder stays

    sql(
        db,
        "UPDATE upload_items SET state = 'cancelled', updated_at = ? WHERE owner_id = "
        "? AND item_uuid = ?",
        (stamp, staged["owner_id"], staged["item_uuid"]),
    )
    clock.now = NOW + 3600
    return staged, pool


def test_an_item_committed_after_the_read_with_an_earlier_stamp_is_visited_by_the_next_pass(
    db: OwnedTestDatabase, music: Path
) -> None:
    # A cancel that took its time stamp before the pass began and committed after its read.
    staged, pool = _ended_between_passes(db, music, NOW - 1)
    pool.run_once()

    assert not staged["source"].parent.exists()
    assert not staged["source"].parent.parent.exists()


def test_an_item_stamped_in_the_second_the_pass_began_is_visited_by_the_next_pass(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged, pool = _ended_between_passes(db, music, NOW)
    pool.run_once()

    assert not staged["source"].parent.exists()
    assert not staged["source"].parent.parent.exists()


def test_a_folder_whose_removal_failed_is_tried_again_until_it_goes(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = ended_without_source(db, music)
    folder = staged["source"].parent
    tried: list[Path] = []
    refused: list[Path] = []
    real_rmdir = os.rmdir

    def rmdir(path: str | os.PathLike[str], *args: object, **kw: object) -> None:
        tried.append(Path(path))
        if Path(path) == folder and not refused:
            refused.append(folder)
            raise PermissionError("refused")
        return real_rmdir(path, *args, **kw)

    monkeypatch.setattr(os, "rmdir", rmdir)
    clock = ManualClock(now=NOW)
    pool = janitor_on(db, music, clock)
    pool.run_once()
    assert folder.is_dir()

    tried.clear()
    clock.now = NOW + 3600
    pool.run_once()
    assert folder in tried
    assert not folder.exists()
    assert not folder.parent.exists()

    tried.clear()
    clock.now = NOW + 7200
    pool.run_once()
    assert tried == []


def test_the_first_pass_of_a_new_janitor_visits_every_ended_item(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = ended_without_source(db, music)
    folder = staged["source"].parent
    clock = ManualClock(now=NOW)
    before_restart = janitor_on(db, music, clock)
    before_restart.run_once()
    assert not folder.exists()

    folder.mkdir(parents=True)  # an old item's leftover folder: no new work names it
    clock.now = NOW + 3600
    before_restart.run_once()
    assert folder.is_dir()

    janitor_on(db, music, clock).run_once()
    assert not folder.exists()


def test_a_janitor_that_continues_a_start_up_pass_visits_only_what_it_left(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    refused_item = ended_without_source(db, music)
    others = [ended_without_source(db, music) for _ in range(3)]
    refused = refused_item["source"].parent
    tried: list[Path] = []
    real_rmdir = os.rmdir
    fail = [True]

    def rmdir(path: str | os.PathLike[str], *args: object, **kw: object) -> None:
        tried.append(Path(path))
        if Path(path) == refused and fail[0]:
            raise PermissionError("refused")
        return real_rmdir(path, *args, **kw)

    monkeypatch.setattr(os, "rmdir", rmdir)
    clock = ManualClock(now=NOW)
    start_up = janitor_on(db, music, clock)
    start_up.run_once()
    assert refused.is_dir()
    assert not any(staged["source"].parent.exists() for staged in others)

    fail[0] = False
    tried.clear()
    clock.now = NOW + 3600
    UploadJanitor(
        db,
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=None,
        clock=clock,
        continue_from=start_up,
    ).run_once()

    assert refused in tried
    assert not refused.exists()
    assert all(p in (refused, refused.parent) for p in tried)


# ── finished commit journals in a running server ──────────────────────────


def test_a_finished_journal_is_cleaned_only_after_the_grace_period(
    db: OwnedTestDatabase, music: Path
) -> None:
    world = World(db, music)
    commit = world.commit()
    assert world.worker().process_one() == "imported"
    os.link(
        sql(db, "SELECT file_path FROM tracks WHERE uuid_id = ?", (commit["track"],))[0][
            "file_path"
        ],
        commit["work"],
    )  # a leftover the publisher could not remove
    [row] = sql(
        db, "SELECT updated_at FROM upload_commit_journal WHERE operation_uuid = ?", (commit["op"],)
    )

    janitor(db, music, now=row["updated_at"] + 59, journal_grace_s=60, world=world).run_once()
    assert commit["work"].exists()
    assert sql(
        db, "SELECT state FROM upload_commit_journal WHERE operation_uuid = ?", (commit["op"],)
    ) == [{"state": "imported"}]

    janitor(db, music, now=row["updated_at"] + 60, journal_grace_s=60, world=world).run_once()
    assert not commit["work"].exists()
    assert (
        sql(db, "SELECT state FROM upload_commit_journal WHERE operation_uuid = ?", (commit["op"],))
        == []
    )


def test_an_unfinished_journal_is_never_touched(db: OwnedTestDatabase, music: Path) -> None:
    world = World(db, music)
    commit = world.crash_at("before_insert_commit")
    final = sql(
        db, "SELECT final_path FROM upload_commit_journal WHERE operation_uuid = ?", (commit["op"],)
    )[0]["final_path"]

    janitor(db, music, now=NOW, world=world).run_once()

    assert sql(
        db, "SELECT state FROM upload_commit_journal WHERE operation_uuid = ?", (commit["op"],)
    ) == [{"state": "moved"}]
    assert os.path.isfile(final)
    assert item_row(db, commit)["state"] == "committing"


def _rows_the_stage_pass_reads(
    db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch
) -> list[dict]:
    """Every row a ``list_`` read of the database returns while the stage pass runs."""
    returned: list[dict] = []
    for name in [n for n in dir(db) if n.startswith("list_")]:
        real = getattr(db, name)

        def counting(
            *args: object, _real: Callable[..., list[dict]] = real, **kw: object
        ) -> list[dict]:
            rows = _real(*args, **kw)
            returned.extend(rows)
            return rows

        monkeypatch.setattr(db, name, counting)
    return returned


def test_the_stage_pass_reads_only_ended_items_that_still_record_a_staged_file(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    ended_without_sources(db, music, (300,))
    with_part = ended_without_source(db, music)
    part = with_part["source"].parent / "leftover.part"
    part.write_bytes(b"part")
    sql(
        db,
        "UPDATE upload_items SET part_path = ? WHERE item_uuid = ?",
        (str(part), with_part["item_uuid"]),
    )
    with_source = staged_in(db, music, "cancelled", progress_at=NOW)
    refused = staged_in(db, music, "expired", progress_at=NOW)
    real = ReceiptFiles.remove

    def refuse_one(self: ReceiptFiles, path: Path) -> None:
        if Path(path) == refused["source"]:
            raise OSError("busy")
        return real(self, path)

    monkeypatch.setattr(ReceiptFiles, "remove", refuse_one)
    returned = _rows_the_stage_pass_reads(db, monkeypatch)
    pool = janitor(db, music)

    pool._remove_ended_stages(NOW)

    assert sorted(r["item_uuid"] for r in returned) == sorted(
        s["item_uuid"] for s in (with_part, with_source, refused)
    )
    assert item_row(db, with_part)["part_path"] is None and not part.exists()
    assert item_row(db, with_source)["source_path"] is None and not with_source["source"].exists()
    assert (
        item_row(db, refused)["source_path"] == str(refused["source"])
        and refused["source"].exists()
    )

    returned.clear()
    monkeypatch.setattr(ReceiptFiles, "remove", real)
    pool._remove_ended_stages(NOW + 3600)

    assert [r["item_uuid"] for r in returned] == [refused["item_uuid"]]
    assert item_row(db, refused)["source_path"] is None and not refused["source"].exists()
    assert sources(db, refused) == []


# ── the receipt of a commit the server made goes with its journal ───────────


def _finished_commit(db: OwnedTestDatabase, music: Path, *, kind: str, decided_by: str) -> dict:
    commit = World(db, music).commit()
    sql(
        db,
        "UPDATE upload_commit_journal SET state = 'imported', decided_by = ?"
        " WHERE owner_id = ? AND operation_uuid = ?",
        (decided_by, commit["owner_id"], commit["op"]),
    )
    sql(
        db,
        "UPDATE operation_receipts SET kind = ? WHERE owner_id = ? AND operation_uuid = ?",
        (kind, commit["owner_id"], commit["op"]),
    )
    return commit


def _receipts(db: OwnedTestDatabase, commit: dict) -> list[dict]:
    return sql(
        db,
        "SELECT kind FROM operation_receipts WHERE owner_id = ? AND operation_uuid = ?",
        (commit["owner_id"], commit["op"]),
    )


def test_deleting_a_server_made_commits_journal_removes_its_receipt_no_client_can_replay(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _finished_commit(db, music, kind="upload_auto_commit", decided_by="server")
    assert _receipts(db, commit) == [{"kind": "upload_auto_commit"}]

    assert db.delete_finished_upload_commit_journal(
        owner_id=commit["owner_id"], operation_uuid=commit["op"], state="imported"
    )

    assert _receipts(db, commit) == []


def test_deleting_a_persons_commit_journal_keeps_its_receipt(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _finished_commit(db, music, kind="upload_commit", decided_by="user")

    assert db.delete_finished_upload_commit_journal(
        owner_id=commit["owner_id"], operation_uuid=commit["op"], state="imported"
    )

    assert _receipts(db, commit) == [{"kind": "upload_commit"}]


def test_a_journal_that_was_not_deleted_keeps_its_server_made_receipt(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _finished_commit(db, music, kind="upload_auto_commit", decided_by="server")

    assert not db.delete_finished_upload_commit_journal(
        owner_id=commit["owner_id"], operation_uuid=commit["op"], state="failed"
    )

    assert _receipts(db, commit) == [{"kind": "upload_auto_commit"}]


# ── nothing expires at a start or in the server's first day ───────────────


def test_a_janitor_that_does_not_expire_still_cleans_what_already_ended(
    db: OwnedTestDatabase, music: Path
) -> None:
    idle = staged_in(db, music, "review_ready", progress_at=NOW - 8 * DAY)
    expired = staged_in(db, music, "expired", progress_at=NOW)
    cancelled = staged_in(db, music, "cancelled", progress_at=NOW)

    UploadJanitor(
        db,
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=None,
        clock=lambda: NOW,
        expire=False,
    ).run_once()

    assert item_row(db, idle)["state"] == "review_ready"
    assert idle["source"].exists()
    for ended, state in ((expired, "expired"), (cancelled, "cancelled")):
        row = item_row(db, ended)
        assert row["state"] == state
        assert row["source_path"] is None
        assert not ended["source"].exists()
        assert sources(db, ended) == []


def test_nothing_expires_before_the_grace_has_run(db: OwnedTestDatabase, music: Path) -> None:
    clock = ManualClock(now=NOW)
    staged = staged_in(db, music, "review_ready", progress_at=NOW - 8 * DAY)
    expiring = UploadJanitor(
        db,
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=None,
        clock=clock,
        expiry_grace_s=DAY,
    )

    expiring.run_once()
    assert _grace_row(db) == {"seen_at": NOW, "grace_from": NOW}

    clock.now = NOW + DAY - 1
    expiring.run_once()
    assert item_row(db, staged)["state"] == "review_ready"

    clock.now = NOW + DAY
    expiring.run_once()
    assert item_row(db, staged)["state"] == "expired"


# ── a short stop of the server does not start the grace again ─────────────

GRACE_KEY = "upload_expiry_grace"
HOUR = 3_600


def _grace_row(db: OwnedTestDatabase) -> dict | None:
    raw = db.read_setting(GRACE_KEY)
    return None if raw is None else json.loads(raw)


def _graced(db: OwnedTestDatabase, music: Path, clock: ManualClock) -> UploadJanitor:
    return UploadJanitor(
        db,
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=None,
        clock=clock,
        expiry_grace_s=DAY,
    )


def test_a_restart_after_a_short_stop_keeps_the_running_grace(
    db: OwnedTestDatabase, music: Path
) -> None:
    clock = ManualClock(now=NOW)
    staged = staged_in(db, music, "review_ready", progress_at=NOW - 8 * DAY)

    _graced(db, music, clock).run_once()
    assert item_row(db, staged)["state"] == "review_ready"
    assert _grace_row(db) == {"seen_at": NOW, "grace_from": NOW}

    clock.now = NOW + 2 * HOUR
    restarted = _graced(db, music, clock)
    restarted.run_once()
    assert item_row(db, staged)["state"] == "review_ready"
    assert _grace_row(db) == {"seen_at": NOW + 2 * HOUR, "grace_from": NOW}

    clock.now = NOW + DAY
    restarted.run_once()
    assert item_row(db, staged)["state"] == "expired"


def test_a_restart_after_a_long_stop_starts_a_new_grace(db: OwnedTestDatabase, music: Path) -> None:
    clock = ManualClock(now=NOW)
    staged = staged_in(db, music, "review_ready", progress_at=NOW - 8 * DAY)
    _graced(db, music, clock).run_once()

    clock.now = NOW + 3 * DAY
    restarted = _graced(db, music, clock)
    restarted.run_once()
    assert item_row(db, staged)["state"] == "review_ready"
    assert _grace_row(db) == {"seen_at": NOW + 3 * DAY, "grace_from": NOW + 3 * DAY}

    clock.now = NOW + 4 * DAY
    restarted.run_once()
    assert item_row(db, staged)["state"] == "expired"


@pytest.mark.parametrize(
    "stored",
    [
        json.dumps({"seen_at": NOW + HOUR, "grace_from": NOW - 3 * DAY}),  # the clock stepped back
        "not the object",
    ],
    ids=["seen_after_now", "unreadable"],
)
def test_a_row_that_cannot_be_trusted_starts_a_new_grace(
    db: OwnedTestDatabase, music: Path, stored: str
) -> None:
    staged = staged_in(db, music, "review_ready", progress_at=NOW - 8 * DAY)
    db.set_setting(GRACE_KEY, stored)

    _graced(db, music, ManualClock(now=NOW)).run_once()

    assert item_row(db, staged)["state"] == "review_ready"
    assert _grace_row(db) == {"seen_at": NOW, "grace_from": NOW}


def test_a_pass_that_cannot_read_the_grace_expires_nothing_and_does_the_rest(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    clock = ManualClock(now=NOW)
    idle = staged_in(db, music, "review_ready", progress_at=NOW - 8 * DAY)
    ended = staged_in(db, music, "expired", progress_at=NOW)
    db.set_setting(GRACE_KEY, json.dumps({"seen_at": NOW - HOUR, "grace_from": NOW - 2 * DAY}))
    expiring = _graced(db, music, clock)

    def busy(key: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(db, "read_setting", busy)
    expiring.run_once()
    assert item_row(db, idle)["state"] == "review_ready"
    assert not ended["source"].exists()
    assert item_row(db, ended)["source_path"] is None

    monkeypatch.undo()
    clock.now = NOW + HOUR
    expiring.run_once()
    assert item_row(db, idle)["state"] == "expired"
    assert _grace_row(db) == {"seen_at": NOW + HOUR, "grace_from": NOW - 2 * DAY}


def test_without_a_grace_the_first_pass_expires_and_keeps_no_row(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged = staged_in(db, music, "review_ready", progress_at=NOW - 8 * DAY)

    UploadJanitor(
        db,
        uploads_root=music / ".uploads",
        music_library_dir=music,
        cover_art=None,
        clock=lambda: NOW,
        expiry_grace_s=0,
    ).run_once()

    assert item_row(db, staged)["state"] == "expired"
    assert db.read_setting(GRACE_KEY) is None

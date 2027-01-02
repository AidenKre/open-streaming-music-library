"""The storage reservation ledger.

A reservation is admitted only while the library filesystem's free space,
minus every live reservation, minus the configured floor, still covers it.
Free space is read inside the ledger's write transaction, so two reservers
on independent connections can never both spend the same bytes. Unknown
free space is refused, never read as 0 or as unlimited. Errors carry a
stable code and numbers, never a path.
"""

import logging
import sqlite3
from collections.abc import Callable
from pathlib import Path
from types import SimpleNamespace
from typing import Any, TypedDict, Unpack

import pytest

from app.core.disk_room import RoomAnswer
from app.core.storage_purposes import (
    COUNTED_FOR_OWNER,
    IMPORT_UNPACK,
    UPLOAD_RECEIVE,
    UPLOAD_SOURCE,
    UPLOAD_WORK,
    UPLOAD_WORK_RESERVE,
)
from app.database import ANY_OWNER
from app.services.storage_ledger import (
    CONVERSION,
    InsufficientStorage,
    StorageLedger,
    StorageLimitExceeded,
)
from tests.generated_rows import fill_user
from tests.owned_database import OwnedTestDatabase
from tests.rows import set_storage_limit

BOOT = "boot-current"


class _RoomOptions(TypedDict, total=False):
    reader: Callable[[Path], object]


class _ReserveExtras(TypedDict, total=False):
    counts: int | None
    credit: int


class FakeDisk:
    """``shutil.disk_usage`` stand-in: a settable free-byte count, records each read."""

    def __init__(self, free: int) -> None:
        self.free = free
        self.paths: list[Path] = []
        self.error: BaseException | None = None
        self.on_read: Callable[[], None] | None = None

    def __call__(self, path: Path) -> SimpleNamespace:
        self.paths.append(path)
        if self.on_read is not None:
            self.on_read()
        if self.error is not None:
            raise self.error
        return SimpleNamespace(total=10 * self.free + 1, used=0, free=self.free)


def _ledger(
    db: OwnedTestDatabase,
    library_dir: Path,
    disk: FakeDisk,
    *,
    floor: int = 100,
    boot_id: str = BOOT,
    limit: int | None = None,
) -> StorageLedger:
    return StorageLedger(
        db,
        path=library_dir,
        floor_bytes=floor,
        boot_id=boot_id,
        default_limit_bytes=limit,
        disk_usage=disk,
    )


def _rows(db: OwnedTestDatabase) -> list[Any]:
    conn = sqlite3.connect(db.context.database_path)
    try:
        return conn.execute(
            "SELECT id, owner_id, purpose, subject_ref, bytes, lease_boot_id, created_at "
            "FROM storage_reservations ORDER BY id"
        ).fetchall()
    finally:
        conn.close()


# --- reserve / release and the floor ----------------------------------------------------


def test_a_reservation_within_free_space_minus_the_floor_is_stored(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000))

    rid = ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=400, subject_ref="7")

    [row] = _rows(db)
    assert row[:6] == (rid, db.owner_id, "conversion", "7", 400, BOOT)
    assert isinstance(row[6], int) and row[6] > 0


def test_the_exact_boundary_passes_and_one_byte_more_is_refused(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000), floor=100)

    with pytest.raises(InsufficientStorage) as refused:
        ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=901, subject_ref="1")
    assert _rows(db) == []
    assert (refused.value.code, refused.value.needed, refused.value.available) == (
        "insufficient_storage",
        901,
        900,
    )

    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=900, subject_ref="1")
    assert len(_rows(db)) == 1


def test_live_reservations_reduce_what_the_next_reserver_may_take(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000), floor=100)
    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=600, subject_ref="1")

    with pytest.raises(InsufficientStorage) as refused:
        ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=301, subject_ref="2")
    assert refused.value.available == 300

    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=300, subject_ref="2")
    assert [r[4] for r in _rows(db)] == [600, 300]


def test_below_the_floor_even_an_empty_reservation_is_refused(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(50), floor=100)

    with pytest.raises(InsufficientStorage) as refused:
        ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=0, subject_ref="1")

    # Never a negative "available": the floor is already breached.
    assert (refused.value.needed, refused.value.available) == (0, 0)
    assert _rows(db) == []


def test_a_release_frees_the_bytes_and_happens_exactly_once(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000), floor=100)
    first = ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=900, subject_ref="1")

    assert ledger.release(first) is True
    assert ledger.release(first) is False
    assert _rows(db) == []
    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=900, subject_ref="2")


def test_a_lowered_reservation_leaves_the_rest_held_and_the_room_to_others(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000), floor=100)
    other = ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=300, subject_ref="1")
    lowered = ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=600, subject_ref="2")

    ledger.lower(lowered, 250)

    assert [(row[0], row[4]) for row in _rows(db)] == [(other, 300), (lowered, 350)]
    with pytest.raises(InsufficientStorage):
        ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=251, subject_ref="3")
    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=250, subject_ref="3")

    ledger.lower(lowered, 351)

    assert [row[4] for row in _rows(db)] == [300, 0, 250]


def test_releasing_an_id_nobody_holds_touches_nothing(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000))
    held = ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=10, subject_ref="1")

    assert ledger.release(held + 1) is False
    assert [r[0] for r in _rows(db)] == [held]


def test_free_space_is_read_from_the_library_filesystem_on_every_reserve(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    disk = FakeDisk(1000)
    ledger = _ledger(db, library_dir, disk, floor=0)
    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=500, subject_ref="1")

    disk.free = 600  # someone else wrote 400 bytes meanwhile: no cached reading
    with pytest.raises(InsufficientStorage) as refused:
        ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=101, subject_ref="2")

    assert refused.value.available == 100
    assert disk.paths == [library_dir, library_dir]


def test_an_admission_asks_the_shared_room_question_once_with_the_reservations_added(
    db: OwnedTestDatabase, library_dir: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import app.services.storage_ledger as ledger_module
    from app.core.disk_room import room_for as real

    asked = []

    def counting(
        directory: Path, needed: int, floor: int, **kwargs: Unpack[_RoomOptions]
    ) -> RoomAnswer:
        asked.append((directory, needed, floor))
        return real(directory, needed, floor, **kwargs)

    monkeypatch.setattr(ledger_module, "room_for", counting, raising=False)
    disk = FakeDisk(1000)
    ledger = _ledger(db, library_dir, disk, floor=100)
    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=300, subject_ref="1")
    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=50, subject_ref="2")

    # The second admission asks for its bytes plus the 300 already reserved.
    assert asked == [(library_dir, 300, 100), (library_dir, 350, 100)]
    assert disk.paths == [library_dir, library_dir]


def test_the_ledger_exposes_its_floor_read_only(db: OwnedTestDatabase, library_dir: Path) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000), floor=123)

    assert ledger.floor_bytes == 123
    with pytest.raises(AttributeError):
        ledger.floor_bytes = 5


def test_unknown_free_space_is_refused_as_unknown_not_zero_or_unlimited(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    disk = FakeDisk(10**12)
    disk.error = OSError(5, "I/O error", str(library_dir))
    ledger = _ledger(db, library_dir, disk)

    with pytest.raises(InsufficientStorage) as refused:
        ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=1, subject_ref="1")

    assert (refused.value.code, refused.value.needed, refused.value.available) == (
        "free_space_unknown",
        1,
        None,
    )
    assert _rows(db) == []


def _unreadable_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == "app.services.storage_ledger"
        and r.getMessage().startswith("storage free space unreadable")
    ]


def _refused_as_unknown(
    db: OwnedTestDatabase, ledger: StorageLedger, caplog: pytest.LogCaptureFixture
) -> list[str]:
    with (
        caplog.at_level(logging.WARNING, logger="app.services.storage_ledger"),
        pytest.raises(InsufficientStorage) as refused,
    ):
        ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=1, subject_ref="1")
    assert (refused.value.code, refused.value.needed, refused.value.available) == (
        "free_space_unknown",
        1,
        None,
    )
    assert _rows(db) == []
    return _unreadable_lines(caplog)


def test_a_reader_that_raises_is_unknown_and_the_line_names_its_type(
    db: OwnedTestDatabase, library_dir: Path, caplog: pytest.LogCaptureFixture
) -> None:
    disk = FakeDisk(10**12)
    disk.error = OSError(5, "I/O error", str(library_dir))

    lines = _refused_as_unknown(db, _ledger(db, library_dir, disk), caplog)

    assert lines == ["storage free space unreadable (OSError)"]


def test_a_missing_library_folder_is_unknown_and_the_line_names_the_stat_error(
    db: OwnedTestDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    disk = FakeDisk(10**12)

    lines = _refused_as_unknown(db, _ledger(db, tmp_path / "gone", disk), caplog)

    assert lines == ["storage free space unreadable (FileNotFoundError)"]
    assert disk.paths == []


def test_a_file_at_the_library_path_is_unknown_and_the_line_says_not_a_folder(
    db: OwnedTestDatabase, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    path = tmp_path / "music"
    path.write_bytes(b"")
    disk = FakeDisk(10**12)

    lines = _refused_as_unknown(db, _ledger(db, path, disk), caplog)

    assert lines == ["storage free space unreadable (not a folder)"]
    assert disk.paths == []


def test_a_reader_error_that_is_not_an_oserror_still_escapes(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    disk = FakeDisk(10**12)
    disk.error = RuntimeError("not a disk question")

    with pytest.raises(RuntimeError):
        _ledger(db, library_dir, disk).reserve(
            owner_id=db.owner_id, purpose=CONVERSION, nbytes=1, subject_ref="1"
        )
    assert _rows(db) == []


@pytest.mark.parametrize("free", [10, None])
def test_a_refusal_message_never_names_a_path(
    db: OwnedTestDatabase, library_dir: Path, free: int | None
) -> None:
    disk = FakeDisk(free or 0)
    if free is None:
        disk.error = OSError(5, "I/O error", str(library_dir))
    ledger = _ledger(db, library_dir, disk)

    with pytest.raises(InsufficientStorage) as refused:
        ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=10**6, subject_ref="1")

    assert str(library_dir) not in str(refused.value)
    assert refused.value.message and str(library_dir) not in refused.value.message


def test_check_applies_the_same_rule_and_stores_nothing(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000), floor=100)
    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=600, subject_ref="1")

    ledger.check(owner_id=db.owner_id, purpose=CONVERSION, nbytes=300)
    with pytest.raises(InsufficientStorage) as refused:
        ledger.check(owner_id=db.owner_id, purpose=CONVERSION, nbytes=301)

    assert refused.value.available == 300
    assert len(_rows(db)) == 1


@pytest.mark.parametrize("owner", [ANY_OWNER, None, True, "1"])
def test_a_reservation_needs_a_real_owner(
    db: OwnedTestDatabase, library_dir: Path, owner: object
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000))

    with pytest.raises(TypeError):
        ledger.reserve(
            # Reason: the owner is not a real owner on purpose.
            owner_id=owner,  # pyright: ignore[reportArgumentType]
            purpose=CONVERSION,
            nbytes=1,
            subject_ref="1",
        )
    assert _rows(db) == []


@pytest.mark.parametrize("nbytes", [-1, 1.5, True, None])
def test_a_reservation_size_must_be_a_non_negative_int(
    db: OwnedTestDatabase, library_dir: Path, nbytes: bool | int | float | None
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000))

    with pytest.raises((TypeError, ValueError)):
        ledger.reserve(
            owner_id=db.owner_id,
            purpose=CONVERSION,
            # Reason: the size is not a valid size on purpose.
            nbytes=nbytes,  # pyright: ignore[reportArgumentType]
            subject_ref="1",
        )
    assert _rows(db) == []


def test_an_unregistered_purpose_is_refused(db: OwnedTestDatabase, library_dir: Path) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000))

    with pytest.raises(ValueError):
        ledger.reserve(owner_id=db.owner_id, purpose="no_such_purpose", nbytes=1, subject_ref="1")
    assert _rows(db) == []


def test_the_floor_setting_defaults_to_256_mib() -> None:
    from app.config import Settings

    assert Settings.model_fields["storage_free_space_floor_bytes"].default == 256 * 1024**2


# --- two reservers on independent connections -------------------------------------------


def test_free_space_is_read_while_the_ledger_holds_the_database_write_lock(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    """Deterministic half of the race proof: at the moment the reserver reads
    free space, no other connection can start a write, so nobody can insert a
    reservation between this reserver's sum and its own insert."""
    disk = FakeDisk(1000)
    probes = []

    def probe() -> None:
        other = sqlite3.connect(db.context.database_path, timeout=0)
        try:
            other.execute("BEGIN IMMEDIATE")
            other.execute("ROLLBACK")
            probes.append("free")
        except sqlite3.OperationalError as e:
            probes.append("locked" if "locked" in str(e) else str(e))
        finally:
            other.close()

    disk.on_read = probe
    ledger = _ledger(db, library_dir, disk, floor=0)

    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=10, subject_ref="1")

    assert probes == ["locked"]


def test_two_reservers_on_independent_connections_cannot_both_spend_the_same_bytes(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    import threading

    second_db = OwnedTestDatabase(db.context)  # its own connections, no shared Python lock
    a_inside, go = threading.Event(), threading.Event()
    disk_a, disk_b = FakeDisk(1000), FakeDisk(1000)

    def hold() -> None:
        a_inside.set()
        assert go.wait(10)

    disk_a.on_read = hold
    ledger_a = _ledger(db, library_dir, disk_a, floor=0)
    ledger_b = _ledger(second_db, library_dir, disk_b, floor=0, boot_id=BOOT)
    outcomes = {}

    def run(name: str, ledger: StorageLedger, owner: int) -> None:
        try:
            ledger.reserve(owner_id=owner, purpose=CONVERSION, nbytes=600, subject_ref=name)
            outcomes[name] = "reserved"
        except InsufficientStorage:
            outcomes[name] = "refused"

    a = threading.Thread(target=run, args=("a", ledger_a, db.owner_id))
    a.start()
    assert a_inside.wait(10)
    b = threading.Thread(target=run, args=("b", ledger_b, db.owner_id))
    b.start()
    go.set()
    a.join(10)
    b.join(10)

    assert sorted(outcomes.values()) == ["refused", "reserved"]
    assert outcomes["a"] == "reserved"  # a held the lock first
    assert [r[4] for r in _rows(db)] == [600]


# --- the staged quotas are gone: the user's own limit takes their place ------------------

BIG_DISK = 10**12


def _other_user(db: OwnedTestDatabase, name: str = "other") -> int:
    conn = sqlite3.connect(db.context.database_path)
    try:
        with conn:
            user_id = conn.execute(
                "INSERT INTO users (username, username_key, password_hash, library_folder, "
                "created_at) VALUES (?, ?, 'h', ?, 0)",
                (name, name, name),
            ).lastrowid
        assert user_id is not None
        return user_id
    finally:
        conn.close()


def _counted(ledger: StorageLedger, owner_id: int, nbytes: int, subject_ref: str) -> int:
    from app.core.storage_purposes import UPLOAD_RECEIVE

    return ledger.reserve(
        owner_id=owner_id, purpose=UPLOAD_RECEIVE, nbytes=nbytes, subject_ref=subject_ref
    )


def test_a_users_limit_holds_at_the_exact_boundary(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(BIG_DISK), floor=0, limit=500)
    _counted(ledger, db.owner_id, 300, "a")

    with pytest.raises(StorageLimitExceeded) as refused:
        _counted(ledger, db.owner_id, 201, "b")
    assert (
        refused.value.code,
        refused.value.needed,
        refused.value.available,
        refused.value.limit,
    ) == (
        "storage_limit_exceeded",
        201,
        200,
        500,
    )

    _counted(ledger, db.owner_id, 200, "b")
    assert [r[4] for r in _rows(db)] == [300, 200]


def test_another_users_bytes_never_count_against_my_limit_or_show_in_my_error(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    other = _other_user(db)
    ledger = _ledger(db, library_dir, FakeDisk(BIG_DISK), floor=0, limit=500)
    _counted(ledger, other, 450, "o")

    _counted(ledger, db.owner_id, 400, "m")
    with pytest.raises(StorageLimitExceeded) as refused:
        _counted(ledger, db.owner_id, 101, "n")

    # My own numbers only: 500 - 400, never the other user's 450.
    assert (refused.value.code, refused.value.available, refused.value.limit) == (
        "storage_limit_exceeded",
        100,
        500,
    )
    assert "450" not in str(refused.value) and "450" not in refused.value.message


def test_no_server_wide_total_refuses_and_the_staged_quota_codes_are_never_produced(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    other = _other_user(db)
    ledger = _ledger(db, library_dir, FakeDisk(BIG_DISK), floor=0, limit=1000)
    codes = set()
    for owner in (other, db.owner_id):
        _counted(ledger, owner, 1000, f"full-{owner}")
        for nbytes in (1, 10**6):
            try:
                _counted(ledger, owner, nbytes, "more")
            except InsufficientStorage as exc:
                codes.add(exc.code)
    # Each user filled only their own limit: neither refused the other.
    assert codes == {"storage_limit_exceeded"}

    tight = _ledger(db, library_dir, FakeDisk(10), floor=0, limit=1)
    for owner, nbytes in ((db.owner_id, 5), (db.owner_id, 50), (other, 50)):
        try:
            _counted(tight, owner, nbytes, "x")
        except InsufficientStorage as exc:
            codes.add(exc.code)
    assert not codes & {"user_staged_quota_exceeded", "staged_quota_exceeded"}


def test_a_conversion_counts_against_free_space_but_never_against_the_limit(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(2000), floor=100, limit=500)
    ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=1000, subject_ref="7")

    # The limit is untouched by the conversion: the full 500 is still mine...
    _counted(ledger, db.owner_id, 500, "a")
    # ...but free space is shared: 2000 - 1000 - 500 - 100 floor = 400 left.
    with pytest.raises(InsufficientStorage) as refused:
        ledger.reserve(owner_id=db.owner_id, purpose=CONVERSION, nbytes=401, subject_ref="8")
    assert (refused.value.code, refused.value.available) == ("insufficient_storage", 400)


def test_counted_reservations_count_against_free_space_and_the_floor(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000), floor=100, limit=10_000)
    _counted(ledger, db.owner_id, 800, "a")

    with pytest.raises(InsufficientStorage) as refused:
        _counted(ledger, db.owner_id, 101, "b")
    assert (refused.value.code, refused.value.available) == ("insufficient_storage", 100)


def test_a_reservation_takes_no_quota_any_more(db: OwnedTestDatabase, library_dir: Path) -> None:
    from app.core.storage_purposes import UPLOAD_RECEIVE

    ledger = _ledger(db, library_dir, FakeDisk(BIG_DISK))

    with pytest.raises(TypeError):
        ledger.reserve(
            owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=1, subject_ref="a", quota=object()
        )
    with pytest.raises(TypeError):
        ledger.check(owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=1, quota=object())
    assert _rows(db) == []
    from app.services import storage_ledger

    assert not hasattr(storage_ledger, "StagedQuota")


def test_check_applies_the_limit_rule_too(db: OwnedTestDatabase, library_dir: Path) -> None:
    from app.core.storage_purposes import UPLOAD_RECEIVE

    ledger = _ledger(db, library_dir, FakeDisk(BIG_DISK), floor=0, limit=500)
    _counted(ledger, db.owner_id, 500, "a")

    with pytest.raises(InsufficientStorage) as refused:
        ledger.check(owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=1)
    assert refused.value.code == "storage_limit_exceeded"


def test_a_name_outside_the_purposes_list_is_refused_however_often_it_is_tried(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _ledger(db, library_dir, FakeDisk(1000))

    for _ in range(2):
        with pytest.raises(ValueError):
            ledger.check(owner_id=db.owner_id, purpose="test_twice", nbytes=1)


@pytest.mark.parametrize("boot_id", [None, ""])
def test_a_ledger_needs_a_boot_id_so_every_reservation_it_takes_is_leased(
    db: OwnedTestDatabase, library_dir: Path, boot_id: str | None
) -> None:
    """A ledger without a boot id would write unleased rows that
    look durable and that the startup reconcile never releases."""
    with pytest.raises(ValueError):
        StorageLedger(
            db,
            path=library_dir,
            floor_bytes=0,
            # Reason: the boot id is missing on purpose.
            boot_id=boot_id,  # pyright: ignore[reportArgumentType]
            default_limit_bytes=None,
            disk_usage=FakeDisk(1),
        )


def test_the_purposes_list_names_exactly_the_purposes_the_schema_allows(
    db: OwnedTestDatabase,
) -> None:
    import re

    from app.core import storage_purposes

    all_purposes = getattr(storage_purposes, "ALL_PURPOSES", None)
    conn = sqlite3.connect(db.context.database_path)
    try:
        (ddl,) = conn.execute(
            "SELECT sql FROM sqlite_master WHERE name = 'storage_reservations'"
        ).fetchone()
    finally:
        conn.close()
    allowed = re.search(r"purpose\s+TEXT NOT NULL CHECK \(purpose IN \(([^)]*)\)\)", ddl)

    assert allowed is not None
    assert all_purposes is not None, "storage_purposes names no ALL_PURPOSES"
    assert set(all_purposes) == set(re.findall(r"'([a-z_]+)'", allowed.group(1)))
    assert len(all_purposes) == 8


# --- the two constants decide what counts for the owner and what is on disk ---------------


def test_the_two_constants_name_only_purposes_of_the_list() -> None:
    from app.core import storage_purposes

    names = (
        storage_purposes.CONVERSION,
        storage_purposes.UPLOAD_RECEIVE,
        storage_purposes.UPLOAD_SOURCE,
        storage_purposes.UPLOAD_WORK_RESERVE,
        storage_purposes.UPLOAD_WORK,
        storage_purposes.UPLOAD_EXPAND,
        storage_purposes.IMPORT_UNPACK,
    )
    for name in names:
        assert name in storage_purposes.ALL_PURPOSES, name
    assert set(storage_purposes.COUNTED_FOR_OWNER) <= set(storage_purposes.ALL_PURPOSES)
    assert set(storage_purposes.ON_DISK) <= set(storage_purposes.ALL_PURPOSES)
    assert set(storage_purposes.COUNTED_FOR_OWNER) == {
        "upload_receive",
        "upload_source",
        "upload_expand",
    }
    assert set(storage_purposes.ON_DISK) == {"upload_source", "upload_work"}


def test_a_name_outside_the_list_neither_counts_for_the_owner_nor_is_on_disk() -> None:
    from app.core import storage_purposes

    assert "test_brand_new" not in storage_purposes.ALL_PURPOSES
    assert "test_brand_new" not in storage_purposes.COUNTED_FOR_OWNER
    assert "test_brand_new" not in storage_purposes.ON_DISK


# --- the user's own storage limit at admission ---------------------------------------------


def _limited(
    db: OwnedTestDatabase,
    library_dir: Path,
    *,
    default: int | None = None,
    disk: FakeDisk | None = None,
) -> StorageLedger:
    return StorageLedger(
        db,
        path=library_dir,
        floor_bytes=0,
        boot_id=BOOT,
        default_limit_bytes=default,
        disk_usage=disk or FakeDisk(BIG_DISK),
    )


def _unknown_tracks(db: OwnedTestDatabase, owner_id: int, count: int) -> None:
    conn = sqlite3.connect(db.context.database_path)
    try:
        with conn:
            conn.executemany(
                "INSERT INTO tracks (uuid_id, file_path, file_path_fold, file_folder_fold, "
                "file_size, owner_id) VALUES (?, ?, ?, ?, NULL, ?)",
                [
                    (
                        f"nosize-{owner_id}-{i}",
                        f"/n/{owner_id}/{i}.flac",
                        f"/n/{owner_id}/{i}.flac",
                        f"/n/{owner_id}",
                        owner_id,
                    )
                    for i in range(count)
                ],
            )
    finally:
        conn.close()


def _receive(
    ledger: StorageLedger, owner_id: int, nbytes: int, **kwargs: Unpack[_ReserveExtras]
) -> int:
    return ledger.reserve(
        owner_id=owner_id,
        purpose=UPLOAD_RECEIVE,
        nbytes=nbytes,
        subject_ref="r",
        **kwargs,
    )


def test_a_users_own_limit_admits_up_to_it_and_refuses_one_byte_more(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    fill_user(db, owner_id=db.owner_id, tracks=3, reservations=1, size=100)
    set_storage_limit(db, db.owner_id, 1000)
    ledger = _limited(db, library_dir, default=10**9)

    with pytest.raises(StorageLimitExceeded) as refused:
        _receive(ledger, db.owner_id, 601)
    _receive(ledger, db.owner_id, 600)

    err = refused.value
    assert err.code == "storage_limit_exceeded"
    assert (err.needed, err.available, err.limit, err.used, err.sizes_unknown) == (
        601,
        600,
        1000,
        400,
        0,
    )
    with pytest.raises(InsufficientStorage):
        _receive(ledger, db.owner_id, 1)


def test_while_sizes_are_unknown_the_limit_is_checked_against_the_known_bytes(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    fill_user(db, owner_id=db.owner_id, tracks=2, size=100)
    _unknown_tracks(db, db.owner_id, 3)
    set_storage_limit(db, db.owner_id, 500)
    ledger = _limited(db, library_dir)

    with pytest.raises(StorageLimitExceeded) as refused:
        _receive(ledger, db.owner_id, 301)
    _receive(ledger, db.owner_id, 300)

    assert (refused.value.used, refused.value.sizes_unknown) == (200, 3)


def test_none_means_no_limit_even_with_a_default(db: OwnedTestDatabase, library_dir: Path) -> None:
    fill_user(db, owner_id=db.owner_id, tracks=2, size=100)
    _unknown_tracks(db, db.owner_id, 1)
    set_storage_limit(db, db.owner_id, "none")
    ledger = _limited(db, library_dir, default=200)

    _receive(ledger, db.owner_id, 10**9)


def test_without_a_row_the_constructors_default_applies(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    fill_user(db, owner_id=db.owner_id, tracks=2, size=100)
    _unknown_tracks(db, db.owner_id, 2)
    ledger = _limited(db, library_dir, default=500)

    with pytest.raises(StorageLimitExceeded) as refused:
        _receive(ledger, db.owner_id, 301)
    _receive(ledger, db.owner_id, 300)

    assert (refused.value.limit, refused.value.sizes_unknown) == (500, 2)


def test_without_a_row_and_without_a_default_nothing_is_refused_for_the_limit(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    fill_user(db, owner_id=db.owner_id, tracks=2, size=100)
    ledger = _limited(db, library_dir, default=None)

    _receive(ledger, db.owner_id, 10**9)


def test_the_master_admin_has_a_limit_like_anyone(db: OwnedTestDatabase, library_dir: Path) -> None:
    conn = sqlite3.connect(db.context.database_path)
    try:
        with conn:
            conn.execute(
                "UPDATE users SET is_admin = 1, is_master_admin = 1 WHERE id = ?", (db.owner_id,)
            )
    finally:
        conn.close()
    fill_user(db, owner_id=db.owner_id, tracks=1, size=100)
    _unknown_tracks(db, db.owner_id, 1)
    ledger = _limited(db, library_dir, default=300)

    with pytest.raises(InsufficientStorage):
        _receive(ledger, db.owner_id, 201)
    _receive(ledger, db.owner_id, 200)

    set_storage_limit(db, db.owner_id, 350)
    with pytest.raises(InsufficientStorage):
        _receive(ledger, db.owner_id, 51)
    _receive(ledger, db.owner_id, 50)


def test_another_users_bytes_never_count_toward_my_limit(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    other = _other_user(db)
    fill_user(db, owner_id=other, tracks=5, reservations=5, size=1000)
    ledger = _limited(db, library_dir, default=500)

    _receive(ledger, db.owner_id, 500)


def test_two_racing_counted_reservations_cannot_both_pass_the_limit(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    import threading

    second_db = OwnedTestDatabase(db.context)
    a_inside, go = threading.Event(), threading.Event()
    disk_a, disk_b = FakeDisk(BIG_DISK), FakeDisk(BIG_DISK)

    def hold() -> None:
        a_inside.set()
        assert go.wait(10)

    disk_a.on_read = hold
    ledger_a = _limited(db, library_dir, default=1000, disk=disk_a)
    ledger_b = _limited(second_db, library_dir, default=1000, disk=disk_b)
    outcomes = {}

    def run(name: str, ledger: StorageLedger) -> None:
        try:
            _receive(ledger, db.owner_id, 600)
            outcomes[name] = "reserved"
        except InsufficientStorage as exc:
            outcomes[name] = exc.code

    a = threading.Thread(target=run, args=("a", ledger_a))
    a.start()
    assert a_inside.wait(10)
    b = threading.Thread(target=run, args=("b", ledger_b))
    b.start()
    go.set()
    a.join(10)
    b.join(10)

    assert outcomes == {"a": "reserved", "b": "storage_limit_exceeded"}
    assert [r[4] for r in _rows(db)] == [600]


def test_a_credit_is_subtracted_once_from_the_owners_bytes(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    fill_user(db, owner_id=db.owner_id, tracks=1, size=100)
    ledger = _limited(db, library_dir, default=1000)
    _receive(ledger, db.owner_id, 400)  # the bytes the next reservation replaces

    with pytest.raises(StorageLimitExceeded) as refused:
        ledger.reserve(
            owner_id=db.owner_id,
            purpose=UPLOAD_SOURCE,
            nbytes=10,
            subject_ref="s",
            counts=901,
            credit=400,
        )
    ledger.reserve(
        owner_id=db.owner_id,
        purpose=UPLOAD_SOURCE,
        nbytes=10,
        subject_ref="s",
        counts=900,
        credit=400,
    )

    assert refused.value.used == 100
    assert refused.value.available == 900


def test_counts_decide_the_admission_and_not_the_reserved_bytes(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    ledger = _limited(db, library_dir, default=100)

    _receive(ledger, db.owner_id, 10**6, counts=100)
    with pytest.raises(InsufficientStorage):
        _receive(ledger, db.owner_id, 1, counts=1)
    _receive(ledger, db.owner_id, 10**6, counts=0)


@pytest.mark.parametrize("purpose", [UPLOAD_WORK_RESERVE, UPLOAD_WORK, CONVERSION, IMPORT_UNPACK])
def test_a_purpose_that_does_not_count_is_never_refused_for_the_limit(
    db: OwnedTestDatabase, library_dir: Path, purpose: str
) -> None:
    assert purpose not in COUNTED_FOR_OWNER
    fill_user(db, owner_id=db.owner_id, tracks=3, size=100)
    set_storage_limit(db, db.owner_id, 1)
    ledger = _limited(db, library_dir, default=1)

    ledger.reserve(owner_id=db.owner_id, purpose=purpose, nbytes=10**6, subject_ref="x")
    ledger.check(owner_id=db.owner_id, purpose=purpose, nbytes=10**6)


def test_check_applies_the_limit_and_stores_nothing(
    db: OwnedTestDatabase, library_dir: Path
) -> None:
    fill_user(db, owner_id=db.owner_id, tracks=1, size=100)
    ledger = _limited(db, library_dir, default=300)

    ledger.check(owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=200)
    with pytest.raises(InsufficientStorage) as refused:
        ledger.check(owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=201)
    ledger.check(owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=10, counts=101, credit=1)

    assert refused.value.code == "storage_limit_exceeded"
    assert _rows(db) == []


def test_the_default_limit_is_a_required_keyword(db: OwnedTestDatabase, library_dir: Path) -> None:
    with pytest.raises(TypeError):
        StorageLedger(db, path=library_dir, floor_bytes=0, boot_id=BOOT, disk_usage=FakeDisk(1))

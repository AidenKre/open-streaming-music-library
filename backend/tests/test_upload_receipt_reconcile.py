"""Restart reconcile of ``receiving`` rows.

No transfer survives a restart, so every ``receiving`` row found at startup
belongs to a dead process. If the item's complete source exists with the
allocated length and digest (the process died after the rename, before the
commit), the item advances to ``validating`` and keeps its staged bytes on
the quota. Otherwise the owned partial is removed and the item returns to
``allocated`` with ``upload_interrupted``. A filename is never trusted: the
source is re-hashed. The step runs before the reservation reconcile, is
non-fatal and idempotent.
"""

import hashlib
import uuid
from collections.abc import Callable, Iterator, Sequence
from contextlib import contextmanager
from pathlib import Path
from types import ModuleType, SimpleNamespace
from typing import NoReturn

import pytest
from fastapi.testclient import TestClient

from app.database.database import Database
from app.services.startup_recovery import StartupStep
from tests.conftest import ConfigureApp, bearer, log_in
from tests.database_fixtures import plain_database
from tests.owned_database import add_test_user
from tests.sqlite_helpers import SqlParams, sql_rows, sqlite_error

DEAD = "boot-of-a-killed-server"


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def uid(n: int, space: int = 5) -> str:
    return str(uuid.UUID(int=(0xC0DE << 96) + (space << 64) + n, version=4))


CONTENTS = [b"first complete file", b"second file, partial", b"third: wrong bytes!", b"fourth one"]
BATCH = uid(0, space=6)


class Server:
    """Start, stop and restart one app over the same directories."""

    db_path: Path
    owner: int
    root: Path
    items: list[str]
    main: ModuleType

    def __init__(self, configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch) -> None:
        self.configure_app = configure_app
        self.monkeypatch = monkeypatch
        self.captured: list[list[StartupStep]] = []

    def start(self, capture: bool = False) -> TestClient:
        main = self.configure_app(encoders={"aac"})
        if capture:
            real_run = main.run_startup_recovery

            def capture_run(steps: Sequence[StartupStep]) -> None:
                self.captured.append(list(steps))
                return real_run(steps)

            self.monkeypatch.setattr(main, "run_startup_recovery", capture_run)
        self.main = main
        return TestClient(main.app)


@pytest.fixture
def world(configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch) -> Server:
    """One batch of four allocated items, then the server stops."""
    server = Server(configure_app, monkeypatch)
    with server.start() as client:
        client.headers.update(bearer(log_in(client)["token"]))
        items = [
            {
                "item_uuid": uid(i + 1),
                "filename": f"{i}.flac",
                "byte_length": len(c),
                "sha256": sha(c),
            }
            for i, c in enumerate(CONTENTS)
        ]
        r = client.post("/tracks/uploads", json={"batch_uuid": BATCH, "items": items})
        assert r.status_code == 201, r.text
        server.db_path = client.app.state.database.context.database_path
        server.owner = client.app.state.admin_user_id
        server.root = Path(client.app.state.settings.music_library_dir).resolve() / ".uploads"
    server.items = [i["item_uuid"] for i in items]
    return server


@pytest.fixture(scope="module")
def allocated_image(tmp_path_factory: pytest.TempPathFactory) -> tuple[bytes, int]:
    """The main file of a database holding the owner's one batch of four
    allocated items, built once (through the database's own allocation) and
    closed, so that the file alone is the whole image."""
    from app.models.uploads import AllocationItem, AllocationRequest

    folder = tmp_path_factory.mktemp("allocated-image")
    database = plain_database(folder)
    owner = add_test_user(database, "uploader")
    items = [
        AllocationItem(
            item_uuid=uid(i + 1), filename=f"{i}.flac", byte_length=len(c), sha256=sha(c)
        )
        for i, c in enumerate(CONTENTS)
    ]
    request = AllocationRequest(batch_uuid=BATCH, items=items)
    assert database.allocate_upload_batch(
        request,
        owner_id=owner,
        now=1,
        admit=lambda totals: None,
        default_limit_bytes=None,
    )
    path = folder / "db.sqlite"
    rows = sql_rows(
        path, "SELECT item_uuid, state, source_path, part_path FROM upload_items ORDER BY item_uuid"
    )
    assert rows == [(uid(i + 1), "allocated", None, None) for i in range(4)]
    database.close()
    log = Path(str(path) + "-wal")
    assert not log.exists() or log.stat().st_size == 0
    image = path.read_bytes()
    assert str(folder).encode() not in image
    return image, owner


@pytest.fixture
def receipt_world(allocated_image: tuple[bytes, int], tmp_path: Path) -> SimpleNamespace:
    """The allocated batch, copied into a database of this test's own, with
    its own uploads folder; no server is started."""
    image, owner = allocated_image
    db_path = tmp_path / "receipt.sqlite"
    db_path.write_bytes(image)
    root = tmp_path / ".uploads"
    root.mkdir()
    return SimpleNamespace(
        db_path=db_path,
        owner=owner,
        root=root.resolve(),
        items=[uid(i + 1) for i in range(4)],
    )


def sql(server: SimpleNamespace | Server, statement: str, params: SqlParams = ()) -> list[tuple]:
    return sql_rows(server.db_path, statement, params)


def item_dir(server: SimpleNamespace | Server, item_uuid: str) -> Path:
    return server.root / str(server.owner) / BATCH / item_uuid


def died_while_receiving(
    server: SimpleNamespace | Server,
    n: int,
    *,
    part: bytes | None = b"",
    source: bytes | None = None,
    reservation: bool = True,
) -> Path:
    """Leave item n as a killed server would: receiving, leased by a dead
    boot, its part path recorded, the part (and maybe the source) on disk."""
    it = server.items[n]
    folder = item_dir(server, it)
    folder.mkdir(parents=True, exist_ok=True)
    part_path = folder / f"{uuid.uuid4()}.part"
    if part is not None:
        part_path.write_bytes(part)
    if source is not None:
        (folder / "source").write_bytes(source)
    sql(
        server,
        "UPDATE upload_items SET state = 'receiving', lease_boot_id = ?, part_path = ?, "
        "received_bytes = ? WHERE item_uuid = ?",
        (DEAD, str(part_path), len(part or b""), it),
    )
    if reservation:
        sql(
            server,
            "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, "
            "bytes, lease_boot_id, created_at) VALUES (?, 'upload_receive', ?, ?, ?, 1)",
            (server.owner, it, len(CONTENTS[n]), DEAD),
        )
    return part_path


def item(server: SimpleNamespace | Server, n: int) -> dict[str, str | int | None]:
    [row] = sql(
        server,
        "SELECT state, error_code, error_retryable, received_bytes, received_sha256, part_path, "
        "source_path, lease_boot_id FROM upload_items WHERE item_uuid = ?",
        (server.items[n],),
    )
    return dict(
        zip(
            (
                "state",
                "error_code",
                "error_retryable",
                "received_bytes",
                "received_sha256",
                "part_path",
                "source_path",
                "lease_boot_id",
            ),
            row,
            strict=False,
        )
    )


def reservations(server: SimpleNamespace | Server) -> list[tuple]:
    return sql(
        server,
        "SELECT purpose, subject_ref, bytes, lease_boot_id FROM storage_reservations ORDER BY id",
    )


def files(server: SimpleNamespace | Server) -> list[str]:
    return sorted(str(p.relative_to(server.root)) for p in server.root.rglob("*") if p.is_file())


# ── receiving rows ──────────────────────────────────────────────────────────


def test_a_complete_source_left_by_a_dead_transfer_advances_to_validating(
    receipt_world: SimpleNamespace,
) -> None:
    died_while_receiving(receipt_world, 0, part=None, source=CONTENTS[0])

    reconcile(receipt_world)

    source = item_dir(receipt_world, receipt_world.items[0]) / "source"
    assert item(receipt_world, 0) == {
        "state": "validating",
        "error_code": None,
        "error_retryable": None,
        "received_bytes": len(CONTENTS[0]),
        "received_sha256": sha(CONTENTS[0]),
        "part_path": None,
        "source_path": str(source),
        "lease_boot_id": None,
    }
    assert source.read_bytes() == CONTENTS[0]
    # Its bytes stay on the quota as a durable on-disk row.
    assert reservations(receipt_world) == [
        ("upload_source", receipt_world.items[0], len(CONTENTS[0]), None)
    ]


def test_a_complete_source_whose_reservation_is_gone_gets_its_quota_row_back(
    receipt_world: SimpleNamespace,
) -> None:
    died_while_receiving(receipt_world, 0, part=None, source=CONTENTS[0], reservation=False)

    reconcile(receipt_world)

    assert item(receipt_world, 0)["state"] == "validating"
    assert reservations(receipt_world) == [
        ("upload_source", receipt_world.items[0], len(CONTENTS[0]), None)
    ]


def test_a_partial_transfer_is_removed_and_the_item_returns_to_allocated(
    receipt_world: SimpleNamespace,
) -> None:
    part = died_while_receiving(receipt_world, 1, part=CONTENTS[1][:7])

    reconcile(receipt_world)

    row = item(receipt_world, 1)
    assert (row["state"], row["error_code"], row["error_retryable"]) == (
        "allocated",
        "upload_interrupted",
        1,
    )
    assert (row["received_bytes"], row["part_path"], row["source_path"], row["lease_boot_id"]) == (
        0,
        None,
        None,
        None,
    )
    assert not part.exists()
    assert files(receipt_world) == []
    assert reservations(receipt_world) == []


@pytest.mark.parametrize(
    "source",
    [b"x" * len(CONTENTS[2]), CONTENTS[2][:-1], CONTENTS[2] + b"!"],
    ids=["same-length-other-bytes", "short", "long"],
)
def test_a_source_that_is_not_the_allocated_bytes_is_never_trusted(
    receipt_world: SimpleNamespace, source: bytes
) -> None:
    died_while_receiving(receipt_world, 2, part=None, source=source)

    reconcile(receipt_world)

    row = item(receipt_world, 2)
    assert (row["state"], row["error_code"], row["source_path"]) == (
        "allocated",
        "upload_interrupted",
        None,
    )
    assert files(receipt_world) == []
    assert reservations(receipt_world) == []


def test_after_a_restart_the_interrupted_item_takes_a_complete_resend(world: Server) -> None:
    from tests.upload_stream import put

    died_while_receiving(world, 1, part=CONTENTS[1][:3])

    with world.start() as client:
        client.headers.update(bearer(log_in(client)["token"]))
        sent = put(client, world.items[1], [CONTENTS[1]])

    assert sent.status == 200, sent.body
    assert item(world, 1)["state"] == "validating"


# ── leftovers of a cancel race, and the received files' quota rows ──────────


def test_a_cancelled_items_leftover_part_and_source_are_removed(
    receipt_world: SimpleNamespace,
) -> None:
    """DELETE won while the transfer was finishing and the server then died
    before the transfer's own cleanup: the item is cancelled but still names
    its part."""
    part = died_while_receiving(
        receipt_world, 3, part=b"four", source=CONTENTS[3], reservation=False
    )
    sql(
        receipt_world,
        "UPDATE upload_items SET state = 'cancelled', cancel_requested = 1 WHERE item_uuid = ?",
        (receipt_world.items[3],),
    )

    reconcile(receipt_world)

    row = item(receipt_world, 3)
    assert (row["state"], row["part_path"], row["lease_boot_id"]) == ("cancelled", None, None)
    assert not part.exists()
    assert files(receipt_world) == []


def _staged(world: SimpleNamespace, n: int, *, state: str, source: bool = True) -> None:
    it = world.items[n]
    path = item_dir(world, it) / "source"
    if source:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(CONTENTS[n])
    error = "x" if state == "failed" else None
    sql(
        world,
        "UPDATE upload_items SET state = ?, source_path = ?, error_code = ? WHERE item_uuid = ?",
        (state, str(path), error, it),
    )
    sql(
        world,
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, lease_boot_id, "
        "created_at) VALUES (?, 'upload_source', ?, ?, NULL, 1)",
        (world.owner, it, len(CONTENTS[n])),
    )


def test_a_received_files_quota_row_stays_while_its_item_holds_the_source(
    receipt_world: SimpleNamespace,
) -> None:
    _staged(receipt_world, 0, state="validating")
    _staged(receipt_world, 1, state="failed")

    reconcile(receipt_world)

    assert reservations(receipt_world) == [
        ("upload_source", receipt_world.items[0], len(CONTENTS[0]), None),
        ("upload_source", receipt_world.items[1], len(CONTENTS[1]), None),
    ]


def test_a_quota_row_whose_item_no_longer_holds_its_source_is_released(
    receipt_world: SimpleNamespace,
) -> None:
    # A cancelled item's row goes only once its file is gone.
    # The reconcile alone: a whole start also runs the janitor, which removes the
    # expired item's file and releases its row itself.
    _staged(receipt_world, 0, state="cancelled", source=False)
    _staged(receipt_world, 1, state="validating", source=False)  # the file is gone
    _staged(receipt_world, 2, state="expired")  # ended, but its file is still there
    sql(
        receipt_world,
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, lease_boot_id, "
        "created_at) VALUES (?, 'upload_source', ?, 5, NULL, 1)",
        (receipt_world.owner, uid(77)),
    )
    _staged(receipt_world, 3, state="validating")

    reconcile(receipt_world)

    assert reservations(receipt_world) == [
        ("upload_source", receipt_world.items[2], len(CONTENTS[2]), None),
        ("upload_source", receipt_world.items[3], len(CONTENTS[3]), None),
    ]


@pytest.mark.parametrize("where", ["outside the uploads tree", "another owner's folder"])
def test_an_ended_items_source_recorded_outside_its_owners_folder_keeps_no_quota_row(
    receipt_world: SimpleNamespace, tmp_path: Path, where: str
) -> None:
    """An ended item's recorded source is counted only while it is a file in
    the item's own owner's folder, as for an item that still holds it: a path
    anywhere else is not this upload's, and the file there is never touched."""
    elsewhere = (
        tmp_path / "precious.flac"
        if where == "outside the uploads tree"
        else receipt_world.root / str(receipt_world.owner + 1000) / BATCH / "source"
    )
    elsewhere.parent.mkdir(parents=True, exist_ok=True)
    elsewhere.write_bytes(b"keep me")
    _staged(receipt_world, 2, state="expired", source=False)
    sql(
        receipt_world,
        "UPDATE upload_items SET source_path = ? WHERE item_uuid = ?",
        (str(elsewhere), receipt_world.items[2]),
    )
    _staged(receipt_world, 3, state="expired")  # its own source, still on disk: stays counted

    reconcile(receipt_world)

    assert reservations(receipt_world) == [
        ("upload_source", receipt_world.items[3], len(CONTENTS[3]), None)
    ]
    assert elsewhere.read_bytes() == b"keep me"


def test_a_recorded_path_outside_the_uploads_tree_is_never_touched(
    receipt_world: SimpleNamespace, tmp_path: Path
) -> None:
    """A tampered or corrupt row cannot make the reconcile delete elsewhere."""
    outside = tmp_path / "precious.part"
    outside.write_bytes(b"keep me")
    died_while_receiving(receipt_world, 1, part=b"x")
    sql(
        receipt_world,
        "UPDATE upload_items SET part_path = ? WHERE item_uuid = ?",
        (str(outside), receipt_world.items[1]),
    )

    reconcile(receipt_world)

    assert outside.read_bytes() == b"keep me"
    assert item(receipt_world, 1)["state"] == "allocated"


def test_a_recorded_path_in_another_owners_folder_is_never_touched(
    receipt_world: SimpleNamespace,
) -> None:
    """A path is trusted only inside its owner's folder: a corrupt row of this
    owner naming a part under another owner's folder never removes that file."""
    theirs = receipt_world.root / str(receipt_world.owner + 1000) / BATCH / "x.part"
    theirs.parent.mkdir(parents=True)
    theirs.write_bytes(b"keep me")
    died_while_receiving(receipt_world, 1, part=b"x")
    sql(
        receipt_world,
        "UPDATE upload_items SET part_path = ? WHERE item_uuid = ?",
        (str(theirs), receipt_world.items[1]),
    )

    reconcile(receipt_world)

    assert theirs.read_bytes() == b"keep me"


# ── the registry step ───────────────────────────────────────────────────────


def test_the_receipt_reconcile_is_a_non_fatal_step_right_before_the_reservation_reconcile(
    world: Server,
) -> None:
    with world.start(capture=True):
        pass

    [steps] = world.captured
    assert [(s.name, s.fatal) for s in steps][-7:] == [
        ("upload receipts", False),
        ("upload validation", False),
        ("deletion jobs", False),
        ("batch edits", False),
        ("storage reservations", False),
        ("upload janitor", False),
        ("deletion janitor", False),
    ]


def test_the_step_runs_twice_with_the_same_result(world: Server) -> None:
    died_while_receiving(world, 0, part=None, source=CONTENTS[0])
    died_while_receiving(world, 1, part=CONTENTS[1][:5])

    with world.start(capture=True):
        first = ([item(world, n) for n in range(4)], reservations(world), files(world))
        [steps] = world.captured
        [step] = [s for s in steps if s.name == "upload receipts"]
        step.fn()
        second = ([item(world, n) for n in range(4)], reservations(world), files(world))

    assert first == second
    assert first[0][0]["state"] == "validating" and first[0][1]["state"] == "allocated"


def test_a_failing_receipt_reconcile_does_not_stop_startup(
    world: Server, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services import upload_receipt

    def boom(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    monkeypatch.setattr(upload_receipt, "reconcile_upload_receipts", boom)

    with world.start() as client:
        assert client.get("/").status_code == 200


# ── leftovers that cannot be removed ────────────────────────────────────────

import os  # noqa: E402


def test_r1_1_a_leftover_that_cannot_be_removed_stays_recorded_for_the_next_start(
    receipt_world: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    part = died_while_receiving(receipt_world, 3, part=b"four", reservation=False)
    sql(
        receipt_world,
        "UPDATE upload_items SET state = 'cancelled', cancel_requested = 1 WHERE item_uuid = ?",
        (receipt_world.items[3],),
    )
    with monkeypatch.context() as refused:
        _refuse(refused, part)
        reconcile(receipt_world)
        assert item(receipt_world, 3)["part_path"] == str(part) and part.exists()

    reconcile(receipt_world)

    assert item(receipt_world, 3)["part_path"] is None and not part.exists()


def test_r1_1_a_dead_partial_that_cannot_be_removed_fails_the_item_and_stays_recorded(
    receipt_world: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    part = died_while_receiving(receipt_world, 1, part=CONTENTS[1][:5])
    with monkeypatch.context() as refused:
        _refuse(refused, part)
        reconcile(receipt_world)
        row = item(receipt_world, 1)
        assert (row["state"], row["error_code"], row["part_path"]) == (
            "failed",
            "upload_cleanup_failed",
            str(part),
        )

    reconcile(receipt_world)

    assert item(receipt_world, 1)["part_path"] is None and not part.exists()


@pytest.mark.requires_chmod_denial
def test_r1_5_an_unreadable_source_is_not_trusted_and_does_not_stall_the_row(world: Server) -> None:
    died_while_receiving(world, 0, part=None, source=CONTENTS[0])
    source = item_dir(world, world.items[0]) / "source"
    os.chmod(source, 0)

    with world.start():
        pass

    row = item(world, 0)
    assert (row["state"], row["error_code"], row["source_path"]) == (
        "allocated",
        "upload_interrupted",
        None,
    )
    assert not source.exists()
    assert reservations(world) == []


# ── the reconcile alone (no other start-up step runs) ───────────────────────


def reconcile(server: SimpleNamespace) -> int:
    """``reconcile_upload_receipts`` by itself, as a new boot's first start-up
    step runs it: the janitor and the reservation reconcile do not run."""
    from app.services.upload_receipt import reconcile_upload_receipts

    return reconcile_upload_receipts(_database(server), server.root, boot_id="boot-of-this-start")


def test_a_dead_transfers_source_that_cannot_be_removed_keeps_the_item_and_its_quota_row(
    receipt_world: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The part goes, but the fixed-name source, which is not the allocated
    bytes, cannot be removed: the item is not returned to ``allocated``; it
    fails recording the source (the file on disk), its ``upload_receive`` row
    stays counted, and a janitor pass that can remove the source removes the
    file and then the row."""
    from app.services.upload_janitor import UploadJanitor
    from app.services.upload_receipt import ReceiptFiles

    part = died_while_receiving(receipt_world, 2, part=b"xy", source=b"not the allocated bytes")
    source = item_dir(receipt_world, receipt_world.items[2]) / "source"
    real = ReceiptFiles.remove

    def refuse_source(self: ReceiptFiles, path: Path) -> None:
        if Path(path) == source:
            raise PermissionError("busy")
        return real(self, path)

    monkeypatch.setattr(ReceiptFiles, "remove", refuse_source)

    reconcile(receipt_world)

    row = item(receipt_world, 2)
    assert (row["state"], row["error_code"], row["part_path"]) == (
        "failed",
        "upload_cleanup_failed",
        str(source),
    )
    assert not part.exists() and source.exists()
    held = [("upload_receive", receipt_world.items[2], len(CONTENTS[2]), None)]
    assert reservations(receipt_world) == held
    assert _counted(receipt_world) == (len(CONTENTS[2]), len(CONTENTS[2]))

    monkeypatch.undo()
    UploadJanitor(
        _database(receipt_world),
        uploads_root=receipt_world.root,
        music_library_dir=receipt_world.root.parent,
        cover_art=None,
        clock=lambda: 2_000_000_000,
    ).run_once()

    assert not source.exists() and item(receipt_world, 2)["part_path"] is None
    assert reservations(receipt_world) == []
    assert _counted(receipt_world) == (0, 0)


# ── a leftover part stays counted until its file is gone ────────────────────


def _database(server: SimpleNamespace) -> Database:
    from app.database import Database, DatabaseContext
    from tests.schema_fixtures import INIT_SQL

    return Database(DatabaseContext(database_path=Path(server.db_path), init_sql_path=INIT_SQL))


def _counted(server: SimpleNamespace) -> tuple[int | None, int]:
    """The owner's ``waiting`` and what the free-disk headroom subtracts."""

    database = _database(server)
    waiting = database.owner_usage(owner_id=server.owner, default_limit_bytes=None).counted
    reserved = database.storage_totals(owner_id=server.owner).reserved
    return waiting, reserved


def _record_leftover(server: SimpleNamespace, n: int, how: str) -> Path:
    """Item n's transfer died leaving a part that could not be removed, recorded
    through ``how``: the receipt's own end, or the start-up reconcile's."""
    part = died_while_receiving(server, n, part=CONTENTS[n][:4])
    database = _database(server)
    if how == "end_upload_receipt":
        assert database.end_upload_receipt(
            server.items[n],
            owner_id=server.owner,
            boot_id=DEAD,
            part_path=str(part),
            to_state="failed",
            error_code="upload_cleanup_failed",
            error_message="x",
            error_retryable=False,
            now=1,
            keep_part=True,
        )
    else:
        assert database.fail_dead_upload_receipt(
            owner_id=server.owner,
            item_uuid=server.items[n],
            boot_id="boot-of-this-start",
            error_code="upload_cleanup_failed",
            error_message="x",
            now=1,
        )
    return part


def _refuse(monkeypatch: pytest.MonkeyPatch, path: Path) -> None:
    from app.services.upload_receipt import ReceiptFiles

    real = ReceiptFiles.remove

    def refuse(self: ReceiptFiles, target: Path) -> None:
        if Path(target) == path:
            raise PermissionError("busy")
        return real(self, target)

    monkeypatch.setattr(ReceiptFiles, "remove", refuse)


@pytest.mark.parametrize("how", ["end_upload_receipt", "fail_dead_upload_receipt"])
def test_a_leftover_part_stays_counted_through_two_restarts_until_its_file_is_gone(
    receipt_world: SimpleNamespace, monkeypatch: pytest.MonkeyPatch, how: str
) -> None:
    part = _record_leftover(receipt_world, 1, how)
    held = [("upload_receive", receipt_world.items[1], len(CONTENTS[1]), None)]
    assert reservations(receipt_world) == held

    with monkeypatch.context() as refused:
        _refuse(refused, part)
        for _ in range(2):
            reconcile(receipt_world)
            assert part.exists() and item(receipt_world, 1)["part_path"] == str(part)
            assert reservations(receipt_world) == held
            assert _counted(receipt_world) == (len(CONTENTS[1]), len(CONTENTS[1]))

    reconcile(receipt_world)

    assert not part.exists() and item(receipt_world, 1)["part_path"] is None
    assert reservations(receipt_world) == []
    assert _counted(receipt_world) == (0, 0)


def test_when_the_janitor_removes_a_leftover_part_its_reservation_goes_with_the_path(
    receipt_world: SimpleNamespace,
) -> None:
    """The item was cancelled while its transfer ended: the receipt's end keeps
    the part it could not remove, the janitor removes it later."""
    from app.services.upload_janitor import UploadJanitor

    part = died_while_receiving(receipt_world, 3, part=b"four")
    sql(
        receipt_world,
        "UPDATE upload_items SET state = 'cancelled', cancel_requested = 1 WHERE item_uuid = ?",
        (receipt_world.items[3],),
    )
    database = _database(receipt_world)
    assert not database.end_upload_receipt(
        receipt_world.items[3],
        owner_id=receipt_world.owner,
        boot_id=DEAD,
        part_path=str(part),
        to_state="failed",
        error_code="upload_cleanup_failed",
        error_message="x",
        error_retryable=False,
        now=1,
        keep_part=True,
    )
    assert item(receipt_world, 3)["part_path"] == str(part)
    assert reservations(receipt_world) == [
        ("upload_receive", receipt_world.items[3], len(CONTENTS[3]), None)
    ]

    UploadJanitor(
        database,
        uploads_root=receipt_world.root,
        music_library_dir=receipt_world.root.parent,
        cover_art=None,
        clock=lambda: 2_000_000_000,
    ).run_once()

    assert not part.exists() and item(receipt_world, 3)["part_path"] is None
    assert reservations(receipt_world) == []


def test_a_renamed_source_that_cannot_be_removed_stays_recorded_and_counted_until_it_is_gone(
    receipt_world: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The part was already renamed to the source when the item was cancelled,
    so the receipt cannot commit, and the source cannot be removed: the row
    records the source (the file on disk), and its bytes stay counted until a
    janitor pass removes it."""
    import anyio

    from app.library import Library
    from app.services.upload_janitor import UploadJanitor
    from app.services.upload_receipt import ReceiptFiles, ReceiptRuntime, _Receipt

    part = died_while_receiving(receipt_world, 3, part=None)
    source = item_dir(receipt_world, receipt_world.items[3]) / "source"
    source.write_bytes(CONTENTS[3])
    sql(
        receipt_world,
        "UPDATE upload_items SET state = 'cancelled', cancel_requested = 1 WHERE item_uuid = ?",
        (receipt_world.items[3],),
    )
    database = _database(receipt_world)
    runtime = ReceiptRuntime(
        ledger=None,
        slots=None,
        tokens=None,
        uploads_root=receipt_world.root,
        boot_id=DEAD,
        files=ReceiptFiles(),
    )
    receipt = _Receipt(
        runtime, Library(database, receipt_world.owner), receipt_world.items[3], now=1
    )
    receipt.claimed = True
    receipt.part = part
    receipt.source = source
    receipt.source_created = True
    _refuse(monkeypatch, source)

    anyio.run(receipt.finish)

    held = [("upload_receive", receipt_world.items[3], len(CONTENTS[3]), None)]
    assert source.exists() and item(receipt_world, 3)["part_path"] == str(source)
    assert reservations(receipt_world) == held
    assert _counted(receipt_world) == (len(CONTENTS[3]), len(CONTENTS[3]))

    janitor = UploadJanitor(
        database,
        uploads_root=receipt_world.root,
        music_library_dir=receipt_world.root.parent,
        cover_art=None,
        clock=lambda: 2_000_000_000,
    )
    janitor.run_once()
    assert source.exists() and item(receipt_world, 3)["part_path"] == str(source)
    assert reservations(receipt_world) == held

    monkeypatch.undo()
    janitor.run_once()

    assert not source.exists() and item(receipt_world, 3)["part_path"] is None
    assert reservations(receipt_world) == []
    assert _counted(receipt_world) == (0, 0)


# ── a source that cannot be inspected stays counted ─────────────────────────


def _lstat_answering(
    monkeypatch: pytest.MonkeyPatch, path: Path, error: PermissionError | FileNotFoundError
) -> None:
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


def test_a_live_items_source_that_cannot_be_inspected_stays_counted(
    receipt_world: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    _staged(receipt_world, 0, state="review_ready")
    source = item_dir(receipt_world, receipt_world.items[0]) / "source"
    _lstat_answering(monkeypatch, source, PermissionError("not readable now"))

    reconcile(receipt_world)

    assert reservations(receipt_world) == [
        ("upload_source", receipt_world.items[0], len(CONTENTS[0]), None),
    ]


def test_a_live_items_source_that_is_missing_is_released(
    receipt_world: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    _staged(receipt_world, 0, state="review_ready")
    source = item_dir(receipt_world, receipt_world.items[0]) / "source"
    _lstat_answering(monkeypatch, source, FileNotFoundError("gone"))

    reconcile(receipt_world)

    assert reservations(receipt_world) == []


def test_a_live_items_source_that_is_not_a_regular_file_is_released(
    receipt_world: SimpleNamespace,
) -> None:
    _staged(receipt_world, 0, state="review_ready", source=False)
    source = item_dir(receipt_world, receipt_world.items[0]) / "source"
    source.mkdir(parents=True)

    reconcile(receipt_world)

    assert reservations(receipt_world) == []


# ── the uploads folder is not mounted ───────────────────────────────────────


@contextmanager
def _uploads_away(server: SimpleNamespace) -> Iterator[None]:
    """An empty uploads folder, as a start makes it in an empty mount point."""
    aside = server.root.parent / "aside"
    server.root.rename(aside)
    server.root.mkdir()
    yield
    server.root.rmdir()
    aside.rename(server.root)


def test_a_waiting_upload_counts_through_a_start_without_the_music_disk(
    receipt_world: SimpleNamespace,
) -> None:
    """So does what an ended upload left, even when it is no regular file."""
    _staged(receipt_world, 0, state="review_ready")
    _staged(receipt_world, 1, state="cancelled", source=False)
    source, leftover = (item_dir(receipt_world, it) / "source" for it in receipt_world.items[:2])
    leftover.mkdir(parents=True)
    size = len(CONTENTS[0])
    before = reservations(receipt_world)
    assert len(before) == 2

    with _uploads_away(receipt_world):
        reconcile(receipt_world)
        assert reservations(receipt_world) == before
        assert _counted(receipt_world)[0] == size + len(CONTENTS[1])

    reconcile(receipt_world)
    assert source.read_bytes() == CONTENTS[0]
    assert reservations(receipt_world) == before

    source.unlink()  # its folder is there: now it is gone
    reconcile(receipt_world)
    assert reservations(receipt_world) == before[1:]
    assert _counted(receipt_world)[0] == len(CONTENTS[1])


def test_a_transfer_cut_short_is_settled_only_with_the_music_disk_there(
    receipt_world: SimpleNamespace,
) -> None:
    part = died_while_receiving(receipt_world, 0, source=CONTENTS[0])
    before = (item(receipt_world, 0), reservations(receipt_world))

    with _uploads_away(receipt_world):
        assert reconcile(receipt_world) == 0
        assert (item(receipt_world, 0), reservations(receipt_world)) == before

    reconcile(receipt_world)

    assert item(receipt_world, 0)["state"] == "validating"
    assert not part.exists()
    assert reservations(receipt_world) == [
        ("upload_source", receipt_world.items[0], len(CONTENTS[0]), None)
    ]

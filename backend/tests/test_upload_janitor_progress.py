"""An explicit retry and an accepted commit are meaningful progress and renew
``progress_at``; reading an item, its batch or a batch list never does, so a
polled item still expires on time."""

import logging
import types
import uuid
from pathlib import Path
from typing import NoReturn

import pytest

from app.database.database import Database
from app.services import upload_janitor
from app.services.storage_ledger import UPLOAD_SOURCE
from app.services.upload_janitor import UploadJanitor
from app.services.upload_receipt import ReceiptFiles
from tests.conftest import AppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.manual_clock import ManualClock
from tests.upload_validation_fixtures import (
    FakeProbe,
    detected,
    item_row,
    make_worker,
    source_rows,
    stage_item,
)

DAY = 86_400
T0 = 1_900_000_000


@pytest.fixture
def clock() -> ManualClock:
    return ManualClock(now=T0)


@pytest.fixture
def env(app_client: AppClient, clock: ManualClock) -> tuple[AppClient, Database, Path, int]:
    from app.routers.uploads import upload_clock

    app_client.app.dependency_overrides[upload_clock] = lambda: clock.now
    app_client.app.state.upload_commit_worker = None
    app_client.app.state.upload_validation_worker = None
    db = app_client.app.state.database
    root = app_client.app.state.upload_receipt.uploads_root
    root.mkdir(parents=True, exist_ok=True)
    return app_client, db, root, app_client.app.state.admin_user_id


def ready(db: Database, root: Path, owner: int) -> dict:
    staged = stage_item(db, root, owner_id=owner, progress_at=T0)
    assert make_worker(db, root, probe=FakeProbe(detected())).process_one() == "review_ready"
    sql(
        db, "UPDATE upload_items SET progress_at = ? WHERE item_uuid = ?", (T0, staged["item_uuid"])
    )
    return staged


def janitor(client: AppClient, root: Path, now: int) -> UploadJanitor:
    return UploadJanitor(
        client.app.state.database,
        uploads_root=root,
        music_library_dir=root.parent,
        cover_art=None,
        clock=lambda: now,
    )


def test_polling_does_not_renew_expiry(
    env: tuple[AppClient, Database, Path, int], clock: ManualClock
) -> None:
    client, db, root, owner = env
    staged = ready(db, root, owner)

    for day in range(1, 7):
        clock.now = T0 + day * DAY
        assert client.get(f"/tracks/uploads/items/{staged['item_uuid']}").status_code == 200
        assert client.get(f"/tracks/uploads/{staged['batch_uuid']}").status_code == 200
        assert client.get(f"/tracks/uploads/{staged['batch_uuid']}/items").status_code == 200
        assert client.get("/tracks/uploads").status_code == 200

    assert item_row(db, staged)["progress_at"] == T0
    janitor(client, root, T0 + 7 * DAY).run_once()
    assert item_row(db, staged)["state"] == "expired"


def test_an_accepted_commit_renews_progress(
    env: tuple[AppClient, Database, Path, int], clock: ManualClock
) -> None:
    client, db, root, owner = env
    staged = ready(db, root, owner)
    clock.now = T0 + 5 * DAY

    response = client.post(
        f"/tracks/uploads/items/{staged['item_uuid']}/commit",
        json={
            "operation_uuid": str(uuid.uuid4()),
            "base_review_version": 0,
            "edits": {},
            "write_tags": False,
            "acknowledged_duplicates": {"library_tracks": [], "staged_items": []},
        },
    )

    assert response.status_code == 202, response.text
    assert item_row(db, staged)["progress_at"] == T0 + 5 * DAY


@pytest.mark.parametrize("state", ["duplicate_conflict", "failed"])
def test_a_retry_renews_progress(
    env: tuple[AppClient, Database, Path, int], clock: ManualClock, state: str
) -> None:
    client, db, root, owner = env
    staged = ready(db, root, owner)
    extra = ", error_code = 'x', error_retryable = 1" if state == "failed" else ""
    sql(
        db,
        f"UPDATE upload_items SET state = ?{extra} WHERE item_uuid = ?",
        (state, staged["item_uuid"]),
    )
    clock.now = T0 + 6 * DAY

    response = client.post(
        f"/tracks/uploads/items/{staged['item_uuid']}/retry", json={"expected_review_version": 0}
    )

    assert response.status_code == 200, response.text
    assert item_row(db, staged)["progress_at"] == T0 + 6 * DAY
    janitor(client, root, T0 + 7 * DAY).run_once()
    assert item_row(db, staged)["state"] != "expired"


def test_a_refused_retry_does_not_renew_progress(
    env: tuple[AppClient, Database, Path, int], clock: ManualClock
) -> None:
    client, db, root, owner = env
    staged = ready(db, root, owner)
    clock.now = T0 + 6 * DAY

    response = client.post(
        f"/tracks/uploads/items/{staged['item_uuid']}/retry", json={"expected_review_version": 0}
    )

    assert response.status_code == 409
    assert item_row(db, staged)["progress_at"] == T0


HOUR = 3_600
LOGGER = "uvicorn.error"


def ended_with_stage(db: Database, root: Path, owner: int) -> dict:
    return stage_item(db, root, owner_id=owner, progress_at=T0, state="cancelled")


def ended_without_stage(db: Database, root: Path, owner: int) -> dict:
    """An ended item that records no file, in a batch that aged out of retention."""
    return stage_item(
        db, root, owner_id=owner, progress_at=T0, state="cancelled", record_source=False
    )


def test_a_staged_row_takes_the_given_columns_and_may_record_no_source(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    root = tmp_path / ".uploads"
    recorded = stage_item(db, root, state="cancelled", part_path=str(root / "part"), updated_at=T0)
    unrecorded = stage_item(db, root, state="cancelled", record_source=False)

    row = item_row(db, recorded)
    assert (row["state"], row["part_path"], row["updated_at"], row["source_path"]) == (
        "cancelled",
        str(root / "part"),
        T0,
        str(recorded["source"]),
    )
    assert source_rows(db, recorded) == [{"purpose": UPLOAD_SOURCE, "bytes": len(b"audio-A")}]
    row = item_row(db, unrecorded)
    assert (row["state"], row["part_path"], row["updated_at"], row["source_path"]) == (
        "cancelled",
        None,
        100,
        None,
    )
    assert source_rows(db, unrecorded) == []
    assert unrecorded["source"].read_bytes() == b"audio-A"
    with pytest.raises(ValueError):
        stage_item(db, root, review_version=3)


def operator_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    """The janitor's lines that are about files and batches left behind, not one row's failure."""
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == LOGGER
        and "upload janitor" not in r.getMessage()
        and "removal failed" not in r.getMessage()
    ]


def test_the_janitor_tells_the_operator_once_a_day_what_it_could_not_give_back(
    env: tuple[AppClient, Database, Path, int],
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    _client, db, root, owner = env
    first = ended_with_stage(db, root, owner)
    second = ended_with_stage(db, root, owner)
    ended_without_stage(db, root, owner)
    clock = ManualClock(now=T0 + 40 * DAY)
    janitor_ = UploadJanitor(
        db, uploads_root=root, music_library_dir=root.parent, cover_art=None, clock=clock
    )

    def refuse(self: ReceiptFiles, path: object) -> NoReturn:
        raise OSError("refused")

    monkeypatch.setattr(ReceiptFiles, "remove", refuse)

    def refuse_rmtree(path: object) -> NoReturn:
        raise OSError("refused")

    monkeypatch.setattr(upload_janitor, "shutil", types.SimpleNamespace(rmtree=refuse_rmtree))
    caplog.set_level(logging.INFO, logger=LOGGER)

    for _ in range(3):
        janitor_.run_once()
        clock.advance(HOUR)
    assert operator_lines(caplog) == [
        "2 staged upload files could not be removed; they still count toward storage. "
        "1 finished upload batch could not be cleared. Both are tried again every hour."
    ]
    assert str(root) not in caplog.text.replace("refused", "")
    assert first["item_uuid"] not in "".join(operator_lines(caplog))

    caplog.clear()
    clock.advance(DAY)
    janitor_.run_once()
    assert len(operator_lines(caplog)) == 1

    caplog.clear()
    monkeypatch.undo()
    caplog.set_level(logging.INFO, logger=LOGGER)
    clock.advance(HOUR)
    janitor_.run_once()
    janitor_.run_once()
    assert operator_lines(caplog) == [
        (
            "The staged upload files and upload batches that could not be cleaned up earlier "
            "are cleaned up now."
        )
    ]
    assert item_row(db, second)["source_path"] is None


def test_the_janitor_line_names_only_the_part_that_is_stuck(
    env: tuple[AppClient, Database, Path, int],
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    client, db, root, owner = env
    ended_with_stage(db, root, owner)
    janitor_ = janitor(client, root, T0 + 40 * DAY)

    def refuse(self: ReceiptFiles, path: object) -> NoReturn:
        raise OSError("refused")

    monkeypatch.setattr(ReceiptFiles, "remove", refuse)
    caplog.set_level(logging.INFO, logger=LOGGER)
    janitor_.run_once()
    assert operator_lines(caplog) == [
        (
            "1 staged upload file could not be removed; it still counts toward storage and is "
            "tried again every hour."
        )
    ]


def test_the_janitor_line_states_the_configured_interval(
    env: tuple[AppClient, Database, Path, int],
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    _client, db, root, owner = env
    ended_with_stage(db, root, owner)
    janitor_ = UploadJanitor(
        db,
        uploads_root=root,
        music_library_dir=root.parent,
        cover_art=None,
        clock=lambda: T0 + 40 * DAY,
        interval_s=6 * HOUR,
    )

    def refuse(self: ReceiptFiles, path: object) -> NoReturn:
        raise OSError("refused")

    monkeypatch.setattr(ReceiptFiles, "remove", refuse)
    caplog.set_level(logging.INFO, logger=LOGGER)
    janitor_.run_once()
    lines = operator_lines(caplog)
    assert len(lines) == 1
    assert "every 6 hours" in lines[0]
    assert "every hour" not in lines[0]


def test_the_interval_is_worded_as_hours_minutes_or_seconds() -> None:
    words = {
        3_600: "every hour",
        7_200: "every 2 hours",
        60: "every minute",
        300: "every 5 minutes",
        5_400: "every 90 minutes",
        45: "every 45 seconds",
        1: "every second",
    }
    for interval_s, expected in words.items():
        assert expected in upload_janitor._stuck_line(1, 1, interval_s)
        assert expected in upload_janitor._stuck_line(1, 0, interval_s)
        assert expected in upload_janitor._stuck_line(0, 1, interval_s)

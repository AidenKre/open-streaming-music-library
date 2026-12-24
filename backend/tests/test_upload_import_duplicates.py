"""An upload that also imports what the library already has (``import_duplicates``):
the allocation field, the decision at the check, and the commit's two guards. Every
track with the file's audio counts as seen by the person: the file becomes a second
track and the pair is kept in Possible duplicates."""

from collections.abc import Callable
from functools import partial
from pathlib import Path

import pytest

from app.core.fast_upload import ExactMatchTags, FastDecision
from app.core.upload_states import HoldReason
from app.services.storage_ledger import UPLOAD_RECEIVE, InsufficientStorage, StorageLedger
from app.services.upload_validation import decide_fast_upload
from tests.conftest import AppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.sqlite_helpers import sql_rows
from tests.test_uploads_api import allocate, batch, item, snapshot
from tests.upload_commit_fixtures import (
    BOOT,
    FreeSpace,
    import_without_review,
    make_commit_worker,
)
from tests.upload_publish_fixtures import library_track, make_publisher, track_row
from tests.upload_test_fixtures import BatchFlags
from tests.upload_validation_fixtures import item_row, make_worker, stage_item

SONG = b"nine byte"  # 9 bytes: the size of each copy

# ── the allocation field ───────────────────────────────────────────────────


def test_the_field_is_stored_on_the_batch_and_every_item(client: AppClient) -> None:
    body = batch([item(1), item(2)], auto_import=True, import_duplicates=True)

    assert allocate(client, body).status_code == 201

    assert sql_rows(client, "SELECT import_duplicates FROM upload_batches") == [(1,)]
    assert sql_rows(client, "SELECT import_duplicates FROM upload_items") == [(1,), (1,)]


def test_an_import_without_review_leaves_the_field_off(client: AppClient) -> None:
    assert allocate(client, batch([item(1)], auto_import=True)).status_code == 201

    assert sql_rows(client, "SELECT import_duplicates FROM upload_batches") == [(0,)]
    assert sql_rows(client, "SELECT import_duplicates FROM upload_items") == [(0,)]


@pytest.mark.parametrize(
    "flags",
    [{"import_duplicates": True}, {"import_duplicates": True, "auto_import": False}],
    ids=["absent", "false"],
)
def test_the_field_without_import_without_review_is_refused(
    client: AppClient, flags: BatchFlags
) -> None:
    response = allocate(client, batch([item(1)], **flags))

    assert response.status_code == 422, response.text
    [error] = response.json()["detail"]
    assert "import_duplicates needs auto_import" in error["msg"]
    assert snapshot(client) == ([], [], [])


@pytest.mark.parametrize(
    ("first", "again"),
    [
        ({"auto_import": True}, {"auto_import": True, "import_duplicates": False}),
        ({"auto_import": True, "import_duplicates": False}, {"auto_import": True}),
        ({}, {"import_duplicates": False}),
        (
            {"auto_import": True, "import_duplicates": True},
            {"auto_import": True, "import_duplicates": True},
        ),
    ],
    ids=["absent-then-false", "false-then-absent", "false-without-auto-import", "true-twice"],
)
def test_a_resend_with_the_same_value_answers_the_stored_batch(
    client: AppClient, first: BatchFlags, again: BatchFlags
) -> None:
    created = allocate(client, batch([item(1)], **first))
    stored = snapshot(client)

    replay = allocate(client, batch([item(1)], **again))

    assert (created.status_code, replay.status_code) == (201, 200)
    assert replay.json() == created.json()
    assert snapshot(client) == stored


@pytest.mark.parametrize(
    ("first", "again"),
    [
        ({"auto_import": True}, {"auto_import": True, "import_duplicates": True}),
        ({"auto_import": True, "import_duplicates": True}, {"auto_import": True}),
        (
            {"auto_import": True, "import_duplicates": True},
            {"auto_import": True, "import_duplicates": False},
        ),
    ],
    ids=["absent-then-true", "true-then-absent", "true-then-false"],
)
def test_another_value_for_the_same_batch_is_the_existing_conflict(
    client: AppClient, first: BatchFlags, again: BatchFlags
) -> None:
    assert allocate(client, batch([item(1)], **first)).status_code == 201
    stored = snapshot(client)

    response = allocate(client, batch([item(1)], **again))

    assert response.status_code == 409, response.text
    assert response.json()["detail"]["error"] == "operation_conflict"
    assert snapshot(client) == stored


# ── the decision at the check ──────────────────────────────────────────────


def _decide(
    *,
    import_duplicates: bool,
    copies: tuple[ExactMatchTags, ...] = (),
    title: str | None = "Song",
    exact_state: str = "current",
    report_ok: bool = True,
    extension: str | None = "flac",
) -> FastDecision:
    return decide_fast_upload(
        exact_matches=copies,
        detected_tags={"title": title, "artist": "Artist", "album": "Album"},
        exact_state=exact_state,
        report_ok=report_ok,
        extension=extension,
        import_duplicates=import_duplicates,
    )


def test_a_copy_with_the_same_or_other_tags_is_imported_only_with_the_field() -> None:
    same = ExactMatchTags(track_uuid="t2", title="Song", artist="Artist", album="Album")
    other = ExactMatchTags(track_uuid="t1", title="Other", artist="Artist", album="Album")

    for copies in ((same,), (other,), (other, same)):
        assert _decide(import_duplicates=True, copies=copies) == FastDecision("commit")
    assert _decide(import_duplicates=False, copies=(same,)) == FastDecision("skip", track_uuid="t2")
    assert _decide(import_duplicates=False, copies=(other,)) == FastDecision(
        "hold", hold_reason=HoldReason.SAME_AUDIO_OTHER_TAGS
    )


@pytest.mark.parametrize("import_duplicates", [True, False], ids=["with", "without"])
def test_missing_tags_or_an_incomplete_check_hold_the_file_with_the_field_or_without(
    import_duplicates: bool,
) -> None:
    # With the field a copy with the file's own tags is there too: it must not decide.
    untitled, titled = (), ()
    if import_duplicates:
        untitled = (ExactMatchTags(track_uuid="t1", title=None, artist="Artist", album="Album"),)
        titled = (ExactMatchTags(track_uuid="t2", title="Song", artist="Artist", album="Album"),)
    decide = partial(_decide, import_duplicates=import_duplicates)
    needs_tags = FastDecision("hold", hold_reason=HoldReason.NEEDS_TAGS)
    incomplete = FastDecision("hold", hold_reason=HoldReason.CHECK_INCOMPLETE)

    assert decide(copies=untitled, title=None) == needs_tags
    assert decide(copies=titled, exact_state="failed") == incomplete
    assert decide(copies=titled, report_ok=False) == incomplete
    assert decide(copies=titled, extension=None) == incomplete


# ── from the check to the library ──────────────────────────────────────────


def _library_copy(db: OwnedTestDatabase, music: Path, *, title: str = "Airbag") -> str:
    """A 9-byte library track with ``SONG``'s audio; by default also with its tags."""
    track = library_track(db, music, SONG)
    sql(
        db,
        "UPDATE trackmetadata SET title = ?, artist = 'Radiohead', album = 'OK Computer'"
        " WHERE uuid_id = ?",
        (title, track),
    )
    sql(db, "UPDATE tracks SET file_size = 9 WHERE uuid_id = ?", (track,))
    return track


def _staged(db: OwnedTestDatabase, music: Path, *, import_duplicates: bool = True) -> dict:
    staged = stage_item(db, music / ".uploads", content=SONG)
    return import_without_review(db, staged, import_duplicates=import_duplicates)


def _check(db: OwnedTestDatabase, music: Path) -> object:
    return make_worker(db, music / ".uploads").process_one()


def _import(
    db: OwnedTestDatabase, music: Path, seam: Callable[[str], None] | None = None
) -> object:
    publisher = make_publisher(db, music, seam=seam)
    return make_commit_worker(db, music, after_prepared=publisher).process_one()


def _pairs(db: OwnedTestDatabase, status: str) -> set[frozenset[str]]:
    rows = db.list_duplicate_candidates(status=status, after=None, limit=100)
    return {frozenset((row["uuid_a"], row["uuid_b"])) for row in rows}


def _imported_track(db: OwnedTestDatabase, staged: dict) -> str:
    row = item_row(db, staged)
    assert (row["state"], row["source_path"], row["conflict_track_uuids"]) == (
        "imported",
        None,
        None,
    )
    assert not staged["source"].exists()
    return row["result_track_uuid"]


def test_the_same_file_is_a_second_track_with_the_field_and_skipped_without_it(
    db: OwnedTestDatabase, music: Path
) -> None:
    track = _library_copy(db, music)
    skipped = _staged(db, music, import_duplicates=False)
    assert _check(db, music) == "duplicate"
    assert item_row(db, skipped)["result_track_uuid"] == track

    wanted = _staged(db, music)
    assert _check(db, music) == "committing"
    assert _import(db, music) == "imported"

    second = _imported_track(db, wanted)
    assert second != track
    assert {row["uuid_id"] for row in sql(db, "SELECT uuid_id FROM tracks")} == {track, second}
    row = track_row(db, second)
    assert row is not None
    assert Path(row["file_path"]).read_bytes() == SONG
    assert _pairs(db, "open") == set()
    assert _pairs(db, "dismissed") == {frozenset((track, second))}


def test_the_storage_limit_counts_the_second_file(db: OwnedTestDatabase, music: Path) -> None:
    _library_copy(db, music)
    _staged(db, music)
    assert _check(db, music) == "committing"
    assert _import(db, music) == "imported"
    ledger = StorageLedger(
        db,
        path=music,
        floor_bytes=0,
        boot_id=BOOT,
        default_limit_bytes=20,
        disk_usage=FreeSpace(),
    )

    ledger.check(owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=2)
    with pytest.raises(InsufficientStorage) as refused:
        ledger.check(owner_id=db.owner_id, purpose=UPLOAD_RECEIVE, nbytes=3)

    assert (refused.value.code, refused.value.available) == ("storage_limit_exceeded", 2)


@pytest.mark.parametrize("title", ["Airbag", "Lucky"], ids=["same tags", "other tags"])
@pytest.mark.parametrize("moved", [False, True], ids=["before the move", "after the move"])
def test_a_copy_that_arrives_after_the_check_does_not_stop_the_import(
    db: OwnedTestDatabase, music: Path, moved: bool, title: str
) -> None:
    staged = _staged(db, music)
    assert _check(db, music) == "committing"
    arrived: list[str] = []

    def arrive(point: str) -> None:
        if point == "before_insert_commit" and not arrived:
            arrived.append(_library_copy(db, music, title=title))

    if not moved:
        arrive("before_insert_commit")

    assert _import(db, music, arrive) == "imported"

    second = _imported_track(db, staged)
    assert _pairs(db, "open") == set()
    assert _pairs(db, "dismissed") == {frozenset((arrived[0], second))}


def test_each_further_copy_is_imported_and_kept_beside_every_earlier_one(
    db: OwnedTestDatabase, music: Path
) -> None:
    wanted = [_staged(db, music) for _ in range(4)]
    for _ in wanted:
        assert _check(db, music) == "committing"

    kept: set[frozenset[str]] = set()
    for count in range(1, 5):
        before = {row["uuid_id"] for row in sql(db, "SELECT uuid_id FROM tracks")}
        assert _import(db, music) == "imported"
        [new] = {row["uuid_id"] for row in sql(db, "SELECT uuid_id FROM tracks")} - before
        kept |= {frozenset((old, new)) for old in before}
        assert len(before) == count - 1
        assert _pairs(db, "open") == set()
        assert _pairs(db, "dismissed") == kept
    paths = {row["file_path"] for row in sql(db, "SELECT file_path FROM tracks")}
    assert len(paths) == 4
    assert all(Path(path).read_bytes() == SONG for path in paths)

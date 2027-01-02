"""The server's decision for a file of an Import without review upload: skip,
hold for review with a reason, or import at once."""

import hashlib
import json
import logging
import sqlite3
from collections.abc import Callable, Iterable, Mapping, Sequence
from pathlib import Path
from typing import Any, NoReturn, Unpack

import pytest

from app.core.auto_import import AutoImportDecision, ExactMatchTags
from app.core.upload_check import UploadCheckResult
from app.core.upload_states import HoldReason
from app.database import core
from app.database.core import _track_search_text
from app.models.uploads import AllocationRequest
from app.services import upload_validation
from app.services.audio_identity import AudioIdentity, ExactUnavailable
from app.services.auto_import import decide_auto_import
from app.services.duplicate_detection import (
    DuplicateMatch,
    DuplicateReport,
    LayerCoverage,
    StagedRef,
    TrackRef,
)
from app.services.identity_reasons import REASON_INTERNAL_ERROR
from app.services.storage_ledger import UPLOAD_SOURCE
from app.services.upload_check import check_result
from app.services.upload_janitor import UploadJanitor
from app.services.upload_receipt import ReceiptFiles
from app.services.upload_validation import (
    UploadValidationWorker,
    staged_identity_columns,
)
from tests.database_fixtures import OwnedTestDatabase
from tests.fingerprint_fixtures import fp_track, noisy, pin_matcher_settings
from tests.identity_worker_fixtures import add_track, sql
from tests.owned_database import add_test_user
from tests.pending_deletion import mark_pending_deletion
from tests.rows import must
from tests.upload_validation_fixtures import (
    BOOT,
    FINGERPRINTER,
    VARIED,
    FakeCompute,
    FakeProbe,
    ProbeKwargs,
    StageFields,
    detected,
    exact_for,
    item_row,
    make_worker,
    new_uuid,
    report_of,
    stage_item,
)
from tests.upload_zip_fixtures import Entry, children_of, stage_zip, zip_worker

TAGS = {"title": "Song", "artist": "Artist", "album": "Album", "album_artist": None}


def match(
    track_uuid: str = "t1",
    title: str | None = "Song",
    artist: str | None = "Artist",
    album: str | None = "Album",
) -> ExactMatchTags:
    return ExactMatchTags(track_uuid=track_uuid, title=title, artist=artist, album=album)


def decide(
    *,
    exact_matches: Iterable[ExactMatchTags] = (),
    tags: Mapping[str, str | None] | None = TAGS,
    exact_state: str = "current",
    report_ok: bool = True,
    extension: str | None = "flac",
) -> AutoImportDecision:
    return decide_auto_import(
        exact_matches=list(exact_matches),
        detected_tags=tags,
        exact_state=exact_state,
        report_ok=report_ok,
        extension=extension,
        import_duplicates=False,
    )


def hold(reason: HoldReason) -> AutoImportDecision:
    return AutoImportDecision("hold", hold_reason=reason)


def test_everything_in_order_is_committed_at_once() -> None:
    assert decide() == AutoImportDecision("commit")


def test_same_audio_with_the_same_tags_is_skipped_with_that_track() -> None:
    assert decide(exact_matches=[match("lib-1")]) == AutoImportDecision("skip", track_uuid="lib-1")


def test_tags_match_by_the_shared_folding() -> None:
    tags = {"title": "  SONG ", "artist": "artist", "album": "ALBUM"}
    assert decide(exact_matches=[match("lib-1")], tags=tags) == AutoImportDecision(
        "skip", track_uuid="lib-1"
    )


def test_tags_missing_on_both_sides_match() -> None:
    tags = {"title": "Song", "artist": "Artist", "album": None}
    result = decide(exact_matches=[match("lib-1", album=None)], tags=tags)
    assert result == AutoImportDecision("skip", track_uuid="lib-1")


def test_a_tag_present_on_one_side_only_does_not_match() -> None:
    tags = {"title": "Song", "artist": "Artist", "album": None}
    assert decide(exact_matches=[match("lib-1")], tags=tags) == hold(
        HoldReason.SAME_AUDIO_OTHER_TAGS
    )


@pytest.mark.parametrize("field", ["title", "artist", "album"])
def test_one_differing_tag_holds_the_file_for_review(field: str) -> None:
    other = match(**{field: "Something else"})
    assert decide(exact_matches=[other]) == hold(HoldReason.SAME_AUDIO_OTHER_TAGS)


def test_several_matches_skip_when_any_one_matches_by_tags() -> None:
    matches = [match("lib-1", title="Other"), match("lib-2"), match("lib-3")]
    assert decide(exact_matches=matches) == AutoImportDecision("skip", track_uuid="lib-2")


def test_several_matches_hold_when_none_matches_by_tags() -> None:
    matches = [match("lib-1", title="Other"), match("lib-2", album="Other")]
    assert decide(exact_matches=matches) == hold(HoldReason.SAME_AUDIO_OTHER_TAGS)


def test_several_matching_tracks_skip_with_the_first_in_finder_order() -> None:
    assert decide(exact_matches=[match("lib-1"), match("lib-2")]) == AutoImportDecision(
        "skip", track_uuid="lib-1"
    )


def test_same_audio_other_tags_wins_over_missing_tags() -> None:
    tags = {"title": None, "artist": None, "album": None}
    assert decide(exact_matches=[match()], tags=tags) == hold(HoldReason.SAME_AUDIO_OTHER_TAGS)


def test_a_match_on_tags_wins_over_missing_artist() -> None:
    tags = {"title": "Song", "artist": None, "album": None}
    result = decide(exact_matches=[match("lib-1", artist=None, album=None)], tags=tags)
    assert result == AutoImportDecision("skip", track_uuid="lib-1")


@pytest.mark.parametrize(
    "tags",
    [
        {"title": None, "artist": "Artist", "album": "Album"},
        {"title": "", "artist": "Artist", "album": "Album"},
        {"title": "   ", "artist": "Artist", "album": "Album"},
        {"artist": "Artist", "album": "Album"},
        {"title": "Song", "artist": None, "album_artist": None},
        {"title": "Song", "artist": "  ", "album_artist": " "},
        {},
        None,
    ],
)
def test_no_usable_title_or_no_artist_needs_tags(tags: dict[str, str | None] | None) -> None:
    assert decide(tags=tags) == hold(HoldReason.NEEDS_TAGS)


def test_album_artist_alone_satisfies_the_artist_rule() -> None:
    tags = {"title": "Song", "artist": None, "album_artist": "Group"}
    assert decide(tags=tags) == AutoImportDecision("commit")


def test_a_missing_album_does_not_hold_the_file() -> None:
    assert decide(tags={"title": "Song", "artist": "Artist"}) == AutoImportDecision("commit")


def test_needs_tags_wins_over_an_incomplete_check() -> None:
    tags = {"title": None, "artist": None}
    assert decide(tags=tags, exact_state="failed", report_ok=False, extension=None) == hold(
        HoldReason.NEEDS_TAGS
    )


@pytest.mark.parametrize("exact_state", ["pending", "failed", "unsupported"])
def test_an_exact_hash_that_was_not_computed_is_an_incomplete_check(exact_state: str) -> None:
    assert decide(exact_state=exact_state) == hold(HoldReason.CHECK_INCOMPLETE)


def test_a_failed_duplicate_check_is_an_incomplete_check() -> None:
    assert decide(report_ok=False) == hold(HoldReason.CHECK_INCOMPLETE)


def test_a_container_with_no_known_extension_is_an_incomplete_check() -> None:
    assert decide(extension=None) == hold(HoldReason.CHECK_INCOMPLETE)


def test_the_decision_holds_no_state_between_calls() -> None:
    first = decide(exact_matches=[match("lib-1")])
    assert decide(exact_matches=[match("lib-1")]) == first
    assert decide() == AutoImportDecision("commit")
    assert decide(exact_matches=[match("lib-1")]) == first


# ── the decision written by the check's own transaction ────────────────────


@pytest.fixture
def root(uploads_root: "Path") -> "Path":
    return uploads_root


def auto_import_item(
    db: OwnedTestDatabase, root: "Path", *, content: bytes = b"fast", **kwargs: Unpack[StageFields]
) -> dict:
    """A staged item of an Import without review upload."""
    staged = stage_item(db, root, content=content, **kwargs)
    sql(
        db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )
    sql(
        db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    return staged


def library_copy(
    db: OwnedTestDatabase,
    content: bytes = b"fast",
    *,
    title: str = "Airbag",
    artist: str = "Radiohead",
    album: str = "OK Computer",
    owner_id: int | None = None,
) -> str:
    """A live library track with the same audio as ``content`` and these tags."""
    track = add_track(
        db,
        f"/m/{new_uuid()}.flac",
        owner_id=owner_id,
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": exact_for(content).digest,
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "unavailable",
            "match_state": "current",
        },
    )
    sql(
        db,
        "UPDATE trackmetadata SET title = ?, artist = ?, album = ? WHERE uuid_id = ?",
        (title, artist, album, track),
    )
    return track


def journals(db: OwnedTestDatabase, staged: dict) -> list[dict]:
    return sql(
        db,
        "SELECT * FROM upload_commit_journal WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )


def test_a_copy_with_the_same_tags_ends_as_a_duplicate_of_that_track(
    db: OwnedTestDatabase, root: "Path"
) -> None:
    track = library_copy(db)
    staged = auto_import_item(db, root)

    assert make_worker(db, root).process_one() == "duplicate"

    row = item_row(db, staged)
    assert (row["state"], row["result_track_uuid"], row["duplicate_kind"]) == (
        "duplicate",
        track,
        "exact",
    )
    assert row["hold_reason"] is None
    assert row["lease_boot_id"] is None
    assert journals(db, staged) == []


def test_a_copy_with_other_tags_is_held_as_same_audio_other_tags(
    db: OwnedTestDatabase, root: "Path"
) -> None:
    library_copy(db, title="Another song")
    staged = auto_import_item(db, root)

    assert make_worker(db, root).process_one() == "review_ready"

    row = item_row(db, staged)
    assert (row["state"], row["hold_reason"]) == (
        "review_ready",
        HoldReason.SAME_AUDIO_OTHER_TAGS.value,
    )
    assert journals(db, staged) == []


def test_a_file_without_a_title_is_held_as_needs_tags(db: OwnedTestDatabase, root: "Path") -> None:
    staged = auto_import_item(db, root)

    assert (
        make_worker(db, root, probe=FakeProbe(detected(title=None))).process_one() == "review_ready"
    )

    row = item_row(db, staged)
    assert (row["state"], row["hold_reason"]) == ("review_ready", HoldReason.NEEDS_TAGS.value)


def test_a_possible_duplicate_or_other_matches_do_not_hold_the_file(
    db: OwnedTestDatabase, root: "Path", monkeypatch: pytest.MonkeyPatch
) -> None:
    pin_matcher_settings(monkeypatch)
    other = fp_track(db, "near", noisy(VARIED, 5))
    staged = auto_import_item(db, root)
    worker = make_worker(db, root, fingerprinter=FINGERPRINTER, identity_worker_enabled=False)

    assert worker.process_one() == "committing"

    report = json.loads(item_row(db, staged)["duplicate_report"])
    assert [(m["id"], m["band"]) for m in report["matches"]] == [(other, "possible")]


def _no_exact_hash(db: OwnedTestDatabase, root: "Path", staged: dict) -> UploadValidationWorker:
    compute = FakeCompute()
    compute.exact[b"fast"] = ExactUnavailable("failed", REASON_INTERNAL_ERROR)
    return make_worker(db, root, compute=compute)


def _finder_failed(db: OwnedTestDatabase, root: "Path", staged: dict) -> UploadValidationWorker:
    worker = make_worker(db, root)

    def fails(*args: object, **kwargs: object) -> NoReturn:
        raise RuntimeError("finder")

    worker._outside_report = fails
    return worker


def _no_known_extension(
    db: OwnedTestDatabase, root: "Path", staged: dict
) -> UploadValidationWorker:
    return make_worker(db, root, probe=FakeProbe(detected(container="matroska,webm")))


@pytest.mark.parametrize("worker_for", [_no_exact_hash, _finder_failed, _no_known_extension])
def test_an_incomplete_check_is_held_as_check_incomplete(
    db: OwnedTestDatabase,
    root: "Path",
    worker_for: Callable[[OwnedTestDatabase, "Path", dict], UploadValidationWorker],
) -> None:
    staged = auto_import_item(db, root)

    assert worker_for(db, root, staged).process_one() == "review_ready"

    row = item_row(db, staged)
    assert (row["state"], row["hold_reason"]) == ("review_ready", HoldReason.CHECK_INCOMPLETE.value)
    assert journals(db, staged) == []


def test_everything_in_order_goes_to_committing_through_a_server_made_commit(
    db: OwnedTestDatabase, root: "Path"
) -> None:
    staged = auto_import_item(db, root)
    review_version = item_row(db, staged)["review_version"]

    assert make_worker(db, root).process_one() == "committing"

    row = item_row(db, staged)
    assert (row["state"], row["hold_reason"]) == ("committing", None)
    [journal] = journals(db, staged)
    assert journal["state"] == "committing"
    assert journal["decided_by"] == "server"
    assert json.loads(journal["edits"]) == {}
    assert journal["write_tags"] == 0
    assert json.loads(journal["acknowledged_duplicates"]) == {
        "library_tracks": [],
        "staged_items": [],
    }
    assert journal["base_review_version"] == review_version
    assert journal["work_path"].endswith(f"work-{journal['operation_uuid']}.flac")
    [receipt] = sql(
        db,
        "SELECT * FROM operation_receipts WHERE owner_id = ? AND operation_uuid = ?",
        (staged["owner_id"], journal["operation_uuid"]),
    )
    hashed = json.dumps(
        {"base_review_version": review_version, "item_uuid": staged["item_uuid"]},
        sort_keys=True,
        separators=(",", ":"),
    ).encode()
    assert receipt["kind"] == "upload_auto_commit"
    assert receipt["request_hash"] == hashlib.sha256(hashed).hexdigest()
    assert receipt["result"] == staged["item_uuid"]
    assert journal["reserved_track_uuid"] not in (journal["operation_uuid"], staged["item_uuid"])


def test_another_users_copy_does_not_skip_the_file(db: OwnedTestDatabase, root: "Path") -> None:
    library_copy(db, owner_id=add_test_user(db, "other"))
    staged = auto_import_item(db, root)

    assert make_worker(db, root).process_one() == "committing"
    assert item_row(db, staged)["state"] == "committing"


@pytest.mark.parametrize("probe", [None, FakeProbe(detected(title=None))])
def test_a_batch_without_import_without_review_ends_as_today(
    db: OwnedTestDatabase, root: "Path", probe: FakeProbe | None
) -> None:
    library_copy(db)
    staged = stage_item(db, root, content=b"fast")

    assert make_worker(db, root, probe=probe).process_one() == "review_ready"

    row = item_row(db, staged)
    assert (row["state"], row["hold_reason"]) == ("review_ready", None)
    assert journals(db, staged) == []


def test_a_retry_of_a_held_item_runs_the_rules_again(db: OwnedTestDatabase, root: "Path") -> None:
    staged = auto_import_item(db, root)
    worker = make_worker(db, root, probe=FakeProbe(detected(title=None)))
    worker.process_one()
    row = item_row(db, staged)
    assert row["hold_reason"] == HoldReason.NEEDS_TAGS.value
    # Its import met a conflict; the user tries again.
    sql(
        db,
        "UPDATE upload_items SET state = 'duplicate_conflict', hold_reason = NULL,"
        " conflict_track_uuids = '[]' WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    outcome, _ = db.retry_upload_item(
        staged["item_uuid"],
        owner_id=staged["owner_id"],
        expected_review_version=row["review_version"],
        source_checked=(
            db.get_upload_item_source_path(staged["item_uuid"], owner_id=staged["owner_id"]),
            True,
        ),
        now=3000,
    )
    assert outcome == "validating"

    assert worker.process_one() == "review_ready"

    row = item_row(db, staged)
    assert (row["state"], row["hold_reason"]) == ("review_ready", HoldReason.NEEDS_TAGS.value)


def test_the_copy_decided_is_the_one_found_under_the_lock(
    db: OwnedTestDatabase, root: "Path", monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = auto_import_item(db, root)
    added = []
    real_finish: Callable[..., bool | AutoImportDecision | None] = db.finish_upload_validation

    def finish(**kwargs: object) -> bool | AutoImportDecision | None:
        added.append(library_copy(db))  # imported after the outside report
        return real_finish(**kwargs)

    monkeypatch.setattr(db, "finish_upload_validation", finish)

    assert make_worker(db, root).process_one() == "duplicate"

    row = item_row(db, staged)
    assert (row["state"], row["result_track_uuid"]) == ("duplicate", added[0])
    assert [m["id"] for m in must(report_of(db, staged))["matches"]] == added


def test_an_error_in_the_decision_rolls_the_check_back_and_leaves_the_item_validating(
    db: OwnedTestDatabase, root: "Path"
) -> None:
    staged = auto_import_item(db, root, lease=BOOT)
    review_version = item_row(db, staged)["review_version"]
    identity = AudioIdentity(
        exact=exact_for(b"fast"), tool_versions="ffmpeg 8.1", computed_at=1700, fingerprint=None
    )

    def decide(matches: Sequence[ExactMatchTags], result: UploadCheckResult) -> NoReturn:
        raise RuntimeError("the server stopped")

    with pytest.raises(RuntimeError, match="the server stopped"):
        db.finish_upload_validation(
            owner_id=staged["owner_id"],
            item_uuid=staged["item_uuid"],
            boot_id=BOOT,
            review_version=review_version,
            detected_metadata=json.dumps(detected()),
            identity_columns=staged_identity_columns(identity),
            check=lambda conn, own, newer: check_result(None),
            watermark=0,
            now=5000,
            decide=decide,
            commit_fields=lambda row, operation, track: pytest.fail("no commit"),
        )

    row = item_row(db, staged)
    assert (row["state"], row["lease_boot_id"], row["hold_reason"]) == ("validating", BOOT, None)
    assert (row["detected_metadata"], row["duplicate_report"]) == (None, None)
    assert (
        sql(
            db,
            "SELECT 1 FROM upload_item_audio_identity WHERE item_uuid = ?",
            (staged["item_uuid"],),
        )
        == []
    )
    assert journals(db, staged) == []


def test_the_library_tags_are_read_through_an_index(
    db: OwnedTestDatabase, root: "Path", monkeypatch: pytest.MonkeyPatch
) -> None:
    for _ in range(20):
        library_copy(db, content=new_uuid().encode())
    library_copy(db)
    auto_import_item(db, root)
    statements = []
    real_open: Callable[..., sqlite3.Connection] = core.open_connection

    def open_traced(*args: object, **kwargs: object) -> sqlite3.Connection:
        conn = real_open(*args, **kwargs)
        conn.set_trace_callback(statements.append)
        return conn

    monkeypatch.setattr(core, "open_connection", open_traced)

    assert make_worker(db, root).process_one() == "duplicate"

    [query] = [s for s in statements if "JOIN trackmetadata" in s and "live_tracks" in s]
    conn = sqlite3.connect(db.context.database_path)
    try:
        plan = [row[3] for row in conn.execute("EXPLAIN QUERY PLAN " + query)]
    finally:
        conn.close()
    assert any("USING" in line and "INDEX" in line for line in plan), plan
    assert not any(line.startswith("SCAN") for line in plan), plan


# ── the result a check hands to the decision ───────────────────────────────

FAILED_REPORT = '{"v": 1, "status": "failed", "exact": null, "fingerprint": null, "matches": []}'


def test_a_check_result_without_its_exact_copies_cannot_be_built() -> None:
    given: dict[str, Any] = {"report_json": FAILED_REPORT, "complete": False}

    with pytest.raises(TypeError, match="exact_copies"):
        UploadCheckResult(**given)
    assert UploadCheckResult(**given, exact_copies=()).exact_copies == ()


def test_a_check_result_names_the_library_tracks_with_the_same_audio_beside_the_stored_report() -> (
    None
):
    report = DuplicateReport(
        exact=LayerCoverage("current", 2, 1, 3),
        fingerprint=LayerCoverage("not_run", None, None, None),
        matches=(
            DuplicateMatch(StagedRef("staged"), "exact", "exact", None),
            DuplicateMatch(TrackRef("track-b"), "exact", "exact", None),
            DuplicateMatch(TrackRef("track-a"), "exact", "exact", None),
            DuplicateMatch(TrackRef("near"), "fingerprint", "strong", 0.93),
        ),
    )

    assert check_result(report) == UploadCheckResult(
        report_json=(
            '{"v": 1, "status": "complete",'
            ' "exact": {"subject_state": "current", "library_pending": 2,'
            ' "library_failed": 1, "library_not_comparable": 3},'
            ' "fingerprint": {"subject_state": "not_run", "library_pending": null,'
            ' "library_failed": null, "library_not_comparable": null},'
            ' "matches": ['
            '{"ref": "staged_item", "id": "staged", "kind": "exact",'
            ' "band": "exact", "score": null},'
            ' {"ref": "library_track", "id": "track-b", "kind": "exact",'
            ' "band": "exact", "score": null},'
            ' {"ref": "library_track", "id": "track-a", "kind": "exact",'
            ' "band": "exact", "score": null},'
            ' {"ref": "library_track", "id": "near", "kind": "fingerprint",'
            ' "band": "strong", "score": 0.93}]}'
        ),
        complete=True,
        exact_copies=("track-b", "track-a"),
    )


def test_the_copies_decided_on_are_those_of_the_result_whatever_the_stored_report_says(
    db: OwnedTestDatabase, root: "Path"
) -> None:
    staged = auto_import_item(db, root, lease=BOOT)
    titles = {library_copy(db, title=title): title for title in ("Airbag", "Lucky")}
    first, second = sorted(titles, reverse=True)
    another_form = '{"v": 2, "found": []}'
    result = UploadCheckResult(another_form, complete=True, exact_copies=(first, second))
    decided_on = []

    def decide(matches: Sequence[ExactMatchTags], result: UploadCheckResult) -> AutoImportDecision:
        decided_on.append((matches, result))
        return AutoImportDecision("skip", track_uuid=matches[0].track_uuid)

    db.finish_upload_validation(
        owner_id=staged["owner_id"],
        item_uuid=staged["item_uuid"],
        boot_id=BOOT,
        review_version=item_row(db, staged)["review_version"],
        detected_metadata=json.dumps(detected()),
        identity_columns=staged_identity_columns(
            AudioIdentity(
                exact=exact_for(b"fast"), tool_versions=None, computed_at=1700, fingerprint=None
            )
        ),
        check=lambda conn, own, newer: result,
        watermark=0,
        now=5000,
        decide=decide,
    )

    tags = [ExactMatchTags(t, titles[t], "Radiohead", "OK Computer") for t in (first, second)]
    assert decided_on == [(tags, result)]
    row = item_row(db, staged)
    assert (row["state"], row["result_track_uuid"]) == ("duplicate", first)
    assert row["duplicate_report"] == another_form


def test_a_check_that_fails_under_the_lock_is_incomplete_whatever_was_found_before(
    db: OwnedTestDatabase, root: "Path", monkeypatch: pytest.MonkeyPatch
) -> None:
    library_copy(db)
    staged = auto_import_item(db, root)
    real_finish: Callable[..., bool | AutoImportDecision | None] = db.finish_upload_validation
    results = []

    def finish(
        *, check: Callable[..., UploadCheckResult], **kwargs: object
    ) -> bool | AutoImportDecision | None:
        def kept(*args: object) -> UploadCheckResult:
            results.append(check(*args))
            return results[-1]

        return real_finish(check=kept, **kwargs)

    def fails(*args: object) -> NoReturn:
        raise RuntimeError("finder")

    monkeypatch.setattr(db, "finish_upload_validation", finish)
    monkeypatch.setattr(upload_validation, "merge_duplicate_report", fails)

    assert make_worker(db, root).process_one() == "review_ready"

    assert results == [UploadCheckResult(FAILED_REPORT, complete=False, exact_copies=())]
    row = item_row(db, staged)
    assert row["hold_reason"] == HoldReason.CHECK_INCOMPLETE.value
    assert row["duplicate_report"] == FAILED_REPORT


# ── rule 1 compares only this user's live tracks ───────────────────────────


def _imported_by_rule_4(db: OwnedTestDatabase, root: "Path", staged: dict) -> None:
    assert make_worker(db, root).process_one() == "committing"
    row = item_row(db, staged)
    assert (row["state"], row["result_track_uuid"], row["hold_reason"]) == (
        "committing",
        None,
        None,
    )
    [journal] = journals(db, staged)
    assert journal["decided_by"] == "server"


def test_another_users_identical_track_never_skips_this_users_file(
    db: OwnedTestDatabase, root: "Path"
) -> None:
    other = add_test_user(db, "neighbour")
    theirs = library_copy(db, owner_id=other)
    staged = auto_import_item(db, root)

    _imported_by_rule_4(db, root, staged)
    assert [m["id"] for m in must(report_of(db, staged))["matches"]] == []
    assert sql(db, "SELECT owner_id FROM tracks WHERE uuid_id = ?", (theirs,)) == [
        {"owner_id": other}
    ]


def test_this_users_track_pending_deletion_does_not_skip_the_file(
    db: OwnedTestDatabase, root: "Path"
) -> None:
    mark_pending_deletion(db.context.database_path, library_copy(db))
    staged = auto_import_item(db, root)

    _imported_by_rule_4(db, root, staged)


def test_this_users_deleted_track_does_not_skip_the_file(
    db: OwnedTestDatabase, root: "Path"
) -> None:
    track = library_copy(db)
    [row] = sql(db, "SELECT track_id FROM trackmetadata WHERE uuid_id = ?", (track,))
    # The search row its tags give, so the deletion can remove it.
    sql(
        db,
        "INSERT INTO fts_tracks (fts_tracks, rowid, title, artist_name, album_name)"
        " VALUES ('delete', ?, '', '', '')",
        (row["track_id"],),
    )
    sql(
        db,
        "INSERT INTO fts_tracks (rowid, title, artist_name, album_name) VALUES (?, ?, ?, ?)",
        (row["track_id"], *_track_search_text("Airbag", "Radiohead", "OK Computer", None)),
    )
    with db._connection(commit=True, immediate=True) as conn:
        db._delete_track_in(conn, track, owner_id=db.owner_id)
    staged = auto_import_item(db, root)

    _imported_by_rule_4(db, root, staged)


# ── rule 1 gives the skipped file's staged source back ─────────────────────


class _Crash(BaseException):
    """The server stops: nothing in the step catches it."""


def _reservations(db: OwnedTestDatabase, staged: dict) -> list[dict]:
    return sql(
        db,
        "SELECT bytes FROM storage_reservations WHERE owner_id = ? AND subject_ref = ?"
        " AND purpose = ?",
        (staged["owner_id"], staged["item_uuid"], UPLOAD_SOURCE),
    )


def _skipped_with_source_kept(db: OwnedTestDatabase, staged: dict, track: str) -> None:
    row = item_row(db, staged)
    assert (row["state"], row["result_track_uuid"]) == ("duplicate", track)
    assert row["source_path"] == str(staged["source"])
    assert staged["source"].exists()
    assert len(_reservations(db, staged)) == 1


def _janitor_pass(db: OwnedTestDatabase, root: "Path") -> None:
    UploadJanitor(
        db, uploads_root=root, music_library_dir=root.parent, cover_art=None, clock=lambda: 9000
    ).run_once()


def _released(db: OwnedTestDatabase, staged: dict, track: str) -> None:
    row = item_row(db, staged)
    assert (row["state"], row["result_track_uuid"], row["source_path"]) == (
        "duplicate",
        track,
        None,
    )
    assert not staged["source"].exists()
    assert _reservations(db, staged) == []


def test_a_skipped_file_is_removed_and_its_reservation_released_at_once(
    db: OwnedTestDatabase, root: "Path"
) -> None:
    track = library_copy(db)
    staged = auto_import_item(db, root)

    assert make_worker(db, root).process_one() == "duplicate"

    _released(db, staged, track)


def test_a_release_that_raises_keeps_the_source_for_the_next_janitor_pass(
    db: OwnedTestDatabase,
    root: "Path",
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    track = library_copy(db)
    staged = auto_import_item(db, root)

    def fails(files: ReceiptFiles, path: "Path") -> NoReturn:
        raise OSError(f"cannot remove {path}")

    monkeypatch.setattr(upload_validation, "remove_verified", fails)

    with caplog.at_level(logging.WARNING, logger=upload_validation.log.name):
        assert make_worker(db, root).process_one() == "duplicate"

    _skipped_with_source_kept(db, staged, track)
    lines = [r for r in caplog.records if r.name == upload_validation.log.name]
    assert len(lines) == 1
    assert str(staged["source"]) not in lines[0].getMessage()
    assert staged["item_uuid"] not in lines[0].getMessage()

    _janitor_pass(db, root)

    _released(db, staged, track)


def test_a_crash_before_the_release_leaves_the_stage_to_the_janitors_start_up_pass(
    db: OwnedTestDatabase, root: "Path", monkeypatch: pytest.MonkeyPatch
) -> None:
    track = library_copy(db)
    staged = auto_import_item(db, root)

    def crash(files: ReceiptFiles, path: "Path") -> NoReturn:
        raise _Crash()

    monkeypatch.setattr(upload_validation, "remove_verified", crash)

    with pytest.raises(_Crash):
        make_worker(db, root).process_one()

    _skipped_with_source_kept(db, staged, track)
    monkeypatch.undo()

    _janitor_pass(db, root)
    _released(db, staged, track)
    before = sql(
        db,
        "SELECT * FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )

    _janitor_pass(db, root)

    _released(db, staged, track)
    assert (
        sql(
            db,
            "SELECT * FROM upload_items WHERE owner_id = ? AND item_uuid = ?",
            (staged["owner_id"], staged["item_uuid"]),
        )
        == before
    )


# ── a ZIP's members are decided one by one; the archive itself is not ──────


class _ProbeByContent(FakeProbe):
    """The probe's answer for a member follows its bytes: the untagged member has no title."""

    def __init__(self, untagged: bytes) -> None:
        super().__init__()
        self.untagged = untagged

    def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> dict:
        self.result = (
            detected(title=None) if Path(path).read_bytes() == self.untagged else detected()
        )
        return super().__call__(path, **kwargs)


def test_the_members_of_a_zip_imported_without_review_are_each_decided_and_the_zip_is_not(
    db: OwnedTestDatabase, root: Path, tmp_path: Path
) -> None:
    copy, untagged, new = b"zip-member-copy", b"zip-member-untagged", b"zip-member-new"
    track = library_copy(db, content=copy)
    staged = stage_zip(
        db,
        root,
        tmp_path,
        [Entry("1 copy.flac", copy), Entry("2 untagged.flac", untagged), Entry("3 new.flac", new)],
    )
    sql(
        db,
        "UPDATE upload_batches SET auto_import = 1 WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )
    sql(
        db,
        "UPDATE upload_items SET auto_import = 1 WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    worker = zip_worker(db, root, tmp_path, probe=_ProbeByContent(untagged))

    assert worker.process_one() == "expanded"
    outcomes = sorted(worker.process_one() for _ in range(3))
    assert worker.process_one() == "idle"

    assert outcomes == ["committing", "duplicate", "review_ready"]
    kids = {kid["member_order_key"]: kid for kid in children_of(db, staged)}
    assert set(kids) == {"1 copy.flac", "2 untagged.flac", "3 new.flac"}
    copied, held, imported = kids["1 copy.flac"], kids["2 untagged.flac"], kids["3 new.flac"]
    assert (
        copied["state"],
        copied["result_track_uuid"],
        copied["duplicate_kind"],
        copied["hold_reason"],
    ) == ("duplicate", track, "exact", None)
    assert (held["state"], held["hold_reason"]) == ("review_ready", HoldReason.NEEDS_TAGS.value)
    assert (imported["state"], imported["hold_reason"]) == ("committing", None)
    assert [
        j["decided_by"]
        for j in journals(db, {"owner_id": staged["owner_id"], "item_uuid": imported["item_uuid"]})
    ] == ["server"]
    for kid in (copied, held):
        assert journals(db, {"owner_id": staged["owner_id"], "item_uuid": kid["item_uuid"]}) == []
    archive = item_row(db, staged)
    assert (archive["state"], archive["hold_reason"], archive["result_track_uuid"]) == (
        "expanded",
        None,
        None,
    )
    assert journals(db, staged) == []


# ── a failed server-made commit goes back to review ───────────────────────────


def _allocated_auto_import_item(
    db: OwnedTestDatabase, root: Path, content: bytes = b"allocated-fast"
) -> dict:
    """An item allocated as Import without review, then staged as its upload leaves it."""
    batch, item = new_uuid(), new_uuid()
    digest = hashlib.sha256(content).hexdigest()
    assert db.allocate_upload_batch(
        AllocationRequest.model_validate(
            {
                "batch_uuid": batch,
                "auto_import": True,
                "items": [
                    {
                        "item_uuid": item,
                        "filename": "a.flac",
                        "byte_length": len(content),
                        "sha256": digest,
                    }
                ],
            }
        ),
        owner_id=db.owner_id,
        now=100,
        admit=lambda totals: None,
        default_limit_bytes=None,
    )
    folder = root / str(db.owner_id) / batch / item
    folder.mkdir(parents=True)
    source = folder / "source"
    source.write_bytes(content)
    sql(
        db,
        "UPDATE upload_items SET state = 'validating', source_path = ?, received_bytes = ?,"
        " received_sha256 = ? WHERE owner_id = ? AND item_uuid = ?",
        (str(source), len(content), digest, db.owner_id, item),
    )
    sql(
        db,
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, "
        "lease_boot_id, created_at) VALUES (?, ?, ?, ?, NULL, 0)",
        (db.owner_id, UPLOAD_SOURCE, item, len(content)),
    )
    return {"owner_id": db.owner_id, "item_uuid": item, "batch_uuid": batch, "source": source}


def test_a_failed_server_made_commit_returns_the_item_as_import_failed_by_its_own_flag(
    db: OwnedTestDatabase, root: Path
) -> None:
    staged = _allocated_auto_import_item(db, root)
    assert make_worker(db, root).process_one() == "committing"
    [journal] = journals(db, staged)
    assert must(db.claim_upload_commit(boot_id=BOOT))["operation_uuid"] == journal["operation_uuid"]
    # The item's own flag decides, not its batch's: a batch read on its
    # behalf would answer no reason.
    sql(
        db,
        "UPDATE upload_batches SET auto_import = 0 WHERE owner_id = ? AND batch_uuid = ?",
        (staged["owner_id"], staged["batch_uuid"]),
    )

    assert db.fail_upload_commit(
        owner_id=staged["owner_id"],
        operation_uuid=journal["operation_uuid"],
        boot_id=BOOT,
        error_code="upload_library_changed",
        error_message="x",
        item_state="review_ready",
        reservation_id=None,
        now=200,
    )

    row = item_row(db, staged)
    assert (row["state"], row["hold_reason"]) == ("review_ready", HoldReason.IMPORT_FAILED.value)

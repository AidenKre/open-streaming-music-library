"""The prepare step's tag write and the digest check after it. A commit may
write tags using the shared metadata writer, and extracts and registers
embedded artwork through the existing CoverArtManager
(`add_album_art_with_status` reports `was_created`), persists the resulting
cover_art_id plus newly-created/shared ownership in the journal, and references
it in the final metadata. It re-verifies the exact audio digest of the
prepared work file against the staged identity: a tag write must not change
audio. On a mismatch it keeps the new digest, sets the fingerprint to
recompute and logs an anomaly; this is not a commit failure. Writing tags
works on a copy of the staged source: the user's original selected file is
never modified. A staged row with a malformed print never reaches the
insert."""

import hashlib
import logging
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn, TypedDict, Unpack

import pytest

from app.services import audio_identity, metadata, upload_commit, upload_recovery
from app.services.audio_identity import (
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
    FingerprintIdentity,
    FingerprintUnavailable,
    identity_from_columns,
)
from app.services.ffmpeg_runner import CaptureResult
from app.services.upload_publish import SimulatedCrash
from app.services.upload_validation import staged_identity_columns
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.upload_commit_fixtures import (
    BOOT,
    FakeCoverArt,
    FakeExact,
    FakeTagWriter,
    accept,
    journal,
    make_commit_worker,
    make_ledger,
    ready_item,
    reservations,
)
from tests.upload_publish_fixtures import RecordingSeam
from tests.upload_validation_fixtures import exact_for, item_row, print_of


class _AcceptOptions(TypedDict, total=False):
    edits: dict | None
    write_tags: bool
    acks: str
    op: str | None
    track: str | None
    ext: str
    created_at: int
    lease: str | None


def _ready(db: OwnedTestDatabase, music: Path, **kwargs: object) -> dict:
    return ready_item(db, music / ".uploads", **kwargs)


# ── exact digest re-verification ────────────────────────────────────────────


def _journal_identity(row: dict) -> AudioIdentity:
    return identity_from_columns(row)


def test_a_matching_digest_carries_the_staged_identity(db: OwnedTestDatabase, music: Path) -> None:
    staged_identity = AudioIdentity(
        exact=exact_for(b"audio-A"),
        tool_versions="ffmpeg 8.1",
        computed_at=1700,
        fingerprint=print_of(),
    )
    commit = accept(db, _ready(db, music, content=b"audio-A", identity=staged_identity))
    exact = FakeExact()

    make_commit_worker(db, music, exact=exact).process_one()

    row = journal(db, commit)
    assert row["digest_check"] == "verified"
    assert _journal_identity(row) == staged_identity
    assert exact.calls == []  # the copy's SHA-256 matched the received bytes: no decode


def test_a_reviewed_commit_without_edits_skips_the_decode(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged_identity = AudioIdentity(
        exact=exact_for(b"audio-A"),
        tool_versions="ffmpeg 8.1",
        computed_at=1700,
        fingerprint=print_of(),
    )
    commit = accept(
        db, _ready(db, music, content=b"audio-A", identity=staged_identity), write_tags=True
    )
    exact = FakeExact()

    assert make_commit_worker(db, music, exact=exact).process_one() == "prepared"

    row = journal(db, commit)
    assert row["digest_check"] == "verified"
    assert _journal_identity(row) == staged_identity
    assert exact.calls == []


def test_an_import_that_writes_tags_decodes_once(db: OwnedTestDatabase, music: Path) -> None:
    staged_identity = AudioIdentity(
        exact=exact_for(b"audio-A"),
        tool_versions="ffmpeg 8.1",
        computed_at=1700,
        fingerprint=print_of(),
    )
    commit = accept(
        db,
        _ready(db, music, content=b"audio-A", identity=staged_identity),
        write_tags=True,
        edits={"title": "T"},
    )
    exact = FakeExact()

    assert make_commit_worker(db, music, exact=exact).process_one() == "prepared"

    row = journal(db, commit)
    assert row["digest_check"] == "verified"
    assert _journal_identity(row) == staged_identity
    assert [(c["path"], c["codec_hint"]) for c in exact.calls] == [(commit["work"], "flac")]


@pytest.mark.parametrize("state", ["failed", "unsupported"])
def test_a_staged_hash_that_is_not_current_is_decoded(
    db: OwnedTestDatabase, music: Path, state: str
) -> None:
    staged_identity = AudioIdentity(
        exact=ExactUnavailable(state, "timeout"),
        tool_versions="ffmpeg 8.1",
        computed_at=1700,
        fingerprint=print_of(),
    )
    commit = accept(db, _ready(db, music, content=b"audio-A", identity=staged_identity))
    exact = FakeExact()

    assert make_commit_worker(db, music, exact=exact).process_one() == "prepared"

    row = journal(db, commit)
    assert row["digest_check"] == "computed"
    assert _journal_identity(row).exact == exact_for(b"audio-A")
    assert len(exact.calls) == 1


def test_without_a_staged_identity_the_copy_is_decoded(db: OwnedTestDatabase, music: Path) -> None:
    staged = _ready(db, music, content=b"audio-A")
    sql(
        db,
        "DELETE FROM upload_item_audio_identity WHERE owner_id = ? AND item_uuid = ?",
        (staged["owner_id"], staged["item_uuid"]),
    )
    commit = accept(db, staged)
    exact = FakeExact()

    assert make_commit_worker(db, music, exact=exact).process_one() == "prepared"

    row = journal(db, commit)
    assert row["digest_check"] == "computed"  # never carried over unchecked
    assert _journal_identity(row).exact == exact_for(b"audio-A")
    assert [c["path"] for c in exact.calls] == [commit["work"]]


def test_a_changed_digest_is_kept_and_the_print_recomputed(
    db: OwnedTestDatabase, music: Path, caplog: pytest.LogCaptureFixture
) -> None:
    staged_identity = AudioIdentity(
        exact=exact_for(b"audio-A"),
        tool_versions="ffmpeg 8.1",
        computed_at=1700,
        fingerprint=print_of(),
    )
    commit = accept(
        db,
        _ready(db, music, content=b"audio-A", identity=staged_identity),
        write_tags=True,
        edits={"title": "T"},
    )
    caplog.set_level(logging.WARNING)

    assert (
        make_commit_worker(db, music, tag_writer=FakeTagWriter(extra=b"changed")).process_one()
        == "prepared"
    )

    row = journal(db, commit)
    assert row["digest_check"] == "changed"
    assert row["exact_digest"] == exact_for(b"audio-Achanged").digest
    assert all(
        row[c] is None
        for c in (
            "fp_state",
            "fp_algorithm",
            "fp_backend",
            "fp_duration_s",
            "fp_item_count",
            "fp_data",
        )
    )
    assert _journal_identity(row).fingerprint is None
    messages = [r.getMessage() for r in caplog.records]
    assert any("digest" in m and "changed" in m for m in messages), messages
    assert not any(str(music) in m for m in messages)


def test_a_staged_identity_without_a_digest_takes_the_work_files(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged_identity = AudioIdentity(
        exact=ExactUnavailable("failed", "timeout"),
        tool_versions="ffmpeg 8.1",
        computed_at=1700,
        fingerprint=print_of(),
    )
    commit = accept(db, _ready(db, music, content=b"audio-A", identity=staged_identity))

    make_commit_worker(db, music).process_one()

    row = journal(db, commit)
    assert row["digest_check"] == "computed"
    ident = _journal_identity(row)
    assert ident.exact == exact_for(b"audio-A")
    assert ident.fingerprint == print_of()


def test_an_unhashable_work_file_carries_the_staged_identity_unverified(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged_identity = AudioIdentity(
        exact=exact_for(b"audio-A"),
        tool_versions="ffmpeg 8.1",
        computed_at=1700,
        fingerprint=print_of(),
    )
    commit = accept(
        db,
        _ready(db, music, content=b"audio-A", identity=staged_identity),
        write_tags=True,
        edits={"title": "T"},
    )
    exact = FakeExact()
    exact.result = ExactUnavailable("failed", "timeout")

    assert make_commit_worker(db, music, exact=exact).process_one() == "prepared"

    row = journal(db, commit)
    assert row["digest_check"] == "unverified"
    assert _journal_identity(row) == staged_identity


@pytest.mark.parametrize("reason", ["decode_error", "probe_error", "output_error"])
@pytest.mark.parametrize(
    "staged_exact",
    [exact_for(b"audio-A"), ExactUnavailable("failed", "timeout")],
    ids=["hashed", "unhashed"],
)
def test_a_tagged_copy_that_does_not_decode_returns_the_item_to_review(
    db: OwnedTestDatabase, music: Path, staged_exact: ExactAudioHash | ExactUnavailable, reason: str
) -> None:
    staged_identity = AudioIdentity(exact=staged_exact, tool_versions=None, computed_at=1700)
    staged = _ready(db, music, content=b"audio-A", identity=staged_identity)
    commit = accept(db, staged, write_tags=True, edits={"title": "T"})
    exact = FakeExact()
    exact.result = ExactUnavailable("failed", reason)

    assert make_commit_worker(db, music, exact=exact).process_one() == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"]) == ("review_ready", "tag_write_failed")
    assert commit["source"].read_bytes() == b"audio-A"
    assert not commit["work"].exists()

    # A copy no tag was written into is the received file: its import goes on.
    accept(db, _ready(db, music, content=b"audio-B", identity=staged_identity), write_tags=True)
    assert make_commit_worker(db, music, exact=exact).process_one() == "prepared"


def test_an_import_whose_tagged_copy_holds_other_audio_returns_the_item_to_review(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def cut_short(cmd: list[str], output_path: Path, *_: object, **__: object) -> None:
        output_path.write_bytes(b"audio")

    def hash_of_bytes(cmd: list[str], **_: object) -> CaptureResult:
        digest = hashlib.sha256(Path(cmd[cmd.index("-i") + 1]).read_bytes()).hexdigest()
        return CaptureResult(returncode=0, stdout=f"SHA256={digest}".encode(), stderr="")

    monkeypatch.setattr(metadata, "run_ffmpeg", cut_short)
    monkeypatch.setattr(metadata, "ffprobe_for_metadata", lambda *_, **__: {"streams": [{}]})
    monkeypatch.setattr(audio_identity, "run_capture", hash_of_bytes)
    commit = accept(
        db, _ready(db, music, content=b"audio-A"), write_tags=True, edits={"title": "T"}
    )
    worker = make_commit_worker(db, music, tag_writer=metadata.write_metadata_tags)

    assert worker.process_one() == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"]) == ("review_ready", "tag_write_failed")
    assert commit["source"].read_bytes() == b"audio-A"


def test_a_malformed_staged_print_never_reaches_the_journal(
    db: OwnedTestDatabase, music: Path
) -> None:
    """The staged row is read through the serializer; a print that
    does not round-trip is carried as not computed, never as a current print."""
    columns = staged_identity_columns(
        AudioIdentity(
            exact=exact_for(b"audio-A"),
            tool_versions="ffmpeg 8.1",
            computed_at=1700,
            fingerprint=print_of(),
        )
    )
    columns["fp_data"] = b"\x01\x02\x03"  # not whole uint32 items
    commit = accept(db, _ready(db, music, content=b"audio-A", identity_columns=columns))

    assert make_commit_worker(db, music).process_one() == "prepared"

    row = journal(db, commit)
    assert row["digest_check"] == "verified"
    assert row["fp_state"] is None and row["fp_data"] is None
    ident = _journal_identity(row)
    assert ident.exact == exact_for(b"audio-A")
    assert not isinstance(ident.fingerprint, FingerprintIdentity)


def test_a_failed_staged_print_is_journaled_as_not_computed(
    db: OwnedTestDatabase, music: Path
) -> None:
    staged_identity = AudioIdentity(
        exact=exact_for(b"audio-A"),
        tool_versions="ffmpeg 8.1",
        computed_at=1700,
        fingerprint=FingerprintUnavailable("timeout"),
    )
    commit = accept(db, _ready(db, music, content=b"audio-A", identity=staged_identity))

    make_commit_worker(db, music).process_one()

    row = journal(db, commit)
    assert row["fp_state"] is None
    assert row["exact_digest"] == exact_for(b"audio-A").digest


# ── a copy whose SHA-256 differs from the received bytes ────────────────────


def _mismatched(db: OwnedTestDatabase, music: Path, **kwargs: Unpack[_AcceptOptions]) -> dict:
    """An untagged import with a current staged hash whose received SHA-256 is
    not the staged file's: the copy cannot match it."""
    commit = accept(db, _ready(db, music, content=b"audio-A"), **kwargs)
    sql(
        db,
        "UPDATE upload_items SET received_sha256 = ? WHERE owner_id = ? AND item_uuid = ?",
        ("0" * 64, commit["owner_id"], commit["item_uuid"]),
    )
    return commit


def _assert_failed_as_mismatch(db: OwnedTestDatabase, commit: dict) -> None:
    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_retryable"]) == (
        "failed",
        "upload_digest_mismatch",
        0,
    )
    row = journal(db, commit)
    assert (row["state"], row["error_code"]) == ("failed", "upload_digest_mismatch")
    assert commit["source"].read_bytes() == b"audio-A"


def test_a_copy_that_does_not_match_is_removed_and_the_item_fails(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _mismatched(db, music)
    exact = FakeExact()

    assert make_commit_worker(db, music, exact=exact).process_one() == "failed"

    _assert_failed_as_mismatch(db, commit)
    assert not commit["work"].exists()
    assert [r["purpose"] for r in reservations(db, commit["owner_id"])] == ["upload_source"]
    assert exact.calls == []


def test_a_mismatched_copy_that_cannot_be_removed_keeps_its_reservation_until_the_clean_up(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit = _mismatched(db, music)
    monkeypatch.setattr(upload_commit, "remove_verified", lambda files, path: False)

    assert make_commit_worker(db, music).process_one() == "failed"

    _assert_failed_as_mismatch(db, commit)
    assert commit["work"].exists()
    assert {
        "purpose": "upload_work",
        "subject_ref": commit["op"],
        "bytes": len(b"audio-A"),
        "lease_boot_id": None,
    } in reservations(db, commit["owner_id"])

    monkeypatch.undo()
    assert (
        upload_recovery.clean_finished_journal(
            db,
            journal(db, commit),
            uploads_root=music / ".uploads",
            music_library_dir=music,
            cover_art=FakeCoverArt(),
        )
        is True
    )
    assert not commit["work"].exists()
    assert [r["purpose"] for r in reservations(db, commit["owner_id"])] == ["upload_source"]
    assert commit["source"].read_bytes() == b"audio-A"


def test_a_crash_before_the_comparison_is_copied_and_compared_again_at_each_restart(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _mismatched(db, music)
    with pytest.raises(SimulatedCrash):
        make_commit_worker(db, music, seam=RecordingSeam(crash_at="after_work_fsync")).process_one()
    assert commit["work"].read_bytes() == b"audio-A"
    assert (journal(db, commit)["state"], item_row(db, commit)["state"]) == (
        "committing",
        "committing",
    )
    before = reservations(db, commit["owner_id"])
    assert [(r["purpose"], r["lease_boot_id"]) for r in before] == [
        ("upload_source", None),
        ("upload_work_reserve", BOOT),
    ]

    # The first restart crashes at the same point: the stale copy is replaced, not reused.
    commit["work"].write_bytes(b"stale")
    assert make_ledger(db, music, boot_id="boot-second").reconcile() == 1
    # The dead boot's reservation is released; the durable source quota stays counted.
    assert reservations(db, commit["owner_id"]) == [before[0]]
    [counted] = sql(
        db,
        "SELECT COALESCE(SUM(bytes), 0) AS n FROM storage_reservations"
        " WHERE owner_id = ? AND purpose IN ('upload_receive', 'upload_source', 'upload_expand')",
        (commit["owner_id"],),
    )
    assert counted["n"] == before[0]["bytes"]
    with pytest.raises(SimulatedCrash):
        make_commit_worker(
            db, music, boot_id="boot-second", seam=RecordingSeam(crash_at="after_work_fsync")
        ).process_one()
    assert commit["work"].read_bytes() == b"audio-A"
    assert journal(db, commit)["state"] == "committing"

    # The second restart compares and fails.
    make_ledger(db, music, boot_id="boot-third").reconcile()
    assert make_commit_worker(db, music, boot_id="boot-third").process_one() == "failed"

    _assert_failed_as_mismatch(db, commit)
    assert not commit["work"].exists()
    assert [r["purpose"] for r in reservations(db, commit["owner_id"])] == ["upload_source"]


# Reason: the test name alone is over the line limit
def test_a_crash_after_the_copy_is_removed_and_before_the_failure_commits_fails_the_item_at_the_next_claim(  # noqa: E501
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit = _mismatched(db, music)

    def dies_before_writing(**kwargs: object) -> NoReturn:
        raise SimulatedCrash("before fail_upload_commit")

    monkeypatch.setattr(db, "fail_upload_commit", dies_before_writing)
    with pytest.raises(SimulatedCrash):
        make_commit_worker(db, music).process_one()
    monkeypatch.undo()

    # The copy is gone, but nothing was written: the item and the journal still say committing.
    assert not commit["work"].exists()
    assert (journal(db, commit)["state"], item_row(db, commit)["state"]) == (
        "committing",
        "committing",
    )
    before = reservations(db, commit["owner_id"])
    assert [(r["purpose"], r["lease_boot_id"]) for r in before] == [
        ("upload_source", None),
        ("upload_work_reserve", BOOT),
    ]
    assert commit["source"].read_bytes() == b"audio-A"

    # The restart releases the dead boot's reservation; the durable source stays counted.
    assert make_ledger(db, music, boot_id="boot-second").reconcile() == 1
    assert reservations(db, commit["owner_id"]) == [before[0]]

    # The next claim copies again, compares and fails the item again.
    exact = FakeExact()
    assert (
        make_commit_worker(db, music, boot_id="boot-second", exact=exact).process_one() == "failed"
    )

    _assert_failed_as_mismatch(db, commit)
    assert not commit["work"].exists()
    assert [r["purpose"] for r in reservations(db, commit["owner_id"])] == ["upload_source"]
    assert exact.calls == []
    assert make_commit_worker(db, music, boot_id="boot-second").process_one() == "idle"
    assert sql(db, "SELECT COUNT(*) AS n FROM tracks")[0]["n"] == 0


def test_a_crash_after_the_failure_commits_leaves_the_item_failed_and_nothing_to_claim(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit = _mismatched(db, music)
    real: Callable[..., bool] = db.fail_upload_commit

    def dies_after_writing(**kwargs: object) -> NoReturn:
        real(**kwargs)
        raise SimulatedCrash("after fail_upload_commit")

    monkeypatch.setattr(db, "fail_upload_commit", dies_after_writing)
    with pytest.raises(SimulatedCrash):
        make_commit_worker(db, music).process_one()
    monkeypatch.undo()

    # The failure was written whole before the crash.
    _assert_failed_as_mismatch(db, commit)
    assert not commit["work"].exists()
    assert [r["purpose"] for r in reservations(db, commit["owner_id"])] == ["upload_source"]

    # The restart has nothing of the dead boot's to release and nothing to claim or import.
    assert make_ledger(db, music, boot_id="boot-second").reconcile() == 0
    exact = FakeExact()
    assert make_commit_worker(db, music, boot_id="boot-second", exact=exact).process_one() == "idle"
    _assert_failed_as_mismatch(db, commit)
    assert not commit["work"].exists()
    assert exact.calls == []
    assert [r["purpose"] for r in reservations(db, commit["owner_id"])] == ["upload_source"]
    assert sql(db, "SELECT COUNT(*) AS n FROM tracks")[0]["n"] == 0


def test_a_work_path_outside_the_owners_stage_is_refused_and_never_removed(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _mismatched(db, music)
    outside = music / "victim.flac"
    outside.write_bytes(b"not ours")
    sql(
        db,
        "UPDATE upload_commit_journal SET work_path = ? WHERE owner_id = ? AND operation_uuid = ?",
        (str(outside), commit["owner_id"], commit["op"]),
    )
    exact = FakeExact()

    assert make_commit_worker(db, music, exact=exact).process_one() == "failed"

    assert outside.read_bytes() == b"not ours"
    assert journal(db, commit)["state"] == "failed"
    # The stage check refuses before any copy is made or compared.
    assert journal(db, commit)["error_code"] == "upload_commit_failed"
    assert exact.calls == []


def test_a_mismatched_copy_inside_the_stage_in_another_folder_is_removed(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _mismatched(db, music)
    inside = commit["source"].parent / "nested" / "work-elsewhere.flac"
    inside.parent.mkdir()
    sql(
        db,
        "UPDATE upload_commit_journal SET work_path = ? WHERE owner_id = ? AND operation_uuid = ?",
        (str(inside), commit["owner_id"], commit["op"]),
    )

    assert make_commit_worker(db, music).process_one() == "failed"

    _assert_failed_as_mismatch(db, commit)
    assert not inside.exists()
    assert [r["purpose"] for r in reservations(db, commit["owner_id"])] == ["upload_source"]

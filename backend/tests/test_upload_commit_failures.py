"""The commit's failure and recovery paths. The durable journal protects the
filesystem/database boundary; an operation is immutable after acceptance (a
changed body needs a new review version after a safe failed attempt); the
original staged source stays recoverable until the commit completes; a path is
never unlinked without proving journal ownership; ENOSPC is handled at every
write; a lease of another boot is dead; every path stays inside the owner's
root.

A failure before ``prepared`` removes only this operation's own work file,
gives its reservation back, keeps the staged source, ends the journal
``failed`` and returns the item to ``review_ready`` with a new review version
and a retryable error (or to ``failed upload_source_missing`` when the staged
source itself is gone). A crash leaves a ``committing`` journal that the next
boot claims again and re-runs from the start."""

import contextlib
import copy
import errno
import logging
import os
import re
from collections.abc import Callable, Iterator
from os import stat_result
from pathlib import Path
from typing import NoReturn

import pytest

from app.core.upload_states import HoldReason
from app.services import upload_errors
from app.services.audio_identity import AudioIdentity, ExactUnavailable
from app.services.metadata import TagWriteError, write_metadata_tags
from app.services.upload_commit import UploadCommitWorker
from app.services.upload_errors import probe_timeout, upload_invalid_audio
from app.services.upload_validation import ValidationFailed
from app.services.waiting_work import LOOK_INTERVAL_S, WaitingWork
from tests.chmod_denial import without_access
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.pool_rig import no_room_question
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.tool_call_capture import bound_to
from tests.upload_commit_fixtures import (
    FakeArt,
    FakeCoverArt,
    FakeExact,
    FakeProbe,
    FakeTagWriter,
    accept,
    import_without_review,
    journal,
    make_commit_worker,
    make_ledger,
    ready_item,
    reservations,
    sha,
)
from tests.upload_publish_fixtures import make_publisher, prepared_commit
from tests.upload_recovery_fixtures import WITH_ART
from tests.upload_validation_fixtures import BOOT, DEAD_BOOT, every_look_raises, item_row


def _ready(db: OwnedTestDatabase, music: "Path", **kwargs: object) -> dict:
    return ready_item(db, music / ".uploads", **kwargs)


def _decoding(**kwargs: object) -> dict[str, object]:
    """A staged identity without a current exact hash, so the import decodes its copy."""
    return {
        "identity": AudioIdentity(
            exact=ExactUnavailable("failed", "timeout"),
            tool_versions="ffmpeg 8.1",
            computed_at=1700,
        ),
        **kwargs,
    }


def _assert_back_to_review(db: OwnedTestDatabase, commit: dict, code: str) -> None:
    item = item_row(db, commit)
    assert (item["state"], item["review_version"]) == ("review_ready", 1)
    assert (item["error_code"], item["error_retryable"]) == (code, 1)
    assert item["error_message"] and "/" not in item["error_message"]
    assert item["lease_boot_id"] is None
    row = journal(db, commit)
    assert (row["state"], row["error_code"], row["lease_boot_id"]) == ("failed", code, None)
    assert not commit["work"].exists()
    assert commit["source"].read_bytes() == commit["content"]
    assert [r["purpose"] for r in reservations(db, commit["owner_id"])] == ["upload_source"]


def test_no_room_for_the_work_copy_returns_the_item_to_review(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    commit = accept(db, _ready(db, music))

    outcome = make_commit_worker(db, music, ledger=make_ledger(db, music, free=0)).process_one()

    assert outcome == "failed"
    _assert_back_to_review(db, commit, "insufficient_storage")


def test_a_failed_tag_write_returns_the_item_to_review(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    commit = accept(db, _ready(db, music), write_tags=True, edits={"title": "T"})
    writer = FakeTagWriter()
    writer.raises = TagWriteError("ffmpeg exited 1 for /secret/path")

    assert make_commit_worker(db, music, tag_writer=writer).process_one() == "failed"

    _assert_back_to_review(db, commit, "tag_write_failed")


def test_a_full_disk_while_copying_returns_the_item_to_review(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    commit = accept(db, _ready(db, music), write_tags=True, edits={"title": "T"})
    writer = FakeTagWriter()
    writer.raises = OSError(errno.ENOSPC, "No space left on device")

    assert make_commit_worker(db, music, tag_writer=writer).process_one() == "failed"

    _assert_back_to_review(db, commit, "insufficient_storage")


def test_a_failed_reprobe_returns_the_item_to_review(db: OwnedTestDatabase, music: "Path") -> None:
    commit = accept(db, _ready(db, music))

    outcome = make_commit_worker(
        db, music, probe=FakeProbe(ValidationFailed(probe_timeout()))
    ).process_one()

    assert outcome == "failed"
    _assert_back_to_review(db, commit, "probe_timeout")


PREPARED_UNREADABLE = "The server couldn't read the file after preparing it."


def test_a_prepared_copy_that_cannot_be_read_returns_the_item_to_review_with_its_own_error(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    # The upload already passed its check, so the checker's "not a readable
    # audio file" is not passed through; the import step has its own retryable
    # code and message.
    commit = accept(db, _ready(db, music), write_tags=True, edits={"title": "T"})

    outcome = make_commit_worker(
        db, music, probe=FakeProbe(ValidationFailed(upload_invalid_audio()))
    ).process_one()

    assert outcome == "failed"
    _assert_back_to_review(db, commit, "upload_prepared_unreadable")
    assert item_row(db, commit)["error_message"] == PREPARED_UNREADABLE
    assert journal(db, commit)["error_code"] == "upload_prepared_unreadable"


def test_the_prepared_copy_error_is_retryable_with_the_owners_wording() -> None:
    error = upload_errors.upload_prepared_unreadable()
    assert (error.code, error.message, error.retryable) == (
        "upload_prepared_unreadable",
        PREPARED_UNREADABLE,
        True,
    )


def test_output_larger_than_its_reservation_is_refused(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    commit = accept(
        db, _ready(db, music, content=b"x" * 100), write_tags=True, edits={"title": "T"}
    )

    outcome = make_commit_worker(
        db, music, tag_writer=FakeTagWriter(extra=b"y" * (4 * 1024 * 1024))
    ).process_one()

    assert outcome == "failed"
    _assert_back_to_review(db, commit, "tag_write_failed")


def test_an_unexpected_error_returns_the_item_to_review(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    commit = accept(db, _ready(db, music, **_decoding()))
    exact = FakeExact()
    exact.result = RuntimeError("boom")

    assert make_commit_worker(db, music, exact=exact).process_one() == "failed"

    _assert_back_to_review(db, commit, "upload_commit_failed")


def test_a_missing_staged_source_fails_the_item_for_a_new_transfer(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    commit = accept(db, _ready(db, music))
    commit["source"].unlink()

    assert make_commit_worker(db, music).process_one() == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_retryable"]) == (
        "failed",
        "upload_source_missing",
        1,
    )
    assert (journal(db, commit)["state"], journal(db, commit)["error_code"]) == (
        "failed",
        "upload_source_missing",
    )
    assert not commit["work"].exists()


def _warnings(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.levelno >= logging.WARNING]


def test_a_staged_source_that_cannot_be_looked_at_returns_the_item_to_review(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    commit = accept(db, _ready(db, music))
    fault = OSError(errno.EIO, "Input/output error", str(commit["source"]))

    with monkeypatch.context() as failing:
        every_look_raises(failing, commit["source"], fault)
        assert make_commit_worker(db, music).process_one() == "failed"

    _assert_back_to_review(db, commit, "upload_commit_failed")
    assert _warnings(caplog) == ["upload commit step failed: EIO"]


def test_a_hand_over_that_fails_on_the_disk_logs_the_fault_and_no_path(
    db: OwnedTestDatabase, music: Path, caplog: pytest.LogCaptureFixture
) -> None:
    accept(db, _ready(db, music))

    def publisher(prepared: dict) -> NoReturn:
        raise OSError(errno.EROFS, "Read-only file system", prepared["final_path"])

    assert make_commit_worker(db, music, after_prepared=publisher).process_one() == "error"

    assert _warnings(caplog) == ["upload commit hand-over failed: EROFS"]


def test_a_work_path_outside_the_owners_stage_is_never_written(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    commit = accept(db, _ready(db, music))
    outside = music / "victim.flac"
    outside.write_bytes(b"not ours")
    sql(db, "UPDATE upload_commit_journal SET work_path = ?", (str(outside),))

    assert make_commit_worker(db, music).process_one() == "failed"

    assert outside.read_bytes() == b"not ours"
    assert journal(db, commit)["state"] == "failed"


def test_a_staged_source_outside_the_owners_stage_is_never_read(
    db: OwnedTestDatabase, music: "Path", tmp_path: "Path"
) -> None:
    commit = accept(db, _ready(db, music))
    foreign = tmp_path / "elsewhere.flac"
    foreign.write_bytes(b"someone else's")
    sql(db, "UPDATE upload_commit_journal SET source_path = ?", (str(foreign),))

    assert make_commit_worker(db, music).process_one() == "failed"

    assert not commit["work"].exists()
    assert journal(db, commit)["state"] == "failed"
    assert foreign.read_bytes() == b"someone else's"


def test_a_failure_before_prepared_never_removes_the_staged_source(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    commit = accept(
        db, _ready(db, music, content=b"keep me"), write_tags=True, edits={"title": "T"}
    )
    before = sha(commit["source"])
    writer = FakeTagWriter()
    writer.raises = TagWriteError("x")

    make_commit_worker(db, music, tag_writer=writer).process_one()

    assert sha(commit["source"]) == before


def test_a_failure_releases_artwork_this_operation_created(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    """Newly created art is removed only through release_if_unreferenced."""
    commit = accept(db, _ready(db, music, **_decoding()))
    covers, exact = FakeCoverArt(first_id=500), FakeExact()
    exact.result = RuntimeError("boom")

    outcome = make_commit_worker(
        db,
        music,
        probe=FakeProbe(copy.deepcopy(WITH_ART)),
        art=FakeArt(b"img"),
        cover_art=covers,
        exact=exact,
    ).process_one()

    assert outcome == "failed"
    assert covers.released == [500]
    _assert_back_to_review(db, commit, "upload_commit_failed")


def test_a_rerun_whose_release_of_earlier_art_fails_keeps_that_art_named(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    """The re-run gives back the art an earlier run created before it registers
    its own; when that release fails, the step fails and the journal still
    names the earlier art, so a later pass can release it."""
    commit = accept(db, _ready(db, music), lease=DEAD_BOOT)
    sql(db, "UPDATE upload_commit_journal SET cover_art_id = 499, cover_art_created = 1")
    covers = FakeCoverArt(first_id=500)

    def refuse(cover_art_id: int, **kwargs: object) -> NoReturn:
        covers.released.append(cover_art_id)
        raise OSError("busy")

    covers.release_for_commit = refuse

    assert (
        make_commit_worker(
            db,
            music,
            probe=FakeProbe(copy.deepcopy(WITH_ART)),
            art=FakeArt(b"img"),
            cover_art=covers,
        ).process_one()
        == "failed"
    )

    assert covers.calls == []  # nothing registered
    row = journal(db, commit)
    assert (row["state"], row["cover_art_id"], row["cover_art_created"]) == ("failed", 499, 1)
    _assert_back_to_review(db, commit, "upload_commit_failed")


def test_a_failure_never_releases_shared_artwork(db: OwnedTestDatabase, music: "Path") -> None:
    commit = accept(db, _ready(db, music, **_decoding()))
    covers, exact = FakeCoverArt(first_id=500), FakeExact()
    covers.add_album_art_with_status(b"img", owner_id=db.owner_id)  # another track's cover
    exact.result = RuntimeError("boom")

    make_commit_worker(
        db,
        music,
        probe=FakeProbe(copy.deepcopy(WITH_ART)),
        art=FakeArt(b"img"),
        cover_art=covers,
        exact=exact,
    ).process_one()

    assert covers.released == []
    assert journal(db, commit)["state"] == "failed"


# ── crash and re-claim ──────────────────────────────────────────────────────


def test_a_commit_leased_by_a_dead_boot_is_claimed_and_rerun(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    commit = accept(db, _ready(db, music, content=b"audio-A"), lease=DEAD_BOOT)
    sql(db, "UPDATE upload_commit_journal SET lease_boot_id = ?", (DEAD_BOOT,))
    commit["work"].write_bytes(b"half-written by the dead run")

    assert make_commit_worker(db, music).process_one() == "prepared"

    assert commit["work"].read_bytes() == b"audio-A"
    assert journal(db, commit)["state"] == "prepared"


def test_a_commit_this_boot_is_working_on_is_not_claimed_twice(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    accept(db, _ready(db, music), lease=BOOT)
    sql(db, "UPDATE upload_commit_journal SET lease_boot_id = ?", (BOOT,))

    assert make_commit_worker(db, music).process_one() == "idle"


def test_a_stop_mid_step_writes_nothing_further(db: OwnedTestDatabase, music: "Path") -> None:
    commit = accept(db, _ready(db, music))
    worker = None
    probe = FakeProbe()

    def stop_the_worker() -> None:  # the worker is built after the probe it is given
        must(worker).request_stop()

    probe.mid = stop_the_worker
    worker = make_commit_worker(db, music, probe=probe)

    assert worker.process_one() == "interrupted"

    row = journal(db, commit)
    assert (row["state"], row["final_metadata"]) == ("committing", None)
    assert item_row(db, commit)["state"] == "committing"


def test_the_next_boot_finishes_what_a_stop_interrupted(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    commit = accept(db, _ready(db, music, content=b"audio-A"))
    worker = None
    probe = FakeProbe()

    def stop_the_worker() -> None:  # the worker is built after the probe it is given
        must(worker).request_stop()

    probe.mid = stop_the_worker
    worker = make_commit_worker(db, music, probe=probe)
    worker.process_one()

    assert make_commit_worker(db, music, boot_id="boot-next").process_one() == "prepared"

    assert commit["work"].read_bytes() == b"audio-A"
    assert journal(db, commit)["state"] == "prepared"


def test_a_new_attempt_clears_the_previous_attempts_error(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    """After a failed attempt the next accepted commit must not keep showing
    the old error."""
    from app.library import Library
    from app.models.uploads import CommitRequest
    from app.services.upload_commit import accept as accept_commit

    commit = accept(db, _ready(db, music))
    make_commit_worker(db, music, ledger=make_ledger(db, music, free=0)).process_one()
    assert item_row(db, commit)["error_code"] == "insufficient_storage"

    request = CommitRequest.model_validate(
        {
            "operation_uuid": "44444444-4444-4444-8444-444444444444",
            "base_review_version": 1,
            "edits": {},
            "write_tags": False,
            "acknowledged_duplicates": {"library_tracks": [], "staged_items": []},
        }
    )
    status, row = accept_commit(
        Library(db, commit["owner_id"]),
        request,
        commit["item_uuid"],
        uploads_root=music / ".uploads",
        now=2_000_000_000,
    )

    assert (status, row["state"]) == (202, "committing")
    item = item_row(db, commit)
    assert (item["error_code"], item["error_message"], item["error_retryable"]) == (
        None,
        None,
        None,
    )


def test_a_work_copy_that_cannot_be_removed_keeps_its_quota(
    db: OwnedTestDatabase, music: "Path", monkeypatch: pytest.MonkeyPatch
) -> None:
    """A leftover work file must stay counted until it is gone."""
    from app.services import upload_commit

    commit = accept(db, _ready(db, music, **_decoding(content=b"x" * 100)))
    monkeypatch.setattr(upload_commit, "remove_verified", lambda files, path: False)
    exact = FakeExact()
    exact.result = RuntimeError("boom")

    assert make_commit_worker(db, music, exact=exact).process_one() == "failed"

    assert commit["work"].exists()
    assert journal(db, commit)["state"] == "failed"
    rows = reservations(db, commit["owner_id"])
    assert {
        "purpose": "upload_work",
        "subject_ref": commit["op"],
        "bytes": 100,
        "lease_boot_id": None,
    } in rows


def test_a_full_storage_limit_neither_refuses_a_commit_nor_reveals_other_users_totals(
    db: OwnedTestDatabase, music: "Path"
) -> None:
    """Another user's staged bytes never reach this user's item. A commit is
    admitted against the free-disk floor only, so a storage limit with too
    little room left for the work copy does not refuse it at all: no refusal, no
    figure. (The commit's remaining refusal, the disk floor, keeps its fixed
    text: test_upload_commit_quota.py.)"""
    from app.core.storage_limit import StorageLimitKind
    from tests.owned_database import add_test_user

    other = add_test_user(db, "sam")
    commit = accept(db, _ready(db, music, content=b"x" * 100))
    used = sum(r["bytes"] for r in reservations(db, commit["owner_id"]))
    # Leaves 50 bytes of the limit: too few for the work copy.
    db.set_storage_limit(StorageLimitKind.BYTES, used + 50, owner_id=commit["owner_id"])
    others_bytes = 10**10
    sql(
        db,
        "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, created_at)"
        " VALUES (?, 'upload_source', 'theirs', ?, 1)",
        (other, others_bytes),
    )

    assert make_commit_worker(db, music).process_one() == "prepared"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_message"]) == ("committing", None, None)


def test_a_step_killed_by_a_shutdown_says_so_and_not_that_it_failed(
    db: OwnedTestDatabase, music: "Path", caplog: pytest.LogCaptureFixture
) -> None:
    """A shutdown kills the tag write under way; the step's log
    line says it was stopped by the shutdown, not that the commit failed."""
    commit = accept(db, _ready(db, music), edits={"title": "New"}, write_tags=True)
    worker = None

    @bound_to(write_metadata_tags)
    def killed_tag_write(source: object, dest: object, tags: object, **kwargs: object) -> NoReturn:
        must(worker).request_stop()  # shutdown: stop first, then the registry kills the process
        raise TagWriteError("tag write failed")

    worker = make_commit_worker(db, music, tag_writer=killed_tag_write)

    with caplog.at_level("INFO"), caplog.at_level("INFO", logger="uvicorn.error"):
        worker.process_one()

    lines = [r.getMessage() for r in caplog.records if r.name == "app.services.upload_commit"]
    assert not [line for line in lines if "failed" in line]
    # The operator sees it at the default level (the operator log).
    operator = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
    assert any("stopped" in line and "shutdown" in line for line in operator)
    assert all("/" not in line for line in operator)
    assert item_row(db, commit)["state"] == "committing"


def test_a_staged_file_that_changed_after_it_was_received_names_the_user_to_the_operator(
    db: OwnedTestDatabase, music: "Path", caplog: pytest.LogCaptureFixture
) -> None:
    commit = accept(db, _ready(db, music))
    sql(
        db,
        "UPDATE upload_items SET received_sha256 = ? WHERE owner_id = ? AND item_uuid = ?",
        ("0" * 64, commit["owner_id"], commit["item_uuid"]),
    )

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert make_commit_worker(db, music).process_one() == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"]) == ("failed", "upload_digest_mismatch")
    lines = [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "changed on the server's disk" in r.getMessage()
    ]
    assert lines == [
        "A staged upload file of user {} changed on the server's disk after it was received, so"
        " it was not imported. Check the disk and anything else that writes to the uploads"
        " folder.".format(commit["owner_id"])
    ]
    assert str(music) not in caplog.text


# ── the reason a failed automatic import is held for review ──────────────────


def _decided_by(db: OwnedTestDatabase, commit: dict, who: str) -> dict:
    sql(
        db,
        "UPDATE upload_commit_journal SET decided_by = ? WHERE owner_id = ? AND operation_uuid = ?",
        (who, commit["owner_id"], commit["op"]),
    )
    return commit


@pytest.mark.parametrize("who", ["server", "user"])
def test_a_failed_import_of_an_import_without_review_upload_is_held_as_import_failed(
    db: OwnedTestDatabase, music: Path, who: str
) -> None:
    # "user" is a person's Try again of an item held after a failed import: it
    # keeps its place under "Try again (N)" when it fails once more.
    commit = _decided_by(db, accept(db, import_without_review(db, _ready(db, music))), who)

    outcome = make_commit_worker(db, music, ledger=make_ledger(db, music, free=0)).process_one()

    assert outcome == "failed"
    _assert_back_to_review(db, commit, "insufficient_storage")
    assert item_row(db, commit)["hold_reason"] == HoldReason.IMPORT_FAILED


def test_a_failed_import_of_a_reviewed_upload_has_no_hold_reason(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, _ready(db, music))

    assert (
        make_commit_worker(db, music, ledger=make_ledger(db, music, free=0)).process_one()
        == "failed"
    )

    _assert_back_to_review(db, commit, "insufficient_storage")
    assert item_row(db, commit)["hold_reason"] is None


def test_a_failed_automatic_import_that_ends_failed_has_no_hold_reason(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = _decided_by(db, accept(db, import_without_review(db, _ready(db, music))), "server")
    commit["source"].unlink()

    assert make_commit_worker(db, music).process_one() == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["hold_reason"]) == (
        "failed",
        "upload_source_missing",
        None,
    )


_WIRE_NAME = re.compile(r"\b(?:{})\b".format("|".join(reason.value for reason in HoldReason)))
_APP = Path(__file__).resolve().parents[1] / "app"
_THE_TWO_HOMES = {_APP / "core" / "upload_states.py", _APP / "database" / "init.sql"}


def test_no_hold_reason_is_written_out_in_the_server_outside_its_two_homes() -> None:
    written_out = []
    for path in sorted(_APP.rglob("*")):
        if not path.is_file() or path in _THE_TWO_HOMES or path.suffix not in (".py", ".sql"):
            continue
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if _WIRE_NAME.search(line):
                written_out.append(f"{path.relative_to(_APP)}:{number}")
    assert any(
        _WIRE_NAME.search(line)
        for line in (_APP / "core" / "upload_states.py").read_text().splitlines()
    )
    assert written_out == []


# ── a failure that the full database could not record yet ────────────────────


UNRECORDED_LINE = (
    "An upload's failed import could not be recorded now (the disk is full); it is "
    "tried again later."
)


def _full_database_at_the_failure(
    db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch, full: list[bool]
) -> None:
    """The failure's write and the lease's release raise SQLite's full-disk
    error while ``full[0]``."""
    for name in ("fail_upload_commit", "release_upload_commit_lease"):
        real = getattr(db, name)

        def refusing(
            *args: object, _real: Callable[..., object] = real, **kwargs: object
        ) -> object:
            if full[0]:
                raise sqlite_error("database or disk is full")
            return _real(*args, **kwargs)

        monkeypatch.setattr(db, name, refusing)


def test_full_database_defers_prepare_failure_without_rebuilding_work(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    commit = accept(db, _ready(db, music), write_tags=True, edits={"title": "T"})
    writer = FakeTagWriter()
    writer.raises = OSError(errno.ENOSPC, "No space left on device")
    now = [0.0]
    waiting = WaitingWork(clock=lambda: now[0], reader=no_room_question)
    worker = make_commit_worker(db, music, tag_writer=writer, waiting_work=waiting)
    full = [True]
    _full_database_at_the_failure(db, monkeypatch, full)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert worker.process_one() == "error"

        # Nothing was recorded, and the claim stays this boot's: no claim takes
        # it to prepare it again.
        item = item_row(db, commit)
        assert (item["state"], item["lease_boot_id"]) == ("committing", BOOT)
        assert (journal(db, commit)["state"], journal(db, commit)["lease_boot_id"]) == (
            "committing",
            BOOT,
        )
        assert sorted(r["purpose"] for r in reservations(db, commit["owner_id"])) == [
            "upload_source",
            "upload_work_reserve",
        ]
        assert worker.process_one() == "idle"

        now[0] = LOOK_INTERVAL_S - 1
        waiting.pass_due(now[0])
        assert worker.process_one() == "idle"

        now[0] = LOOK_INTERVAL_S
        waiting.pass_due(now[0])
        assert worker.process_one() == "error"  # still full: it waits again
        assert item_row(db, commit)["state"] == "committing"

        full[0] = False
        now[0] = 2 * LOOK_INTERVAL_S
        waiting.pass_due(now[0])
        assert worker.process_one() == "failed"

    _assert_back_to_review(db, commit, "insufficient_storage")
    assert len(writer.calls) == 1  # the work copy was never made again
    lines = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
    assert lines.count(UNRECORDED_LINE) == 1
    now[0] = 3 * LOOK_INTERVAL_S
    waiting.pass_due(now[0])
    assert worker.process_one() == "idle"  # recorded once: nothing waits any more


def _scripted(
    db: OwnedTestDatabase, monkeypatch: pytest.MonkeyPatch, **scripts: list[str | bool | None]
) -> None:
    """Each named database write follows its script, one entry per call:
    ``"full"`` or ``"busy"`` raises SQLite's answer, ``False`` answers that
    nothing was written, ``None`` (or an empty script) is the real write."""
    errors = {"full": "database or disk is full", "busy": "database is locked"}
    for name, script in scripts.items():
        real = getattr(db, name)

        def scripted(
            *args: object,
            _real: Callable[..., object] = real,
            _script: list[str | bool | None] = script,
            **kwargs: object,
        ) -> object:
            step = _script.pop(0) if _script else None
            if step in errors:
                raise sqlite_error(errors[step])
            if step is False:
                return False
            return _real(*args, **kwargs)

        monkeypatch.setattr(db, name, scripted)


def _waiting_failure(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    **scripts: list[str | bool | None],
) -> tuple[dict, FakeTagWriter, WaitingWork, UploadCommitWorker, Callable[[], None]]:
    """An import whose tag write met a full disk and whose failure the full
    database refused: it waits on a list with a fake clock."""
    commit = accept(db, _ready(db, music), write_tags=True, edits={"title": "T"})
    writer = FakeTagWriter()
    writer.raises = OSError(errno.ENOSPC, "No space left on device")
    clock = [0.0]
    waiting = WaitingWork(clock=lambda: clock[0], reader=no_room_question)
    worker = make_commit_worker(db, music, tag_writer=writer, waiting_work=waiting)
    scripts.setdefault("fail_upload_commit", [])
    scripts["fail_upload_commit"].insert(0, "full")
    _scripted(db, monkeypatch, **scripts)
    assert worker.process_one() == "error"

    def look() -> None:
        clock[0] += LOOK_INTERVAL_S
        waiting.pass_due(clock[0])

    return commit, writer, waiting, worker, look


def _leases(db: OwnedTestDatabase, commit: dict) -> tuple[object, object]:
    return item_row(db, commit)["lease_boot_id"], journal(db, commit)["lease_boot_id"]


def test_a_busy_late_record_records_again_without_preparing_again(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        commit, writer, waiting, worker, look = _waiting_failure(
            db, music, monkeypatch, fail_upload_commit=["busy"]
        )

        look()
        assert worker.process_one() == "error"  # busy: the record waits on, the claim is kept
        assert _leases(db, commit) == (BOOT, BOOT)
        assert sorted(r["purpose"] for r in reservations(db, commit["owner_id"])) == [
            "upload_source",
            "upload_work_reserve",
        ]
        assert worker.process_one() == "idle"

        look()
        assert worker.process_one() == "failed"

    _assert_back_to_review(db, commit, "insufficient_storage")
    assert len(writer.calls) == 1  # the work copy was never made again
    lines = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
    assert lines.count(UNRECORDED_LINE) == 1
    assert waiting._entries == {}  # recorded: the wait has ended


def test_a_late_record_no_longer_ours_keeps_its_release_retry_when_the_release_is_busy(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit, _, waiting, worker, look = _waiting_failure(
        db, music, monkeypatch, fail_upload_commit=[False], release_upload_commit_lease=["busy"]
    )

    look()
    assert worker.process_one() == "busy"  # the release was busy once, then landed

    assert _leases(db, commit) == (None, None)
    assert [r["purpose"] for r in reservations(db, commit["owner_id"])] == ["upload_source"]
    assert waiting._entries == {}  # nothing is owed any more


def test_a_release_the_full_database_refused_waits_until_it_lands(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit, writer, waiting, worker, look = _waiting_failure(
        db,
        music,
        monkeypatch,
        fail_upload_commit=[False],
        release_upload_commit_lease=["full", "full"],
    )

    look()
    assert worker.process_one() == "error"  # not recorded, and the release refused: it waits
    assert _leases(db, commit) == (BOOT, BOOT)
    assert worker.process_one() == "idle"

    look()
    assert worker.process_one() == "error"  # still full
    assert _leases(db, commit) == (BOOT, BOOT)

    look()
    assert worker.process_one() == "error"  # the release landed: claimable again
    assert _leases(db, commit) == (None, None)
    assert waiting._entries == {}
    assert len(writer.calls) == 1


def test_a_late_record_of_a_work_copy_not_removed_keeps_its_quota(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services import upload_commit

    monkeypatch.setattr(upload_commit, "remove_verified", lambda files, path: False)
    commit, _, _waiting, worker, look = _waiting_failure(db, music, monkeypatch)

    look()
    assert worker.process_one() == "failed"

    assert journal(db, commit)["state"] == "failed"
    assert any(
        r["purpose"] == "upload_work" and r["subject_ref"] == commit["op"]
        for r in reservations(db, commit["owner_id"])
    )


def test_a_stopped_worker_takes_no_waiting_record_back(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit, _, _waiting, worker, look = _waiting_failure(db, music, monkeypatch)
    worker.request_stop()

    look()

    assert worker.held_work_level() is None
    assert worker.process_one() == "idle"
    assert item_row(db, commit)["state"] == "committing"


def _unfinished_line(commit: dict) -> str:
    return (
        f"An upload's import of user {commit['owner_id']} could not be finished now;"
        " it is tried again later."
    )


def _unfinished_import(
    db: OwnedTestDatabase, music: Path, calls: list[str]
) -> tuple[dict, WaitingWork, UploadCommitWorker]:
    """An import whose first two hand-overs cannot record their outcome; it
    waits on a list with a fake clock."""
    commit = accept(db, _ready(db, music))
    real = make_publisher(db, music)

    def publisher(prepared: dict) -> str:
        calls.append(prepared["operation_uuid"])
        return "error" if len(calls) <= 2 else real(prepared)

    now = [0.0]
    waiting = WaitingWork(clock=lambda: now[0], reader=no_room_question)
    worker = make_commit_worker(db, music, waiting_work=waiting, after_prepared=publisher)
    return commit, waiting, worker


def test_an_import_whose_outcome_could_not_be_recorded_waits_on_the_list_and_is_told_once(
    db: OwnedTestDatabase, music: Path, caplog: pytest.LogCaptureFixture
) -> None:
    calls: list[str] = []
    commit, waiting, worker = _unfinished_import(db, music, calls)

    with caplog.at_level(logging.INFO, logger="uvicorn.error"):
        assert worker.process_one() == "error"
        assert worker.held_work_level() is None
        assert worker.process_one() == "idle"  # no try before the list hands it back

        waiting.pass_due(LOOK_INTERVAL_S - 1)
        assert worker.process_one() == "idle"

        waiting.pass_due(LOOK_INTERVAL_S)
        assert worker.held_work_level() == "interactive"
        assert worker.process_one() == "error"
        assert len(calls) == 2

        waiting.pass_due(2 * LOOK_INTERVAL_S)
        assert worker.process_one() == "imported"

    assert item_row(db, commit)["state"] == "imported"
    lines = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
    assert lines.count(_unfinished_line(commit)) == 1
    assert waiting._entries == {}


def test_a_stopped_importer_takes_no_unfinished_import_back(
    db: OwnedTestDatabase, music: Path
) -> None:
    calls: list[str] = []
    commit, waiting, worker = _unfinished_import(db, music, calls)
    assert worker.process_one() == "error"
    worker.request_stop()

    waiting.pass_due(LOOK_INTERVAL_S)

    assert worker.held_work_level() is None
    assert worker.process_one() == "idle"
    assert item_row(db, commit)["state"] == "committing"


# ── a library folder the server cannot use: one operator line per owner ──────


def _dangling_library(db: OwnedTestDatabase, music: Path) -> Path:
    """The owner's library folder is a link inside the music folder to nothing."""
    from tests.upload_commit_fixtures import library_root

    root = library_root(db, music, db.owner_id)
    root.symlink_to(music / "gone", target_is_directory=True)
    return root


def _unusable_library_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "library" in r.getMessage()
    ]


REFUSED = (
    "The server doesn't have permission to read this music. The server's admin needs to fix it."
)


@pytest.fixture
def fresh_names(monkeypatch: pytest.MonkeyPatch) -> None:
    """A fresh record of the paths already named, so a test counts its own lines."""
    from app.core import permission_refusal

    monkeypatch.setattr(permission_refusal, "_named", permission_refusal.NamedPaths(limit=1000))


def _permission_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "Permission refused for user" in r.getMessage()
    ]


def _assert_the_permission_sentence(
    db: OwnedTestDatabase,
    commit: dict,
    root: Path,
    caplog: pytest.LogCaptureFixture,
    tmp_path: Path,
) -> None:
    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_message"], item["error_retryable"]) == (
        "review_ready",
        "permission_refused",
        REFUSED,
        0,
    )
    [line] = _permission_lines(caplog)
    assert f'on "{root.name}" in the music folder: the server tried to enter the folder' in line
    assert '"Permission denied"' in line
    assert not [
        line
        for line in _unusable_library_lines(caplog)
        if "could not be placed in the music library folder" in line
    ]
    assert str(tmp_path) not in caplog.text


def test_a_dangling_library_folder_is_named_once_per_owner_for_the_operator(
    db: OwnedTestDatabase, music: Path, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    root = _dangling_library(db, music)
    first = accept(db, _ready(db, music))
    second = accept(db, _ready(db, music))
    worker = make_commit_worker(db, music)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert worker.process_one() == "failed"
        assert worker.process_one() == "failed"

    states = {item_row(db, c)["error_code"] for c in (first, second)}
    assert states == {"library_folder_unusable"}
    for commit in (first, second):
        item = item_row(db, commit)
        assert (item["state"], item["error_retryable"]) == ("review_ready", 0)
        assert item["error_message"] == (
            "This account's music folder on the server is not usable. "
            "The server's admin needs to fix it."
        )
        assert "Try again" not in item["error_message"]
    assert _unusable_library_lines(caplog) == [
        f"An upload of user {db.owner_id} could not be placed in the music library folder "
        f"{root.name}: the folder cannot be read or leads nowhere. Uploads of this user "
        "fail until the folder can be read again."
    ]
    assert str(tmp_path) not in caplog.text


def test_a_second_boot_names_the_folder_again(
    db: OwnedTestDatabase, music: Path, caplog: pytest.LogCaptureFixture
) -> None:
    _dangling_library(db, music)
    accept(db, _ready(db, music))
    accept(db, _ready(db, music))

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert make_commit_worker(db, music).process_one() == "failed"
        assert make_commit_worker(db, music).process_one() == "failed"

    assert len(_unusable_library_lines(caplog)) == 2


def _refuse_the_library_folder(root: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """The library folder's own entry is refused, as when the server may not
    search the folder that holds it; a folder whose entry is refused cannot be
    entered either."""
    real_lstat = os.lstat
    refused = {os.fspath(root), os.path.join(os.fspath(root), ".")}

    def refuse_the_library_folder(
        path: str | os.PathLike[str], *, dir_fd: int | None = None
    ) -> stat_result:
        if os.fspath(path) in refused:
            raise PermissionError(errno.EACCES, "Permission denied")
        return real_lstat(path, dir_fd=dir_fd)

    monkeypatch.setattr(os, "lstat", refuse_the_library_folder)


def test_an_unreadable_library_folder_gives_the_permission_sentence_and_one_line(
    db: OwnedTestDatabase,
    music: Path,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    monkeypatch: pytest.MonkeyPatch,
    fresh_names: None,
) -> None:
    from tests.upload_commit_fixtures import library_root

    root = library_root(db, music, db.owner_id)
    root.mkdir()
    commit = accept(db, _ready(db, music))
    _refuse_the_library_folder(root, monkeypatch)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert make_commit_worker(db, music).process_one() == "failed"

    _assert_the_permission_sentence(db, commit, root, caplog, tmp_path)


def test_two_refused_commits_of_one_folder_write_one_line(
    db: OwnedTestDatabase,
    music: Path,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    monkeypatch: pytest.MonkeyPatch,
    fresh_names: None,
) -> None:
    from tests.upload_commit_fixtures import library_root

    root = library_root(db, music, db.owner_id)
    root.mkdir()
    first = accept(db, _ready(db, music))
    second = accept(db, _ready(db, music))
    _refuse_the_library_folder(root, monkeypatch)
    worker = make_commit_worker(db, music)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert worker.process_one() == "failed"
        assert worker.process_one() == "failed"

    for commit in (first, second):
        assert item_row(db, commit)["error_code"] == "permission_refused"
    assert len(_permission_lines(caplog)) == 1


def test_another_refused_path_does_not_blame_the_library_folder(
    db: OwnedTestDatabase, music: Path, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    """The staged source outside the owner's stage is also a refused path, and the
    library folder is fine: no line says it cannot be read."""
    accept(db, _ready(db, music))
    foreign = tmp_path / "elsewhere.flac"
    foreign.write_bytes(b"someone else's")
    sql(db, "UPDATE upload_commit_journal SET source_path = ?", (str(foreign),))

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert make_commit_worker(db, music).process_one() == "failed"

    assert _unusable_library_lines(caplog) == []


def test_a_final_name_outside_the_library_does_not_blame_the_library_folder(
    db: OwnedTestDatabase,
    music: Path,
    caplog: pytest.LogCaptureFixture,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    accept(db, _ready(db, music))
    from app.services import upload_placement

    def outside(final: object, root: object) -> NoReturn:
        raise upload_placement.PathEscapesRoot("journaled final name is not a plain file")

    monkeypatch.setattr(upload_placement, "assert_final_within", outside)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert make_commit_worker(db, music).process_one() == "failed"

    assert _unusable_library_lines(caplog) == []


def test_a_library_folder_the_server_cannot_enter_gives_the_permission_sentence(
    db: OwnedTestDatabase,
    music: Path,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
    monkeypatch: pytest.MonkeyPatch,
    fresh_names: None,
) -> None:
    """The folder's own entry reads fine and resolves, but its search right is
    denied: placing a file inside fails with the plain refusal, the person
    reads the permission sentence and the operator gets one line naming the folder."""
    from app.services import upload_placement
    from tests.upload_commit_fixtures import library_root

    root = library_root(db, music, db.owner_id)
    root.mkdir()
    commit = accept(db, _ready(db, music))
    real_lstat = os.lstat
    inside_the_folder = os.path.join(os.fspath(root), ".")

    def refuse_to_enter(
        path: str | os.PathLike[str], *args: object, **kwargs: object
    ) -> stat_result:
        if os.fspath(path) == inside_the_folder:
            raise PermissionError(errno.EACCES, "Permission denied")
        return real_lstat(path, *args, **kwargs)

    def plain_refusal(final: object, root_: object) -> NoReturn:
        raise upload_placement.PathEscapesRoot("journaled final name is not a plain file")

    monkeypatch.setattr(os, "lstat", refuse_to_enter)
    monkeypatch.setattr(upload_placement, "assert_final_within", plain_refusal)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert make_commit_worker(db, music).process_one() == "failed"

    _assert_the_permission_sentence(db, commit, root, caplog, tmp_path)


def test_two_workers_name_an_unusable_folder_once_per_start(
    db: OwnedTestDatabase, music: Path, caplog: pytest.LogCaptureFixture
) -> None:
    """The upload workers share one record of the owners already named, so a
    start writes one line per owner however many workers meet the folder."""
    _dangling_library(db, music)
    accept(db, _ready(db, music))
    accept(db, _ready(db, music))
    named: set[int] = set()
    first = make_commit_worker(db, music, unusable_named=named, instance=0)
    second = make_commit_worker(db, music, unusable_named=named, instance=1)

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert first.process_one() == "failed"
        assert second.process_one() == "failed"

    assert len(_unusable_library_lines(caplog)) == 1


@pytest.fixture
def closed_album_folder(monkeypatch: pytest.MonkeyPatch) -> Iterator[dict[str, Path]]:
    """The import's album folder exists at mode 000 when the destination is
    checked, under a library folder the server may enter; its mode is given
    back before the test ends. Answers the checked final path."""
    from app.services import upload_placement

    real_check = upload_placement.assert_final_within
    seen = {}

    def close_then_check(final: Path, root: Path) -> None:
        folder = Path(final).parent
        folder.mkdir(parents=True, exist_ok=True)
        closed.enter_context(without_access(folder))
        seen["final"] = Path(final)
        return real_check(final, root)

    monkeypatch.setattr(upload_placement, "assert_final_within", close_then_check)
    with contextlib.ExitStack() as closed:
        yield seen


def test_an_album_folder_the_server_cannot_enter_gives_the_permission_sentence(
    db: OwnedTestDatabase,
    music: Path,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
    closed_album_folder: dict[str, Path],
) -> None:
    commit = accept(db, _ready(db, music))

    with caplog.at_level("INFO", logger="uvicorn.error"):
        assert make_commit_worker(db, music).process_one() == "failed"

    item = item_row(db, commit)
    assert (item["state"], item["error_code"], item["error_message"], item["error_retryable"]) == (
        "review_ready",
        "permission_refused",
        REFUSED,
        0,
    )
    assert commit["source"].read_bytes() == commit["content"]
    [line] = _permission_lines(caplog)
    assert f'"{os.path.relpath(closed_album_folder["final"], music)}"' in line
    assert "the server tried to read the file's details" in line
    assert str(music) not in line


# ── an import handed back to the person starts a new retry window ───────────

_DAY = 24 * 3600
_FAIL_NOW = 1_800_000_000


def _an_old_acceptance(db: OwnedTestDatabase, commit: dict) -> None:
    """The item was accepted 8 days before the failure."""
    sql(
        db,
        "UPDATE upload_items SET progress_at = ? WHERE owner_id = ? AND item_uuid = ?",
        (_FAIL_NOW - 8 * _DAY, commit["owner_id"], commit["item_uuid"]),
    )


def _expirable(db: OwnedTestDatabase) -> list[str]:
    return [
        row["item_uuid"]
        for row in db.list_expirable_upload_items(progress_before=_FAIL_NOW - 7 * _DAY)
    ]


def test_a_commit_failing_after_a_long_wait_gets_the_full_retry_window(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, _ready(db, music), lease=BOOT)
    _an_old_acceptance(db, commit)

    assert db.fail_upload_commit(
        owner_id=commit["owner_id"],
        operation_uuid=commit["op"],
        boot_id=BOOT,
        error_code="upload_commit_failed",
        error_message="x",
        item_state="review_ready",
        reservation_id=None,
        now=_FAIL_NOW,
    )

    assert item_row(db, commit)["progress_at"] == _FAIL_NOW
    assert _expirable(db) == []


def test_a_publish_failing_after_a_long_wait_gets_the_full_retry_window(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = prepared_commit(db, music)
    _an_old_acceptance(db, commit)

    assert db.fail_upload_publish(
        owner_id=commit["owner_id"],
        operation_uuid=commit["op"],
        error_code="upload_commit_failed",
        error_message="x",
        now=_FAIL_NOW,
    )

    assert item_row(db, commit)["progress_at"] == _FAIL_NOW
    assert _expirable(db) == []


def _changed_by(
    db: OwnedTestDatabase, commit: dict, end: Callable[..., object], **how: object
) -> dict:
    """The item's columns that ``end`` changed, on an item this server leased at
    review version 4."""
    sql(
        db,
        "UPDATE upload_items SET lease_boot_id = ?, review_version = 4 WHERE item_uuid = ?",
        (BOOT, commit["item_uuid"]),
    )
    before = item_row(db, commit)
    assert end(owner_id=commit["owner_id"], operation_uuid=commit["op"], now=_FAIL_NOW, **how)
    return {name: value for name, value in item_row(db, commit).items() if value != before[name]}


def test_every_end_that_hands_an_import_back_changes_exactly_these_fields(
    db: OwnedTestDatabase, music: Path
) -> None:
    def unreviewed(content: bytes) -> dict:
        return import_without_review(db, ready_item(db, music / ".uploads", content=content))

    handed_back = {"lease_boot_id": None, "updated_at": _FAIL_NOW, "progress_at": _FAIL_NOW}
    prepare_failure = {
        "boot_id": BOOT,
        "error_code": "permission_refused",
        "error_message": "No access",
        "retryable": False,
        "reservation_id": None,
    }
    refused = {
        **handed_back,
        "review_version": 5,
        "error_code": "permission_refused",
        "error_message": "No access",
        "error_retryable": 0,
    }

    to_review = accept(db, unreviewed(b"one"), lease=BOOT)
    assert _changed_by(
        db, to_review, db.fail_upload_commit, item_state="review_ready", **prepare_failure
    ) == {**refused, "state": "review_ready", "hold_reason": "import_failed"}

    to_failed = accept(db, unreviewed(b"two"), lease=BOOT)
    assert _changed_by(
        db, to_failed, db.fail_upload_commit, item_state="failed", **prepare_failure
    ) == {**refused, "state": "failed"}

    unplaced = prepared_commit(db, music, staged=unreviewed(b"three"))
    assert _changed_by(
        db,
        unplaced,
        db.fail_upload_publish,
        error_code="insufficient_storage",
        error_message="Disk full",
    ) == {
        **handed_back,
        "state": "review_ready",
        "review_version": 5,
        "error_code": "insufficient_storage",
        "error_message": "Disk full",
        "error_retryable": 1,
        "hold_reason": "import_failed",
    }

    possible_duplicate = prepared_commit(db, music, staged=unreviewed(b"four"))
    assert _changed_by(
        db, possible_duplicate, db.record_upload_commit_conflict, track_uuids=["t"]
    ) == {**handed_back, "state": "duplicate_conflict", "conflict_track_uuids": '["t"]'}


def test_a_full_database_disk_reads_as_the_disk_full_error_like_a_full_file_disk() -> None:
    from app.services.upload_commit import _failure_for

    for exc in (
        sqlite_error("database or disk is full"),
        OSError(errno.ENOSPC, "No space left on device"),
    ):
        error, item_state = _failure_for(exc)
        assert (error.code, item_state) == ("insufficient_storage", "review_ready")

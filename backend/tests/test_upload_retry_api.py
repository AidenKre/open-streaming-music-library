"""`POST …/retry` with `{expected_review_version}`: retryable
failed/interrupted/duplicate_conflict items only. Under state CAS it
increments review_version, invalidates old commit choices, and retains the
valid source or returns allocated if retransmission is needed. Retry re-runs
the duplicate check before returning to `review_ready`. Cancelled, expired,
imported and duplicate items return 409 or the terminal receipt and are never
revived. A `duplicate_conflict` item is `validating` after retry (the worker
re-runs `find_duplicates` on the stored staged identity, without re-hashing,
then goes to `review_ready`). The body is bounded; a foreign item reads as
unknown."""

import json
import os
import shutil
import sqlite3
from collections.abc import Callable, Iterator
from os import stat_result
from pathlib import Path
from typing import TypedDict, Unpack

import pytest
from httpx import Response

import app.services.uploads
from app.services.audio_identity import AudioIdentity
from app.services.fingerprinter import Fingerprinter
from app.services.storage_ledger import UPLOAD_SOURCE
from app.services.upload_errors import UploadError, probe_timeout, upload_invalid_audio
from app.services.upload_validation import ValidationFailed
from tests.conftest import AppClient
from tests.identity_worker_fixtures import add_track, sql
from tests.rows import must
from tests.test_upload_staged_identity import _plant_identity
from tests.upload_test_fixtures import UploadApi, Wakes
from tests.upload_validation_fixtures import (
    FINGERPRINTER,
    FakeCompute,
    FakeProbe,
    StageOptions,
    exact_for,
    identity_row,
    item_row,
    make_worker,
    source_rows,
    stage_item,
)

NOW = 1_700_000_000
UNKNOWN = "00000000-0000-4000-8000-0000000000ff"


class CheckSource:
    """The check source as the routes see it: a refresh wakes the checkers."""

    def __init__(self, wakes: Wakes) -> None:
        self._wakes = wakes

    def refresh(self) -> None:
        self._wakes.wake()


class _ValidateOptions(TypedDict, total=False):
    probe: Callable[..., dict] | None
    compute: Callable[..., AudioIdentity] | None
    fingerprinter: Fingerprinter | None


class Env(UploadApi):
    def __init__(self, client: AppClient) -> None:
        super().__init__(client)
        self.wakes = Wakes()
        client.app.state.upload_validation_worker = [self.wakes]
        client.app.state.upload_sources = {"upload_check": CheckSource(self.wakes)}

    def validate(self, **kwargs: Unpack[_ValidateOptions]) -> object:
        return make_worker(self.db, self.root, **kwargs).process_one()

    def retry(self, staged_or_uuid: str | dict, version: int = 0, **kwargs: object) -> Response:
        item = staged_or_uuid if isinstance(staged_or_uuid, str) else staged_or_uuid["item_uuid"]
        kwargs.setdefault("json", {"expected_review_version": version})
        return self.client.post(f"/tracks/uploads/items/{item}/retry", **kwargs)


@pytest.fixture
def env(client: AppClient) -> Iterator[Env]:
    yield Env(client)
    client.app.state.upload_validation_worker = None


def _failed(env: Env, error: UploadError, **kwargs: Unpack[StageOptions]) -> dict:
    staged = env.stage(**kwargs)
    env.validate(probe=FakeProbe(ValidationFailed(error)))
    assert item_row(env.db, staged)["state"] == "failed"
    return staged


class _Refused(TypedDict, total=False):
    env: Env
    staged: dict


@pytest.fixture(scope="module")
def refused_item() -> _Refused:
    return {}


@pytest.fixture(scope="module")
def module_app_seed(refused_item: _Refused) -> Callable[[AppClient], None]:
    def seed(client: AppClient) -> None:
        env = Env(client)
        refused_item.update(env=env, staged=_failed(env, probe_timeout()))
        client.app.state.upload_validation_worker = (
            None  # as the env fixture does, so the app shuts down
        )

    return seed


def test_a_retryable_failure_with_its_source_goes_back_to_validation(env: Env) -> None:
    staged = _failed(env, probe_timeout(), content=b"abc")

    response = env.retry(staged, 0)

    assert response.status_code == 200, response.text
    body = response.json()
    assert (body["state"], body["review_version"], body["error"]) == ("validating", 1, None)
    assert (body["duplicate_check"], body["detected_metadata"]) == (None, None)
    assert env.wakes.count == 1
    assert source_rows(env.db, staged) == [{"purpose": UPLOAD_SOURCE, "bytes": 3}]
    env.validate()
    row = item_row(env.db, staged)
    assert (row["state"], row["review_version"]) == ("review_ready", 1)


def test_a_retry_revalidates_from_scratch(env: Env) -> None:
    staged = _failed(env, probe_timeout())
    # A stale identity row from an earlier attempt must not short-cut the probe.
    sql(
        env.db,
        "INSERT INTO upload_item_audio_identity (owner_id, item_uuid, exact_state, "
        "computed_at, fp_state) VALUES (?, ?, 'failed', 1, 'unavailable')",
        (env.admin, staged["item_uuid"]),
    )
    sql(
        env.db,
        "UPDATE upload_items SET detected_metadata = '{}' WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )

    assert env.retry(staged, 0).status_code == 200

    assert item_row(env.db, staged)["detected_metadata"] is None
    probe = FakeProbe()
    env.validate(probe=probe, compute=FakeCompute(), fingerprinter=FINGERPRINTER)
    assert len(probe.calls) == 1
    # The kept row (the newest in the table) is replaced by the one this check computed.
    fresh = must(identity_row(env.db, staged))
    assert (fresh["exact_state"], fresh["computed_at"], fresh["fp_state"]) == (
        "current",
        1700,
        "current",
    )
    assert fresh["exact_digest"] == exact_for(b"audio-A").digest


def test_a_retry_deletes_a_stale_identity_row_at_once_when_a_newer_row_exists(env: Env) -> None:
    staged = _failed(env, probe_timeout())
    sql(
        env.db,
        "INSERT INTO upload_item_audio_identity (owner_id, item_uuid, exact_state, "
        "computed_at, fp_state) VALUES (?, ?, 'failed', 1, 'unavailable')",
        (env.admin, staged["item_uuid"]),
    )
    sql(
        env.db,
        "UPDATE upload_items SET detected_metadata = '{}' WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )
    _plant_identity(env.db, env.stage(state="review_ready"), 100)
    assert env.db.upload_identity_watermark() == 100

    assert env.retry(staged, 0).status_code == 200

    assert identity_row(env.db, staged) is None
    assert env.db.upload_identity_watermark() == 100


def test_a_retryable_failure_whose_source_is_gone_returns_to_allocated(env: Env) -> None:
    staged = _failed(env, probe_timeout(), content=b"abc")
    staged["source"].unlink()

    response = env.retry(staged, 0)

    assert response.status_code == 200, response.text
    body = response.json()
    assert (body["state"], body["review_version"], body["received_bytes"], body["error"]) == (
        "allocated",
        1,
        0,
        None,
    )
    row = item_row(env.db, staged)
    assert (row["source_path"], row["received_sha256"]) == (None, None)
    assert source_rows(env.db, staged) == []
    assert env.wakes.count == 0


def test_a_source_counts_as_gone_only_while_the_uploads_folder_is_there(env: Env) -> None:
    kept = _failed(env, probe_timeout(), content=b"abc")
    lost = _failed(env, probe_timeout(), content=b"defgh")
    away = env.root.rename(env.root.with_name("away"))

    response = env.retry(kept, 0)

    assert response.status_code == 200, response.text
    body = response.json()
    assert (body["state"], body["review_version"], body["received_bytes"], body["error"]) == (
        "validating",
        1,
        3,
        None,
    )
    assert item_row(env.db, kept)["source_path"] == str(kept["source"])
    assert source_rows(env.db, kept) == [{"purpose": UPLOAD_SOURCE, "bytes": 3}]
    assert env.wakes.count == 1

    # The folder is back, but the whole folder of the other item is not in it.
    away.rename(env.root)
    shutil.rmtree(lost["source"].parent)
    assert env.retry(lost, 0).json()["state"] == "allocated"
    assert source_rows(env.db, lost) == []
    env.validate()
    assert item_row(env.db, kept)["state"] == "review_ready"


def test_a_duplicate_conflict_is_rechecked_from_the_stored_identity_without_rehashing(
    env: Env,
) -> None:
    staged = env.stage(content=b"audio-A")
    env.validate()
    stored = identity_row(env.db, staged)
    metadata = item_row(env.db, staged)["detected_metadata"]
    track = add_track(
        env.db,
        "/m/arrived.flac",
        owner_id=env.admin,
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": exact_for(b"audio-A").digest,
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "match_state": "current",
        },
    )
    sql(
        env.db,
        "UPDATE upload_items SET state = 'duplicate_conflict', conflict_track_uuids = ? "
        "WHERE item_uuid = ?",
        (json.dumps([track]), staged["item_uuid"]),
    )

    response = env.retry(staged, 0)

    assert response.status_code == 200, response.text
    assert (response.json()["state"], response.json()["duplicate_check"]) == ("validating", None)
    assert identity_row(env.db, staged) == stored
    assert item_row(env.db, staged)["detected_metadata"] == metadata
    assert item_row(env.db, staged)["conflict_track_uuids"] is None
    probe, compute = FakeProbe(), FakeCompute()
    env.validate(probe=probe, compute=compute)
    assert (probe.calls, compute.calls) == ([], [])
    item = env.client.get(f"/tracks/uploads/items/{staged['item_uuid']}").json()
    assert (item["state"], item["review_version"]) == ("review_ready", 1)
    assert [m["track_uuid"] for m in item["duplicate_check"]["matches"]] == [track]


def test_a_stale_review_version_is_a_conflict_and_changes_nothing(env: Env) -> None:
    staged = _failed(env, probe_timeout())
    before = item_row(env.db, staged)

    response = env.retry(staged, 5)

    assert response.status_code == 409
    detail = response.json()["detail"]
    assert (detail["error"], detail["review_version"], detail["retryable"]) == (
        "upload_review_version_conflict",
        0,
        False,
    )
    assert item_row(env.db, staged) == before


class SourceLook:
    """A stand-in for ``os.lstat`` on the item's source: on each call it asks,
    with no wait, for the database's write lock, so it sees whether the retry
    holds a transaction while it looks at the file. ``during`` runs once the
    lock is free (and only then)."""

    def __init__(
        self,
        env: Env,
        source: Path,
        monkeypatch: pytest.MonkeyPatch,
        during: Callable[[sqlite3.Connection], object] | None = None,
    ) -> None:
        self._env, self._source, self._during = env, str(source), during
        self._real = os.lstat
        self.seen: list[str] = []
        monkeypatch.setattr(os, "lstat", self)

    def __call__(
        self, path: str | os.PathLike[str], *args: object, **kwargs: object
    ) -> stat_result:
        if os.fspath(path) == self._source:
            try:
                with self._env.db._connection(commit=True, immediate=True, timeout=0) as conn:
                    if self._during is not None:
                        self._during(conn)
                self.seen.append("free")
            except sqlite3.OperationalError:
                self.seen.append("locked")
        return self._real(path, *args, **kwargs)


def test_a_retry_looks_at_the_source_file_with_no_transaction_open(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = _failed(env, probe_timeout(), content=b"abc")
    look = SourceLook(env, staged["source"], monkeypatch)

    response = env.retry(staged, 0)

    assert response.status_code == 200, response.text
    assert response.json()["state"] == "validating"
    assert look.seen and set(look.seen) == {"free"}


def test_a_source_path_changed_after_the_look_is_a_conflict(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = _failed(env, probe_timeout(), content=b"abc")

    def move(conn: sqlite3.Connection) -> None:
        conn.execute(
            "UPDATE upload_items SET source_path = ? WHERE item_uuid = ?",
            (str(staged["source"]) + ".moved", staged["item_uuid"]),
        )

    SourceLook(env, staged["source"], monkeypatch, during=move)
    before = item_row(env.db, staged)

    response = env.retry(staged, 0)

    assert response.status_code == 409, response.text
    detail = response.json()["detail"]
    assert (detail["error"], detail["review_version"]) == ("upload_review_version_conflict", 0)
    after = item_row(env.db, staged)
    assert (after["state"], after["review_version"]) == (before["state"], before["review_version"])


class LstatCalls:
    """``os.lstat`` that records each call on the item's source file, then calls the real one."""

    def __init__(self, monkeypatch: pytest.MonkeyPatch, source: Path) -> None:
        self._real, self._source = os.lstat, str(source)
        self.paths: list[str] = []
        monkeypatch.setattr(app.services.uploads.os, "lstat", self)

    def __call__(
        self, path: str | os.PathLike[str], *args: object, **kwargs: object
    ) -> stat_result:
        if os.fspath(path) == self._source:
            self.paths.append(self._source)
        return self._real(path, *args, **kwargs)


def test_a_duplicate_conflict_retry_does_not_look_at_the_file(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = env.stage(content=b"audio-A")
    env.validate()
    track = add_track(
        env.db,
        "/m/arrived.flac",
        owner_id=env.admin,
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": exact_for(b"audio-A").digest,
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "match_state": "current",
        },
    )
    sql(
        env.db,
        "UPDATE upload_items SET state = 'duplicate_conflict', conflict_track_uuids = ? "
        "WHERE item_uuid = ?",
        (json.dumps([track]), staged["item_uuid"]),
    )
    lstat = LstatCalls(monkeypatch, staged["source"])

    response = env.retry(staged, 0)

    assert response.status_code == 200, response.text
    assert lstat.paths == []


def test_a_retry_with_a_stale_version_does_not_look_at_the_file(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    staged = _failed(env, probe_timeout())
    lstat = LstatCalls(monkeypatch, staged["source"])

    response = env.retry(staged, 5)

    assert response.status_code == 409, response.text
    assert response.json()["detail"]["error"] == "upload_review_version_conflict"
    assert lstat.paths == []


def test_a_repeated_retry_with_the_old_version_is_a_conflict(env: Env) -> None:
    staged = _failed(env, probe_timeout())
    assert env.retry(staged, 0).status_code == 200

    response = env.retry(staged, 0)

    assert (response.status_code, response.json()["detail"]["error"]) == (
        409,
        "upload_review_version_conflict",
    )
    assert response.json()["detail"]["review_version"] == 1


def test_a_failure_that_is_not_retryable_is_refused(env: Env) -> None:
    staged = _failed(env, upload_invalid_audio())
    before = item_row(env.db, staged)

    response = env.retry(staged, 0)

    assert response.status_code == 409
    assert (response.json()["detail"]["error"], response.json()["detail"]["state"]) == (
        "upload_item_not_retryable",
        "failed",
    )
    assert item_row(env.db, staged) == before


EXTRA = {
    "imported": ", result_track_uuid = 'x', result_revision = 1",
    "duplicate": ", result_track_uuid = 'x', duplicate_kind = 'exact'",
    "expanded": ", kind = 'zip'",
}


@pytest.mark.parametrize(
    "state",
    [
        "allocated",
        "receiving",
        "validating",
        "review_ready",
        "committing",
        "imported",
        "duplicate",
        "cancelled",
        "expired",
        "expanded",
    ],
)
def test_no_other_state_is_ever_revived(env: Env, state: str) -> None:
    staged = env.stage()
    sql(
        env.db,
        f"UPDATE upload_items SET state = ?{EXTRA.get(state, '')} WHERE item_uuid = ?",
        (state, staged["item_uuid"]),
    )
    before = item_row(env.db, staged)

    response = env.retry(staged, 0)

    assert response.status_code == 409
    assert (response.json()["detail"]["error"], response.json()["detail"]["state"]) == (
        "upload_item_not_retryable",
        state,
    )
    assert item_row(env.db, staged) == before
    assert env.wakes.count == 0


def test_a_foreign_item_answers_exactly_like_an_unknown_one(env: Env) -> None:
    from tests.owned_database import add_test_user

    sam = add_test_user(env.db, "sam")
    theirs = stage_item(env.db, env.root, owner_id=sam)
    env.validate(probe=FakeProbe(ValidationFailed(probe_timeout())))
    before = item_row(env.db, theirs)

    foreign, unknown = env.retry(theirs, 0), env.retry(UNKNOWN, 0)

    assert (foreign.status_code, unknown.status_code) == (404, 404)
    assert foreign.json() == unknown.json()
    assert foreign.json()["detail"]["error"] == "upload_item_not_found"
    assert item_row(env.db, theirs) == before


@pytest.mark.parametrize(
    "body",
    [
        {},
        {"expected_review_version": -1},
        {"expected_review_version": "0"},
        {"expected_review_version": 0, "extra": 1},
        [],
        None,
    ],
    ids=["missing", "negative", "string", "extra-field", "list", "null"],
)
def test_an_invalid_body_is_a_422_without_echoing_it(
    module_app_client: AppClient, refused_item: _Refused, body: object
) -> None:
    env, staged = must(refused_item.get("env")), must(refused_item.get("staged"))

    response = env.retry(
        staged,
        content=json.dumps(body),
        headers={"Content-Type": "application/json"},
        json=None,
    )

    assert response.status_code == 422
    assert all("input" not in error for error in response.json()["detail"])


def test_an_oversized_body_is_refused_before_it_is_read(
    module_app_client: AppClient, refused_item: _Refused
) -> None:
    env, staged = must(refused_item.get("env")), must(refused_item.get("staged"))

    response = env.retry(
        staged,
        content=b"{" + b" " * (256 * 1024 + 1) + b"}",
        headers={"Content-Type": "application/json"},
        json=None,
    )

    assert response.status_code == 413
    assert item_row(env.db, staged)["state"] == "failed"

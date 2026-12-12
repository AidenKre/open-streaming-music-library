"""Shutdown and the worker's running hash.

Shutdown kills the worker's running hash instead of waiting it out, a shutdown
kill is not an attempt, and the next start finishes the track: a kill and a
restart leave nothing stuck. No tool runs: ffprobe and ffmpeg answer at
``audio_identity.run_capture``, the second start's hash is a run that only the
app's identity registry can end (``BlockingCapture``), and the third start's
hash answers a fixed digest.
"""

import json
import threading
from collections.abc import Callable
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app.core.instance_lock import acquire_instance_lock
from app.database.database import Database
from app.services import audio_identity
from app.services.ffmpeg_runner import CaptureResult
from tests.conftest import ConfigureApp
from tests.identity_worker_fakes import BlockingCapture
from tests.rows import must
from tests.test_identity_worker_app import ON, _add_track_without_identity, _identity

ENCODERS = ("aac", "libopus")
DIGEST = "a1b2c3d4" * 8
PROBE = CaptureResult(
    0,
    json.dumps(
        {"streams": [{"sample_rate": "44100", "channels": 2, "bits_per_raw_sample": "16"}]}
    ).encode(),
    "",
)
VERSION = CaptureResult(0, b"ffmpeg version 9.0.2 Copyright (c) the FFmpeg developers\n", "")


def _answers(
    hash_answer: Callable[..., CaptureResult], unexpected: list[list[str]]
) -> Callable[..., CaptureResult]:
    """``audio_identity.run_capture`` stand-in: the version, the probe of one
    audio stream, and ``hash_answer`` for the hash; any other command is recorded."""

    def run_capture(cmd: list[str], **kwargs: object) -> CaptureResult:
        if cmd == ["ffmpeg", "-version"]:
            return VERSION
        if cmd[0] == "ffprobe":
            return PROBE
        if cmd[0] == "ffmpeg" and "hash" in cmd:
            return hash_answer(cmd, **kwargs)
        unexpected.append(list(cmd))
        return CaptureResult(1, b"", "")

    return run_capture


def test_shutdown_kills_the_running_hash_and_a_restart_finishes_the_track(
    configure_app: ConfigureApp, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    with TestClient(configure_app(encoders=ENCODERS).app) as c:
        db_path = c.app.state.database.context.database_path
        owner = c.app.state.admin_user_id
    master = tmp_path / "music" / "admin" / "tone.flac"
    master.parent.mkdir(parents=True, exist_ok=True)
    master.write_bytes(b"flac marker")
    uuid_id = _add_track_without_identity(db_path, master, owner)

    # Second start: the hash runs until the identity registry kills it.
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", None)
    unexpected = []
    capture = BlockingCapture(monkeypatch)
    monkeypatch.setattr(audio_identity, "run_capture", _answers(capture, unexpected))
    try:
        with TestClient(configure_app(env=ON, encoders=ENCODERS).app) as c:
            worker = c.app.state.identity_worker[0]
            capture.watch(worker)
            assert capture.registered.wait(30)
            registry = c.app.state.identity_registry
    finally:
        capture.release()

    assert not capture.released  # the kill came through the registry, not the clean-up
    [call] = capture.calls
    assert call["registry"] is registry
    assert registry.closed  # the shutdown closed the identity registry
    [child] = capture.children
    assert capture.kills and all(k is child for k in capture.kills)
    assert set(capture.stop_set_at_kill) == {True}
    assert child.returncode is not None
    assert not worker.is_alive()
    acquire_instance_lock(tmp_path / "data").release()  # released after the join
    row = must(_identity(db_path, uuid_id))
    assert (row["exact_state"], row["attempts"], row["failure_reason"]) == ("pending", 0, None)

    # Third start, the hash answers: the track that was interrupted completes.
    monkeypatch.setattr(
        audio_identity,
        "run_capture",
        _answers(
            lambda cmd, **kwargs: CaptureResult(0, f"SHA256={DIGEST}\n".encode(), ""), unexpected
        ),
    )
    written = threading.Event()
    real_update: Callable[..., bool] = Database.update_identity_if_unchanged

    def update(self: Database, uuid: str, **kwargs: object) -> bool:
        ok = real_update(self, uuid, **kwargs)
        if ok and uuid == uuid_id:
            written.set()
        return ok

    monkeypatch.setattr(Database, "update_identity_if_unchanged", update)
    with TestClient(configure_app(env=ON, encoders=ENCODERS).app):
        assert written.wait(30)

    assert unexpected == []
    row = must(_identity(db_path, uuid_id))
    assert (row["exact_state"], row["exact_kind"], row["exact_digest"]) == (
        "current",
        "pcm_sha256",
        DIGEST,
    )
    acquire_instance_lock(tmp_path / "data").release()

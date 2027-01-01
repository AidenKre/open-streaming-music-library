"""The identity worker and a fingerprinter together in the app's lifespan.

- The worker fingerprints real rows with the fingerprinter the app detected,
  through the app's identity registry, and the library converges: two tracks
  with the same audio but different exact digests become one fingerprint pair.
- Shutdown kills a fingerprint in flight instead of waiting it out; the kill
  is not an attempt, and the instance lock is free once the app has stopped.
  The fingerprint is a run that only the app's identity registry can end
  (``BlockingCapture``); no fpcalc runs.

``configure_app`` keeps both the worker and the fingerprinter off; these tests
turn them on. The exact layer is already current on every row, so no ffmpeg
runs.
"""

import stat
import threading
from collections.abc import Callable
from pathlib import Path
from typing import Unpack

import pytest
from fastapi.testclient import TestClient
from starlette.datastructures import State

from app.core.instance_lock import acquire_instance_lock
from app.database.database import Database
from app.services import fingerprinter as fingerprinter_mod
from app.services.ffmpeg_runner import CaptureResult
from tests.conftest import AppOverrides, ConfigureApp
from tests.identity_worker_fakes import BlockingCapture, FakeFingerprinter
from tests.identity_worker_fixtures import DIGEST_A, DIGEST_B, add_track, identity, sql
from tests.rows import must

WORKER_ON = {"ENABLE_IDENTITY_WORKER": "true"}
ENCODERS = ("aac", "libopus")


def _settled(db: Database, path: Path, owner: int, digest: str) -> str:
    """A track whose exact layer is current and whose fingerprint is pending."""
    return add_track(
        db,
        path,
        owner_id=owner,
        identity={
            "exact_state": "current",
            "exact_kind": "pcm_sha256",
            "exact_digest": digest,
            "sample_rate_hz": 44100,
            "channels": 2,
            "bits_per_sample": 16,
            "fp_state": "pending",
            "match_state": "current",
        },
    )


def _first_start(
    configure_app: ConfigureApp, **overrides: Unpack[AppOverrides]
) -> tuple[Database, int]:
    with TestClient(configure_app(**overrides).app) as c:
        return c.app.state.database, c.app.state.admin_user_id


def _converge_two(
    configure_app: ConfigureApp,
    monkeypatch: pytest.MonkeyPatch,
    db: Database,
    uuids: list[str],
    env: dict[str, str],
) -> State:
    """Start the app with the worker on and wait (bounded) until both rows
    have a current print and a current match."""
    settled = threading.Event()
    real_store: Callable[..., bool] = Database.store_duplicate_candidates

    def store(self: Database, *args: object, **kwargs: object) -> bool:
        stored = real_store(self, *args, **kwargs)
        rows = [identity(db, u) for u in uuids]
        if all(
            (must(r)["fp_state"], must(r)["match_state"]) == ("current", "current") for r in rows
        ):
            settled.set()
        return stored

    monkeypatch.setattr(Database, "store_duplicate_candidates", store)
    with TestClient(configure_app(env={**WORKER_ON, **env}).app) as c:
        assert settled.wait(30), [identity(db, u) for u in uuids]
        return c.app.state


def test_the_worker_fingerprints_with_the_apps_fingerprinter_and_the_library_converges(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    db, owner = _first_start(configure_app)
    music = tmp_path / "music" / "admin"
    music.mkdir(parents=True)
    paths = [music / "a.flac", music / "b.flac"]
    for path, content in zip(paths, (b"one encoding", b"another encoding"), strict=False):
        path.write_bytes(content)
    uuids = [_settled(db, paths[0], owner, DIGEST_A), _settled(db, paths[1], owner, DIGEST_B)]

    found = FakeFingerprinter()  # the same print for both files
    monkeypatch.setattr(fingerprinter_mod, "detect_fingerprinter", lambda settings: found)
    state = _converge_two(configure_app, monkeypatch, db, uuids, env={})

    assert state.fingerprinter is found
    assert sorted(found.paths()) == sorted(str(p) for p in paths)
    assert all(
        call["registry"] is state.identity_registry and call["at_low_priority"]
        for call in found.calls
    )
    [pair] = sql(
        db, "SELECT owner_id, uuid_a, uuid_b, kind, status FROM track_duplicate_candidates"
    )
    assert pair == {
        "owner_id": owner,
        "uuid_a": min(uuids),
        "uuid_b": max(uuids),
        "kind": "fingerprint",
        "status": "open",
    }


def _fpcalc_marker(path: Path) -> Path:
    """A file shaped like an executable at the configured path, so the real
    selection picks it; it is never run (fpcalc answers at
    ``fingerprinter.run_capture``)."""
    path.write_bytes(b"not a real fpcalc\n")
    path.chmod(path.stat().st_mode | stat.S_IXUSR)
    return path


def test_shutdown_kills_a_fingerprint_in_flight_and_it_is_not_an_attempt(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    db, owner = _first_start(configure_app, encoders=ENCODERS)
    master = tmp_path / "music" / "admin" / "a.flac"
    master.parent.mkdir(parents=True)
    master.write_bytes(b"audio")
    uuid_id = _settled(db, master, owner, DIGEST_A)
    stub = _fpcalc_marker(tmp_path / "fpcalc-stub")

    capture = BlockingCapture(monkeypatch)
    unexpected = []

    def run_capture(cmd: list[str], **kwargs: object) -> CaptureResult:
        if cmd == [str(stub), "-version"]:
            return CaptureResult(0, b"fpcalc version 1.6.2\n", "")
        if cmd[0] == str(stub) and "-raw" in cmd:
            return capture(cmd, **kwargs)
        unexpected.append(list(cmd))
        return CaptureResult(1, b"", "")

    monkeypatch.setattr(fingerprinter_mod, "run_capture", run_capture)
    env = {**WORKER_ON, "AUDIO_FINGERPRINT_BACKEND": "fpcalc", "FPCALC_PATH": str(stub)}
    try:
        with TestClient(configure_app(env=env, encoders=ENCODERS).app) as c:
            assert c.app.state.fingerprinter.executable == str(stub)
            worker = c.app.state.identity_worker[0]
            capture.watch(worker)
            assert capture.registered.wait(30)
            registry = c.app.state.identity_registry
        [child] = capture.children
        killed = child.returncode  # set by the kill the shutdown sent
    finally:
        capture.release()

    assert not capture.released  # the kill came through the registry, not the clean-up
    assert unexpected == []
    [call] = capture.calls
    assert call["registry"] is registry
    assert registry.closed  # the shutdown closed the identity registry
    assert child.args == [
        str(stub),
        "-raw",
        "-json",
        "-algorithm",
        "2",
        "-length",
        "120",
        str(master.absolute()),
    ]
    assert capture.kills and all(k is child for k in capture.kills)
    assert set(capture.stop_set_at_kill) == {True}
    assert killed is not None and killed < 0  # killed by a signal, not finished
    assert not worker.is_alive()
    acquire_instance_lock(tmp_path / "data").release()
    row = must(identity(db, uuid_id))
    assert (row["fp_state"], row["attempts"], row["failure_reason"]) == ("pending", 0, None)

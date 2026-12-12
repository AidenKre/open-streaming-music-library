"""The identity writers wired into the real app.

An archive dropped while ffmpeg cannot hash it is still imported and set
aside in ``.imported/`` (never an environmental outcome, never a re-import
loop), and the app's wake-up signal fires for an ingest. Shutdown kills a
running ingest hash through the ingest registry.
"""

import os
import signal
import zipfile
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app.database.database import Database
from app.services import audio_identity, ffmpeg_runner
from app.services.ffmpeg_runner import CaptureResult, CaptureTimeout, FfmpegError
from app.services.file_watcher import ImportFolderLook
from app.services.identity_wakeup import IdentityWakeup
from tests.conftest import ConfigureApp
from tests.import_stand_ins import ImportProbes, write_import_mp3
from tests.import_startup_fixtures import WATCH, _drain_imports
from tests.observer_stand_in import inert_observer  # noqa: F401  (a fixture)
from tests.sqlite_helpers import sql_rows
from tests.tool_stand_ins import CaptureRunner

pytestmark = pytest.mark.usefixtures("virtual_stability", "inert_observer")

# A watching start with a fixed pool budget (no adaptive budget beside it).
WATCHING = {**WATCH, "WORK_POOL_ADAPTIVE": "false"}
# The identity probe's answer: the audio stream's sample rate and channels.
IDENTITY_PROBE = CaptureResult(
    returncode=0, stdout=b'{"streams": [{"sample_rate": "44100", "channels": 1}]}', stderr=""
)
HASHED = CaptureResult(returncode=0, stdout=b"SHA256=" + b"ab" * 32 + b"\n", stderr="")


@pytest.fixture(autouse=True)
def no_periodic_look(monkeypatch: pytest.MonkeyPatch) -> None:
    """The watchers' periodic look waits on the stop alone: only the start-up scan imports."""
    monkeypatch.setattr(ImportFolderLook, "_run_loop", lambda self: self._stop.wait())


def _identity_tools(
    monkeypatch: pytest.MonkeyPatch, ffmpeg_answer: CaptureResult | BaseException
) -> CaptureRunner:
    """The exact hash's own tools at the identity boundary (the version is already known)."""
    runner = CaptureRunner({"ffprobe": IDENTITY_PROBE, "ffmpeg": ffmpeg_answer})
    monkeypatch.setattr(audio_identity, "run_capture", runner)
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg 7.1")
    return runner


def _identity_rows(db: Database) -> list[tuple]:
    return sql_rows(
        db.context.database_path,
        "SELECT t.file_path, i.exact_state, i.exact_digest, i.priority "
        "FROM track_audio_identity i JOIN tracks t ON t.uuid_id = i.uuid_id",
    )


def _zip_of_tone(path: Path, title: str, tmp_path: Path) -> Path:
    song = write_import_mp3(tmp_path / "src" / f"{title}.mp3", title)
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as z:
        z.write(song, f"{title}.mp3")
    return path


def test_an_ingest_through_the_app_hashes_and_wakes_the_worker(
    configure_app: ConfigureApp,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    mp3_import_probes: ImportProbes,
) -> None:
    source = write_import_mp3(tmp_path / "import" / "airbag.mp3", "Airbag")
    tools = _identity_tools(monkeypatch, HASHED)

    with TestClient(configure_app(encoders=(), env=WATCHING).app) as c:
        _drain_imports(c)
        wakeup = c.app.state.identity_wakeup
        rows = _identity_rows(c.app.state.database)
        identity_registry = c.app.state.identity_registry

    assert isinstance(wakeup, IdentityWakeup)
    assert wakeup.wait(0) is True
    [(path, state, digest, priority)] = rows
    assert path.endswith("airbag.mp3")
    assert (state, priority) == ("current", 0) and len(digest) == 64
    assert digest == "ab" * 32
    [(hash_cmd, hash_call)] = [(cmd, call) for cmd, call in tools.calls if cmd[0] == "ffmpeg"]
    assert hash_cmd[hash_cmd.index("-i") + 1] == str(source)
    for part in (["-map", "0:a:0"], ["-c:a", "copy"], ["-f", "hash"], ["-hash", "sha256"]):
        assert any(hash_cmd[i : i + 2] == part for i in range(len(hash_cmd))), (part, hash_cmd)
    assert hash_call["registry"] is identity_registry


@pytest.mark.parametrize("failure", [FfmpegError("ffmpeg not found"), CaptureTimeout("slow")])
def test_an_archive_that_cannot_be_hashed_is_imported_and_set_aside(
    configure_app: ConfigureApp,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    mp3_import_probes: ImportProbes,
    failure: BaseException,
) -> None:
    """ffmpeg missing or timing out at hash time keeps the import IMPORTED with
    the exact layer pending, and the archive is still handled (deleted, its
    only track imported)."""
    archive = _zip_of_tone(tmp_path / "import" / "album.zip", "Lucky", tmp_path)
    tools = _identity_tools(monkeypatch, failure)

    with TestClient(configure_app(encoders=(), env=WATCHING).app) as c:
        _drain_imports(c)
        rows = _identity_rows(c.app.state.database)

    assert [cmd[0] for cmd, _ in tools.calls] == ["ffprobe", "ffmpeg"]  # the hash was tried

    [(path, state, digest, priority)] = rows
    assert path.endswith("Lucky.mp3")
    assert (state, digest, priority) == ("pending", None, 0)
    assert not archive.exists()
    assert not (tmp_path / "import" / ".imported").exists()


class _Child:
    """A registered hash process: only its process group id is read by a kill."""

    pid = 4242


class _GroupKills:
    """``ffmpeg_runner``'s ``os`` with ``killpg`` recorded instead of sent."""

    def __init__(self) -> None:
        self.kills: list[tuple[int, int]] = []

    def killpg(self, pgid: int, sig: int) -> None:
        self.kills.append((pgid, sig))

    def __getattr__(self, name: str) -> object:
        return getattr(os, name)


@pytest.fixture
def group_kills(monkeypatch: pytest.MonkeyPatch) -> _GroupKills:
    kills = _GroupKills()
    monkeypatch.setattr(ffmpeg_runner, "os", kills)
    return kills


def test_shutdown_kills_a_running_ingest_hash(
    configure_app: ConfigureApp, group_kills: _GroupKills
) -> None:
    """The ingest hash runs under a registry that shutdown kills, so
    a stop never waits out a long hash."""
    with TestClient(configure_app(encoders=(), env=WATCHING).app) as c:
        registry = c.app.state.identity_registry
        registry.register("ingest-hash", _Child())
        assert group_kills.kills == []

    assert group_kills.kills == [(4242, signal.SIGKILL)]


def test_a_hash_that_starts_after_shutdown_is_killed_on_arrival(
    configure_app: ConfigureApp, group_kills: _GroupKills
) -> None:
    """An ingest hash that registers after shutdown's kill (it
    passed the stop check just before) is killed at once, never run out to its
    timeout while the instance lock is held."""
    with TestClient(configure_app(encoders=(), env=WATCHING).app) as c:
        registry = c.app.state.identity_registry
    assert group_kills.kills == []

    registry.register("late-ingest-hash", _Child())
    assert group_kills.kills == [(4242, signal.SIGKILL)]

"""Shared setup for the import tests that start a server with its file
watchers: the watcher switch, a real tagged MP3 made by ffmpeg, and a drain of
the watchers' imports.

``zip_of_marker`` writes a real ZIP whose one ``<title>.mp3`` is a few marker
bytes carrying the title; ``import_marker_media`` lets the real scan, archive
unpack and organizer import such members with no tool: the organizer's
metadata read answers an MP3 from the member's bytes (no cover), the audio
identity is a fixed packet hash per title, every stability wait runs on
virtual time, and any call that would start ffmpeg or ffprobe fails the test
(also one the product's error handling would have swallowed)."""

import hashlib
import inspect
import subprocess
import zipfile
from collections.abc import Callable, Iterator
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import NoReturn

import pytest

from app.models import TrackMetaData
from app.services import audio_identity, ffmpeg_runner, file_watcher, metadata, organizer
from app.services.audio_identity import KIND_PACKETS, AudioIdentity, ExactAudioHash
from app.services.ffmpeg_runner import ToolOptions
from app.services.import_folders import ImportDispatcher
from app.services.import_outcome import FileSignature
from app.services.ingestion import Ingestor
from app.services.organizer import Organizer
from tests.rows import must
from tests.tool_call_capture import tool_call

# Registered marker: tests/conftest.py skips without ffmpeg/ffprobe.
requires_ffmpeg = pytest.mark.requires_ffmpeg

WATCH = {"ENABLE_FILE_WATCHER": "true"}

_MARKER = b"OSML-TEST-MP3:"


def zip_of_marker(path: Path, title: str, *, notes: bool = False) -> Path:
    """A real ZIP at ``path`` holding ``<title>.mp3`` (marker bytes carrying the
    title) and, with ``notes``, the liner notes ``notes.txt``."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(f"{title}.mp3", _MARKER + title.encode())
        if notes:
            z.writestr("notes.txt", "liner notes")
    return path


def _marker_title(path: Path) -> str | None:
    data = Path(path).read_bytes()
    return data[len(_MARKER) :].decode() if data.startswith(_MARKER) else None


@pytest.fixture
def import_marker_media(
    monkeypatch: pytest.MonkeyPatch, virtual_stability: Callable[..., FileSignature | None]
) -> Iterator[None]:
    """Marker members import with no tool (see the module's docstring). Each
    stability wait, the scan's included, is on virtual time with no wall clock,
    so a freshly planted marker always waits out the quiet window."""
    unexpected: list = []
    real_identity = audio_identity.compute_identity

    def marker_metadata(file_path: Path, timeout: float | None = None) -> TrackMetaData | None:
        inspect.signature(metadata.get_track_metadata).bind(file_path, timeout)
        title = _marker_title(file_path)
        if title is None:
            return None
        return TrackMetaData(
            title=title,
            artist="Radiohead",
            codec="mp3",
            duration=0.3,
            sample_rate_hz=44100,
            channels=1,
            has_album_art=False,
        )

    def no_cover(file_path: Path, input_format: str | None = None) -> bytes:
        inspect.signature(metadata.extract_cover_art_bytes).bind(file_path, input_format)
        return b""

    def packet_identity(path: Path, codec_hint: str | None, **kwargs: object) -> AudioIdentity:
        tool_call(real_identity, path, codec_hint, **kwargs)
        digest = hashlib.sha256(must(_marker_title(path)).encode()).hexdigest()
        return AudioIdentity(
            exact=ExactAudioHash(KIND_PACKETS, digest, 44100, 1, None),
            tool_versions="ffmpeg test",
            computed_at=0,
        )

    def no_media_runner(options: ToolOptions) -> NoReturn:
        unexpected.append(options)
        raise AssertionError("unexpected media runner call")

    monkeypatch.setattr(organizer, "get_track_metadata", marker_metadata)
    monkeypatch.setattr(organizer, "extract_cover_art_bytes", no_cover)
    monkeypatch.setattr(audio_identity, "compute_identity", packet_identity)
    monkeypatch.setattr(ffmpeg_runner, "_check_held", no_media_runner)
    # The startup's identity reconcile reads the ffmpeg version: answered from the cache.
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg test")
    # Its own patch object, undone before ``virtual_stability`` restores the real wait.
    with pytest.MonkeyPatch.context() as patched:
        patched.setattr(
            file_watcher,
            "wait_until_stable",
            lambda path, **kwargs: virtual_stability(path, **{**kwargs, "wall_clock": None}),
        )
        yield
    assert unexpected == [], "a media runner was called"


def _tone(path: Path, title: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=0.3",
            "-metadata",
            f"title={title}",
            "-metadata",
            "artist=Radiohead",
            "-c:a",
            "libmp3lame",
            str(path),
        ],
        check=True,
    )


# Reason: callers hand a plain TestClient, whose typed app has no state attribute
def _drain_imports(client) -> None:  # noqa: ANN001
    """Wait for every import the startup (or a signup) submitted, then give
    each watcher a fresh executor so later submissions still run."""
    for name in ("file_watcher", "user_file_watcher"):
        watcher = getattr(client.app.state, name)
        watcher.executor.shutdown(wait=True)
        watcher.executor = ThreadPoolExecutor(max_workers=2)


# Reason: callers hand a plain TestClient, whose typed app has no state attribute
def import_dispatcher(client) -> ImportDispatcher:  # noqa: ANN001
    """The dispatcher of the started watchers."""
    return client.app.state.user_file_watcher.on_file.__self__


# Reason: callers hand a plain TestClient, whose typed app has no state attribute
def admin_pipeline(client) -> tuple[Organizer, Ingestor]:  # noqa: ANN001
    """The master admin's pipeline, as the dispatcher builds it."""
    state = client.app.state
    admin = state.database.get_user(state.admin_user_id)
    return import_dispatcher(client).pipeline_for(admin)

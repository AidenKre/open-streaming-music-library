"""Stand-ins at our own tool boundary for the import tests: a marker file in
place of a real MP3, ffprobe's recorded answers for it, and a fixed exact hash.

``write_import_mp3(path, title=None)`` writes ``b"ID3 test:"`` and the title
(the file's stem by default): the bytes the stand-ins below recognise. A probe
reads the file it is given as ffprobe would, so a link that is followed reaches
the marker bytes of what it points to.

``mp3_import_probes`` answers the two ffprobe calls of an import:
- the ingest's quick check (``ingestion.run_capture``, ``-show_entries
  stream=codec_type``): the audio stream for a marker, ffprobe's refusal (exit 1)
  for the bytes ``b"not audio"``;
- the full metadata probe (``metadata.run_capture``, ``-show_streams
  -show_format``): the recorded answer of a tiny real MP3
  (``fixtures/import_mp3_probe.json``), its title taken from the marker and its
  artist ``Radiohead``.
Every call is bound to the real ``run_capture`` and recorded; any other command,
or a file that is neither, fails the test.

``mp3_import_exact`` stands in for ``audio_identity.compute_exact``: one fixed
``packets_sha256`` hash per title (the same for every path and every retry), and
the tool versions already known, so no ``ffmpeg -version`` runs.
"""

from __future__ import annotations

import hashlib
import json
from collections.abc import Callable
from contextlib import AbstractContextManager
from pathlib import Path
from typing import Any

import pytest

from app.services import audio_identity, ingestion, metadata
from app.services.audio_identity import ExactAudioHash
from app.services.ffmpeg_runner import NO_OPTIONS, CaptureResult, ToolOptions, run_capture
from app.services.import_archive import ArchiveUnpacker, Unpacked, default_limits
from app.services.import_outcome import file_identity
from tests.rows import must
from tests.tool_call_capture import tool_call

MARKER = b"ID3 test:"
BROKEN = b"not audio"

# Recorded once with ffprobe -show_streams -show_format -of json from a 0.3 s
# sine tone encoded with libmp3lame; parsed afresh for every answer.
_RECORDED_PROBE = (Path(__file__).parent / "fixtures" / "import_mp3_probe.json").read_bytes()
# ffprobe's answers to the quick check, as recorded for the same tone and for a
# file holding the bytes b"not audio".
_QUICK_AUDIO = (
    b'{\n    "streams": [\n        {\n            "codec_type": "audio"\n        }\n    ]\n}\n'
)
_QUICK_REFUSED = CaptureResult(
    returncode=1,
    stdout=b"{\n\n}\n",
    stderr="Invalid data found when processing input\n",
)
_TOOL_VERSIONS = "ffmpeg 7.1-import-stand-in"


def write_import_mp3(path: Path | str, title: str | None = None) -> Path:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(MARKER + (path.stem if title is None else title).encode("utf-8"))
    return path


def plain_unpacker() -> ArchiveUnpacker:
    """An unpacker of no owner that reserves no storage, with the default limits."""
    return ArchiveUnpacker(owner_id=None, ledger=None, limits=default_limits)


def unpack_as_seen(
    unpacker: ArchiveUnpacker,
    archive: Path,
    workspace: Path,
    *,
    should_stop: Callable[[], bool],
) -> AbstractContextManager[Unpacked]:
    """``unpack`` of the file now at ``archive``, looked at first as the import does."""
    seen = must(file_identity(archive))
    return unpacker.unpack(archive, workspace, should_stop=should_stop, expected=seen)


def _read(path: Path | str) -> bytes | None:
    try:
        return Path(path).read_bytes()
    except OSError:
        return None


def _title(data: bytes | None) -> str | None:
    if data is not None and data.startswith(MARKER):
        return data[len(MARKER) :].decode("utf-8")
    return None


def _missing(cmd: list[str]) -> CaptureResult:
    return CaptureResult(returncode=1, stdout=b"", stderr=f"{cmd[-1]}: No such file or directory\n")


class ImportProbes:
    """The two ffprobe stand-ins; ``calls`` holds ``(site, command, bound arguments)``."""

    def __init__(self) -> None:
        self.calls: list[tuple[str, list[str], dict[str, Any]]] = []

    def quick(self, cmd: list[str], **kwargs: object) -> CaptureResult:
        self.calls.append(("ingestion", list(cmd), tool_call(run_capture, cmd, **kwargs)))
        if cmd[0] != "ffprobe" or "stream=codec_type" not in cmd:
            raise AssertionError(f"unexpected command {list(cmd)!r}")
        data = _read(cmd[-1])
        if data is None:
            return _missing(cmd)
        if _title(data) is not None:
            return CaptureResult(returncode=0, stdout=_QUICK_AUDIO, stderr="")
        if data == BROKEN:
            return _QUICK_REFUSED
        raise AssertionError(f"unexpected input {data[:20]!r}")

    def full(self, cmd: list[str], **kwargs: object) -> CaptureResult:
        self.calls.append(("metadata", list(cmd), tool_call(run_capture, cmd, **kwargs)))
        if cmd[0] != "ffprobe" or "-show_streams" not in cmd or "-show_format" not in cmd:
            raise AssertionError(f"unexpected command {list(cmd)!r}")
        data = _read(cmd[-1])
        if data is None:
            return _missing(cmd)
        title = _title(data)
        if title is None:
            raise AssertionError(f"unexpected input {data[:20]!r}")
        answer = json.loads(_RECORDED_PROBE)
        answer["format"]["filename"] = cmd[-1]
        answer["format"]["tags"]["title"] = title
        answer["format"]["tags"]["artist"] = "Radiohead"
        return CaptureResult(returncode=0, stdout=json.dumps(answer).encode("utf-8"), stderr="")


@pytest.fixture
def mp3_import_probes(monkeypatch: pytest.MonkeyPatch) -> ImportProbes:
    probes = ImportProbes()
    monkeypatch.setattr(ingestion, "run_capture", probes.quick)
    monkeypatch.setattr(metadata, "run_capture", probes.full)
    return probes


@pytest.fixture
def mp3_import_exact(monkeypatch: pytest.MonkeyPatch) -> list[tuple[Path, str | None]]:
    """The exact hash of each title; returns the list of ``(path, codec_hint)`` it was asked for."""
    real = audio_identity.compute_exact
    asked: list[tuple[Path, str | None]] = []

    def compute_exact(
        path: Path, codec_hint: str | None, *, options: ToolOptions = NO_OPTIONS
    ) -> ExactAudioHash:
        tool_call(real, path, codec_hint, options=options)
        title = _title(_read(path))
        if title is None:
            raise AssertionError(f"unexpected input for the exact hash: {Path(path).name}")
        asked.append((Path(path), codec_hint))
        return ExactAudioHash(
            kind="packets_sha256",
            digest=hashlib.sha256(title.encode("utf-8")).hexdigest(),
            sample_rate_hz=44100,
            channels=1,
            bits_per_sample=None,
        )

    monkeypatch.setattr(audio_identity, "compute_exact", compute_exact)
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", _TOOL_VERSIONS)
    return asked

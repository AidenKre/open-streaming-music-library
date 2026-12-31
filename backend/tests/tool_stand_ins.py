"""Shared stand-ins at our own tool boundary.

``CaptureRunner(answers)`` stands in for ``run_capture``: ``answers`` maps an
executable token (the command's first word, exactly as our code writes it) to
the ``CaptureResult`` it returns or the exception it raises. Every call is
recorded, a copy of the command and the arguments the real ``run_capture``
binds, before the answer is given; a tool that has no answer fails the test.
A fixture installs its own instance, so each test has a fresh call list.

``copying_transcode`` and ``copying_tags`` stand in for ``transcode`` and
``write_metadata_tags`` by copying the input to the output; the caller wraps
them with ``bound_to`` where it installs them.

``hash_ended_with`` is what the real exact hash answers when ffmpeg ends with a code.
``reads_break_off`` lets the server read a file no further than its first half.

``quick_check_passes`` is the autouse fixture that lets every archive member
pass ``ingestion.does_music_pass_quick_check``; a module imports it to use it.
"""

from __future__ import annotations

import errno
import io
import os
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Any

import pytest

from app.services import audio_identity, file_ops, ingestion
from app.services.audio_identity import ExactAudioHash, ExactUnavailable, compute_exact
from app.services.ffmpeg_runner import CaptureResult, run_capture
from app.services.transcoder import TranscodeResult
from tests.tool_call_capture import tool_call


class CaptureRunner:
    """Stands in for ``run_capture``: answers each executable token from
    ``answers`` (a ``CaptureResult`` is returned, an exception raised), recording
    every call as ``(command, bound arguments)``."""

    def __init__(self, answers: dict[str, CaptureResult | BaseException]) -> None:
        self.answers = dict(answers)
        self.calls: list[tuple[list[str], dict[str, Any]]] = []

    def __call__(self, cmd: list[str], **kwargs: object) -> CaptureResult:
        self.calls.append((list(cmd), tool_call(run_capture, cmd, **kwargs)))
        tool = cmd[0]
        if tool not in self.answers:
            raise AssertionError(f"unexpected command {tool!r}")
        answer = self.answers[tool]
        if isinstance(answer, BaseException):
            raise answer
        return answer

    def ffmpeg_cmds(self) -> list[list[str]]:
        return [cmd for cmd, _ in self.calls if cmd[0] == "ffmpeg"]


def copying_transcode(
    source: Path | str, dest: Path | str, *args: object, **kwargs: object
) -> TranscodeResult:
    Path(dest).write_bytes(Path(source).read_bytes())
    return TranscodeResult(ok=True, stderr="")


def copying_tags(
    source: Path | str, dest: Path | str, tags: Mapping[str, str | None], **kwargs: object
) -> None:
    Path(dest).write_bytes(Path(source).read_bytes())


def hash_ended_with(
    monkeypatch: pytest.MonkeyPatch, path: Path, returncode: int
) -> ExactAudioHash | ExactUnavailable:
    probed = b'{"streams": [{"sample_rate": "44100", "channels": 2}]}'
    answers: dict[str, CaptureResult | BaseException] = {
        "ffprobe": CaptureResult(0, probed, ""),
        "ffmpeg": CaptureResult(returncode, b"", ""),
    }
    with monkeypatch.context() as patch:
        patch.setattr(audio_identity, "run_capture", CaptureRunner(answers))
        return compute_exact(path, "flac")


class _BreaksOff(io.BytesIO):
    def read(self, size: int | None = -1, /) -> bytes:
        if data := super().read(size):
            return data
        raise OSError(errno.EIO, os.strerror(errno.EIO))


def reads_break_off(monkeypatch: pytest.MonkeyPatch, path: Path) -> None:
    def open_(
        file: Path | int, mode: str, *, opener: Callable[[str, int], int] | None = None
    ) -> object:
        if file != path:
            return open(file, mode, opener=opener)
        data = path.read_bytes()
        return _BreaksOff(data[: len(data) // 2])

    monkeypatch.setattr(file_ops, "open", open_, raising=False)


@pytest.fixture(autouse=True)
def quick_check_passes(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)

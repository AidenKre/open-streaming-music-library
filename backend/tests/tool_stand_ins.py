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

``quick_check_passes`` is the autouse fixture that lets every archive member
pass ``ingestion.does_music_pass_quick_check``; a module imports it to use it.
"""

from __future__ import annotations

from collections.abc import Mapping
from pathlib import Path
from typing import Any

import pytest

from app.services import ingestion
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


@pytest.fixture(autouse=True)
def quick_check_passes(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)

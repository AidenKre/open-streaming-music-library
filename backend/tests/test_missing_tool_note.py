"""A missing ffprobe is told to the operator however the runner met it: a command that
runs at low priority is looked for before it starts, so its error has no system error."""

from collections.abc import Callable, Iterator
from pathlib import Path

import pytest

from app.services import ingestion, metadata
from app.services.ffmpeg_runner import COULD_NOT_START, NOT_FOUND, FfmpegError
from app.services.import_outcome import AttemptNote, attempt_note
from app.services.metadata import ProbeUnavailable
from tests.tool_stand_ins import CaptureRunner

SONG = Path("song.mp3")


@pytest.fixture
def note() -> Iterator[AttemptNote]:
    noted = AttemptNote()
    token = attempt_note.set(noted)
    yield noted
    attempt_note.reset(token)


def _quick_check() -> None:
    with pytest.raises(ProbeUnavailable):
        ingestion.does_music_pass_quick_check(SONG)


def _read_tags() -> None:
    assert metadata.ffprobe_for_metadata(SONG) is None


@pytest.mark.parametrize(
    ("module", "look", "line"),
    [
        (
            ingestion,
            _quick_check,
            "ffprobe was not found on the server's PATH: "
            "install ffmpeg so that files can be imported.",
        ),
        (metadata, _read_tags, "ffprobe not found"),
    ],
    ids=["quick_check", "tags"],
)
def test_only_a_missing_ffprobe_is_told_to_the_operator(
    note: AttemptNote,
    monkeypatch: pytest.MonkeyPatch,
    module: object,
    look: Callable[[], None],
    line: str,
) -> None:
    for category in (COULD_NOT_START, NOT_FOUND):
        error = FfmpegError("ffprobe: no answer", category=category)
        monkeypatch.setattr(module, "run_capture", CaptureRunner({"ffprobe": error}))
        look()

    assert note.lines == [line]

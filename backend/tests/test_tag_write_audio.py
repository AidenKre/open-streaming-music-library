"""A tag edit takes a written copy only when its audio packets are the file's."""

import hashlib
from collections.abc import Callable
from pathlib import Path

import pytest

from app.models.write_mode import WriteMode
from app.services import audio_identity
from app.services import metadata as metadata_mod
from app.services.ffmpeg_runner import CaptureResult, CaptureTimeout
from app.services.metadata import TagWriteError
from app.services.track_editor import TrackEditor
from tests.identity_worker_fixtures import sql
from tests.rows import must
from tests.tool_stand_ins import reads_break_off
from tests.track_editor_fixtures import _add_track, _db, _lib

AUDIO = b"0123456789"
_PROBE = CaptureResult(
    returncode=0,
    stdout=b'{"streams": [{"codec_type": "audio", "codec_name": "aac"}], "format": {}}',
    stderr="",
)


def _exited(code: int) -> CaptureResult:
    return CaptureResult(returncode=code, stdout=b"", stderr="")


class _Edit:
    """One track with a file, edited through the real tag writer. ffmpeg's copy
    holds ``written``. ffmpeg's hash of a file is that of its bytes, when asked to
    copy them: its audio does not decode. ``unanswered`` sets what the hash of one
    file ("copy" or "original") comes to instead."""

    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.db = _db(tmp_path)
        self.library = _lib(self.db)
        root = must(self.library.root)
        self.master = root / "Art" / "song.m4a"
        self.master.parent.mkdir(parents=True)
        self.master.write_bytes(AUDIO)
        self.track = _add_track(self.db, self.master, "Old", "Art")
        self.music = root.parent
        self.staging = self.music / ".staging"
        self.written = AUDIO
        self.unanswered: dict[str, CaptureResult | Exception] = {}
        self.hashed: list[Path] = []
        monkeypatch.setattr(metadata_mod, "run_ffmpeg", self._copy)
        monkeypatch.setattr(metadata_mod, "run_capture", lambda *_, **__: _PROBE)
        monkeypatch.setattr(audio_identity, "run_capture", self._hash)

    def _copy(self, cmd: list[str], output_path: Path, **_: object) -> None:
        output_path.write_bytes(self.written)

    def _hash(self, cmd: list[str], **_: object) -> CaptureResult:
        path = Path(cmd[cmd.index("-i") + 1])
        self.hashed.append(path.parent)
        answer = self.unanswered.get("original" if path == self.master else "copy")
        if isinstance(answer, Exception):
            raise answer
        if answer is not None:
            return answer
        if cmd[cmd.index("-c:a") + 1] != "copy":
            return _exited(183)
        return _hash_of(path.read_bytes())

    def apply(self) -> None:
        TrackEditor(self.music, self.staging).apply_edit(
            self.library,
            self.track.uuid_id,
            {"title": "New"},
            self.track.revision,
            WriteMode.db_and_master,
        )

    def title(self) -> str | None:
        return must(self.db.get_track_by_uuid(self.track.uuid_id)).metadata.title

    def refused(self) -> TagWriteError:
        """The edit fails and nothing of it stays."""
        with pytest.raises(TagWriteError) as failure:
            self.apply()
        assert self.master.read_bytes() == AUDIO
        assert self.title() == "Old"
        assert list(self.staging.iterdir()) == []
        assert self.db.list_journal_entries() == []
        return failure.value


@pytest.fixture
def edit(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> _Edit:
    return _Edit(tmp_path, monkeypatch)


def _no_audio(edit: _Edit) -> None:
    edit.written = b""


def _cut_short(edit: _Edit) -> None:
    edit.written = AUDIO[:4]


@pytest.mark.parametrize("damage", [_no_audio, _cut_short])
def test_a_copy_that_does_not_hold_the_files_audio_is_thrown_away(
    edit: _Edit, damage: Callable[[_Edit], None]
) -> None:
    damage(edit)

    assert edit.refused().is_final


def test_a_file_of_an_unknown_codec_is_checked_too(edit: _Edit) -> None:
    sql(edit.db, "UPDATE trackmetadata SET codec = 'mystery'")
    _cut_short(edit)

    assert edit.refused().is_final


@pytest.mark.parametrize("which", ["copy", "original"])
@pytest.mark.parametrize("reason", ["killed", "timeout"])
def test_a_check_that_did_not_end_refuses_the_edit_without_calling_the_file_broken(
    edit: _Edit, which: str, reason: str
) -> None:
    edit.unanswered[which] = _exited(-9) if reason == "killed" else CaptureTimeout("timed out")

    failure = edit.refused()

    assert not failure.is_final
    assert str(failure) == "the written copy's audio could not be checked"


# 183 invalid data, 69 too many errors in the input; 127 no such tool, 244 no memory,
# 251 read error, 255 told to stop.
@pytest.mark.parametrize(
    "code,final",
    [(183, True), (127, False), (244, False), (251, False), (255, False)],
)
def test_a_hash_that_exited_calls_the_file_broken_only_for_its_content(
    edit: _Edit, code: int, final: bool
) -> None:
    edit.unanswered["original"] = _exited(code)

    assert edit.refused().is_final is final


def _hash_of(audio: bytes) -> CaptureResult:
    digest = hashlib.sha256(audio).hexdigest()
    return CaptureResult(returncode=0, stdout=f"SHA256={digest}\n".encode(), stderr="")


def test_a_copy_of_the_half_that_can_be_read_never_replaces_the_file(
    edit: _Edit, monkeypatch: pytest.MonkeyPatch
) -> None:
    half = AUDIO[:5]
    edit.written, edit.unanswered["original"] = half, _hash_of(half)
    reads_break_off(monkeypatch, edit.master)

    failure = edit.refused()

    assert not failure.is_final
    assert str(failure) == "the written copy's audio could not be checked"


# The stand-in decodes nothing: asked for anything but the packets, ffmpeg fails.
def test_a_copy_with_the_same_audio_replaces_the_file(edit: _Edit) -> None:
    edit.apply()

    assert edit.title() == "New"
    assert sorted(edit.hashed) == sorted([edit.staging, edit.master.parent])

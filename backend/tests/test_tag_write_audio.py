"""A tag edit takes a written copy only when it holds the audio of the file."""

from collections.abc import Callable
from pathlib import Path

import pytest

from app.models.write_mode import WriteMode
from app.services import audio_identity
from app.services import metadata as metadata_mod
from app.services.audio_identity import ExactUnavailable
from app.services.ffmpeg_runner import CaptureResult
from app.services.metadata import TagWriteError
from app.services.track_editor import TrackEditor
from tests.rows import must
from tests.tool_stand_ins import CaptureRunner
from tests.track_editor_fixtures import _add_track, _db, _lib
from tests.upload_commit_fixtures import FakeExact

AUDIO = b"0123456789"
_COMPUTE_EXACT = audio_identity.compute_exact
_PROBE = CaptureResult(
    returncode=0,
    stdout=b'{"streams": [{"codec_type": "audio", "codec_name": "aac"}], "format": {}}',
    stderr="",
)


class _Edit:
    """One track with a file, edited through the real tag writer: ffmpeg's copy
    holds ``written`` and the hash of a file is that of its bytes, unless
    ``unanswered`` names the file ("copy" or "original")."""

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
        self.unanswered: dict[str, str] = {}
        self.hashed = FakeExact()
        monkeypatch.setattr(metadata_mod, "run_ffmpeg", self._copy)
        monkeypatch.setattr(metadata_mod, "run_capture", CaptureRunner({"ffprobe": _PROBE}))
        monkeypatch.setattr(audio_identity, "compute_exact", self._hash)

    def _copy(self, cmd: list[str], output_path: Path, **_: object) -> None:
        output_path.write_bytes(self.written)

    def _hash(self, path: Path, codec_hint: str | None, **kwargs: object) -> object:
        answer = self.hashed(path, codec_hint, **kwargs)
        reason = self.unanswered.get("original" if path == self.master else "copy")
        return answer if reason is None else ExactUnavailable("failed", reason)

    def apply(self) -> None:
        TrackEditor(self.music, self.staging).apply_edit(
            self.library,
            self.track.uuid_id,
            {"title": "New"},
            self.track.revision,
            WriteMode.db_and_master,
        )

    def refused(self) -> TagWriteError:
        """The edit fails and nothing of it stays."""
        with pytest.raises(TagWriteError) as failure:
            self.apply()
        assert self.master.read_bytes() == AUDIO
        assert must(self.db.get_track_by_uuid(self.track.uuid_id)).metadata.title == "Old"
        assert list(self.staging.iterdir()) == []
        assert self.db.list_journal_entries() == []
        return failure.value


@pytest.fixture
def edit(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> _Edit:
    return _Edit(tmp_path, monkeypatch)


def _no_audio(edit: _Edit) -> None:
    edit.unanswered["copy"] = "decode_error"


def _cut_short(edit: _Edit) -> None:
    edit.written = AUDIO[:4]


@pytest.mark.parametrize("damage", [_no_audio, _cut_short])
def test_a_copy_that_does_not_hold_the_files_audio_is_thrown_away(
    edit: _Edit, damage: Callable[[_Edit], None]
) -> None:
    damage(edit)

    assert edit.refused().is_final


@pytest.mark.parametrize("which", ["copy", "original"])
@pytest.mark.parametrize("reason", ["killed", "timeout"])
def test_a_check_that_did_not_end_refuses_the_edit_without_calling_the_file_broken(
    edit: _Edit, which: str, reason: str
) -> None:
    edit.unanswered[which] = reason

    failure = edit.refused()

    assert not failure.is_final
    assert str(failure) == "the written copy's audio could not be checked"


# 183 invalid data, 69 too many frames that do not decode; 244 no memory, 251 read
# error, 255 told to stop.
@pytest.mark.parametrize(
    "code,final", [(183, True), (69, True), (244, False), (251, False), (255, False)]
)
def test_a_hash_that_exited_calls_the_file_broken_only_for_its_content(
    edit: _Edit, monkeypatch: pytest.MonkeyPatch, code: int, final: bool
) -> None:
    exited = CaptureResult(returncode=code, stdout=b"", stderr="")
    monkeypatch.setattr(audio_identity, "compute_exact", _COMPUTE_EXACT)
    monkeypatch.setattr(
        audio_identity, "run_capture", CaptureRunner({"ffprobe": _PROBE, "ffmpeg": exited})
    )

    assert edit.refused().is_final is final


def test_a_copy_with_the_same_audio_replaces_the_file(edit: _Edit) -> None:
    edit.apply()

    assert must(edit.db.get_track_by_uuid(edit.track.uuid_id)).metadata.title == "New"
    looked_at = [(call["path"].parent, call["codec_hint"]) for call in edit.hashed.calls]
    assert sorted(looked_at) == sorted([(edit.staging, "aac"), (edit.master.parent, "aac")])

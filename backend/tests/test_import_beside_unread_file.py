"""A new song under the name of a library file whose audio has no stored hash."""

from pathlib import Path

import pytest

from app.services.audio_identity import ExactUnavailable
from app.services.import_outcome import ImportOutcome
from tests.name_clash_rig import Rig
from tests.tool_stand_ins import hash_ended_with


def test_a_read_error_of_the_library_file_defers_the_import_and_broken_audio_does_not(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    rig = Rig(tmp_path, monkeypatch)
    rig.folder.mkdir(parents=True)
    in_library = rig.folder / "song.flac"
    in_library.write_bytes(b"one|untracked")
    song = rig.source("b", "song.flac", b"one|retagged")

    def hash_ends_with(returncode: int) -> None:
        exact = hash_ended_with(monkeypatch, in_library, returncode)
        assert isinstance(exact, ExactUnavailable)
        rig.failures[in_library] = exact.reason

    hash_ends_with(251)
    assert rig.organize(song) is ImportOutcome.TOOL_UNAVAILABLE
    assert (rig.names(), song.read_bytes()) == (["song.flac"], b"one|retagged")

    hash_ends_with(183)
    assert rig.organize(song) is ImportOutcome.IMPORTED
    assert rig.names() == ["song (2).flac", "song.flac"]

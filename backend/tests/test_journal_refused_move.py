"""A staged copy that startup recovery may not move: the kept row's line gives the reason."""

import errno
from pathlib import Path

import pytest

from app.services import journal_settle
from app.services.file_ops import MoveResult
from tests.test_journal_settle import C_TEMP, _rows, run, world


def test_the_kept_rows_line_says_when_the_move_was_refused_by_permission(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    w = world(tmp_path, intent="convert", db_at="O", o=0, n=1, t=1)
    kept = (
        f"journal entry {w.entry_id} for track {w.uuid} kept: the staged copy could not be placed"
    )
    refused = PermissionError(errno.EACCES, "Permission denied", "/a/path")
    answers = [MoveResult(moved=False, refusal=refused), MoveResult(moved=False)]
    monkeypatch.setattr(journal_settle, "move_file", lambda **_: answers.pop(0))

    run(w, caplog)
    run(w, caplog)

    # What the kept row means for the song follows, the same each time.
    told = [m.partition(";")[0] for m in caplog.messages if "kept" in m]
    assert told == [f"{kept}: Permission denied", kept]
    assert len(_rows(w)) == 1
    assert w.paths["T"].read_bytes() == C_TEMP

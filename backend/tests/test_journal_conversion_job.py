"""The conversion job of a journal row is a column of the row: every writer fills it, and
no reader takes it from the name of the staged file."""

from collections.abc import Callable
from pathlib import Path

import pytest

from app.services.journal_recovery import finish_kept_journal_rows
from app.services.track_locks import TrackLocks
from tests import test_conversion as conversion_tests
from tests.replace_matrix_rig import WRITERS, World, Writer
from tests.rows import must
from tests.sqlite_helpers import sql_exec


@pytest.mark.parametrize(
    ("writer", "last_step", "has_job"),
    [
        ("W1", "db.apply_track_metadata_edit", False),
        ("W2", "db.complete_conversion_job", True),
        ("W4", "fs.replace T -> O", True),
    ],
    ids=["edit", "conversion_that_moves", "conversion_in_place"],
)
def test_the_row_of_a_conversion_holds_its_job(
    tmp_path: Path,
    replace_worlds: Callable[[Path, Writer], World],
    writer: str,
    last_step: str,
    has_job: bool,
) -> None:
    world = replace_worlds(tmp_path, WRITERS[writer])
    world.recorder.place(last_step)
    try:
        world.recorder.run_killed(world.run_writer)

        assert [row["conversion_job_id"] for row in world.journal()] == [
            world.job_id if has_job else None
        ]
    finally:
        world.recorder.thaw()


def test_a_kept_row_finds_its_job_when_the_staged_name_tells_none(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, track, _source, original, job_id, entry = (
        conversion_tests.TestSameFileSwapRefused()._not_undone(tmp_path, monkeypatch)
    )
    staged = Path(entry["temp_path"])
    converted = staged.read_bytes()
    unnamed = staged.rename(staged.with_name(f"{track.uuid_id}.copy.tagged.mp3"))
    sql_exec(db, "UPDATE edit_journal SET temp_path = ?", (str(unnamed),))

    # The running server leaves the row of a failed swap to the next start ...
    unnamed.rename(tmp_path / "aside")
    finish_kept_journal_rows(db, tmp_path, TrackLocks())
    assert [row["id"] for row in db.list_journal_entries()] == [entry["id"]]
    (tmp_path / "aside").rename(unnamed)

    # ... which makes the swap and ends the job.
    conversion_tests._start(db, tmp_path)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    assert Path(track.file_path).read_bytes() == converted != original
    assert db.list_journal_entries() == []

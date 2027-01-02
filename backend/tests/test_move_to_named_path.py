"""No track is ever given a path another track's row names (the writers' side).

A track whose master is missing still names its path, so a tag edit that
moves the file and a conversion to another file type do not ask only whether
a file is on disk at the new path: two rows would name one file
(``tests/test_shared_master_path.py``: what a deletion does with such rows). Both
are refused exactly as when a file is at the path. The comparison is the
catalog's own (``track_path_in_use``): any owner, letter case and Unicode
form folded.

The real tag editor and the real conversion run over the crash matrix's rig
(real database, real files; only the media tools are faked).
"""

import os
from collections.abc import Callable
from pathlib import Path

import pytest

from app.services import conversion as conversion_module
from app.services import master_replace
from app.services.conversion import TargetPathTaken
from app.services.track_editor import NameInUse
from app.services.transcoder import TranscodeResult
from tests.replace_matrix_rig import (
    ANY_TEXT,
    OLD,
    WRITERS,
    Expect,
    World,
    Writer,
    check_settled,
)
from tests.rows import must

PLACEMENT_FAILED = (
    "Conversion stopped: the converted file could not be put in place, so the original was kept."
)
TARGET_TRACK_TAKEN = (
    "Another track is recorded where the converted file would go, so the track was not converted."
)


def a_track_whose_master_is_missing(world: World, path: Path) -> str:
    """Track A: its row names ``path``, its file is gone (removed by hand)."""
    uuid_id = world.plant_track(path)
    with world.outside():
        path.unlink()
    return uuid_id


def _other_case(path: Path) -> Path:
    return path.parent.parent / path.parent.name.upper() / path.name


@pytest.mark.parametrize("spelling", ["the same spelling", "another letter case"])
@pytest.mark.parametrize("name", ["W1", "W2"])
def test_a_file_is_never_moved_to_a_path_another_tracks_row_names(
    tmp_path: Path, replace_worlds: Callable[[Path, Writer], World], name: str, spelling: str
) -> None:
    """A's row names the path B's edit (W1) or conversion (W2) would move B's
    file to; A's own file is missing, so nothing is on disk there. The move is
    refused as it is when a file is at the path: the edit raises ``NameInUse``
    (the route answers 409), the conversion's job fails, and B
    keeps its file, its path and its revision."""
    world = replace_worlds(tmp_path, WRITERS[name])
    a_path = world.new if spelling == "the same spelling" else _other_case(world.new)
    a = a_track_whose_master_is_missing(world, a_path)
    with world.outside():
        if a_path.parent != world.old.parent and not any(a_path.parent.iterdir()):
            a_path.parent.rmdir()

    if name == "W1":
        with pytest.raises(NameInUse):
            world.run_writer()
    else:
        world.run_writer()
        assert world.job() == ("failed", TARGET_TRACK_TAKEN)

    assert not os.path.lexists(world.new)
    assert must(world.track(a))["file_path"] == str(a_path)
    check_settled(world, Expect(OLD, 0, "kept", job=("failed", ANY_TEXT)))


def test_a_conversion_is_not_placed_at_a_path_another_track_came_to_name_while_it_ran(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, replace_worlds: Callable[[Path, Writer], World]
) -> None:
    """The path was free when the job started; while it transcoded, another
    track's row came to name it (no file there). The move under the track's
    lock refuses, like a file on disk at the path: the job fails with
    TARGET_TRACK_TAKEN (another track is recorded at that path) and the original
    stays."""
    world = replace_worlds(tmp_path, WRITERS["W2"])
    transcode: Callable[..., TranscodeResult] = conversion_module.transcode
    planted = []

    def transcode_while_the_path_is_taken(*args: object, **kwargs: object) -> TranscodeResult:
        result = transcode(*args, **kwargs)
        planted.append(a_track_whose_master_is_missing(world, world.new))
        return result

    monkeypatch.setattr(conversion_module, "transcode", transcode_while_the_path_is_taken)

    world.run_writer()

    assert world.job() == ("failed", TARGET_TRACK_TAKEN)
    assert not os.path.lexists(world.new)
    assert world.track_naming(world.new) == planted
    check_settled(world, Expect(OLD, 0, "kept", job=("failed", ANY_TEXT)))


@pytest.mark.parametrize("spelling", ["the same spelling", "another letter case"])
@pytest.mark.parametrize("name", ["W1", "W2"])
def test_a_row_that_takes_the_path_after_the_check_undoes_the_move(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    replace_worlds: Callable[[Path, Writer], World],
    name: str,
    spelling: str,
) -> None:
    """The move's own question was answered "free"; before the commit another
    track's row comes to name the path (two writers racing for it). The
    database refuses the commit (the unique index), and the moving sequence
    undoes what it did: the new copy leaves the library, the journal row goes,
    the staged copy is dropped. The edit raises ``NameInUse`` and the conversion's
    job fails with TARGET_TRACK_TAKEN: what each answers for another track's path."""
    world = replace_worlds(tmp_path, WRITERS[name])
    a_path = world.new if spelling == "the same spelling" else _other_case(world.new)
    flush: Callable[..., bool] = master_replace.flush_journal_rows
    planted = []

    def the_other_writer_commits(*args: object, **kwargs: object) -> bool:
        # After the question and the journal row, before the file is moved.
        planted.append(a_track_whose_master_is_missing(world, a_path))
        with world.outside():
            if a_path.parent != world.old.parent and not any(a_path.parent.iterdir()):
                a_path.parent.rmdir()
        return flush(*args, **kwargs)

    monkeypatch.setattr(master_replace, "flush_journal_rows", the_other_writer_commits)

    if name == "W1":
        with pytest.raises(NameInUse):
            world.run_writer()
    else:
        world.run_writer()
        assert world.job() == ("failed", TARGET_TRACK_TAKEN)

    assert len(planted) == 1
    assert not os.path.lexists(world.new)
    assert must(world.track(planted[0]))["file_path"] == str(a_path)
    assert world.journal() == [] and world.staged() == []
    check_settled(world, Expect(OLD, 0, "kept", job=("failed", ANY_TEXT)))


def test_a_conversion_request_is_refused_when_another_tracks_row_names_the_new_path(
    tmp_path: Path, replace_worlds: Callable[[Path, Writer], World]
) -> None:
    """At the request, as for a file on disk at the path: ``TargetPathTaken``
    (the route answers 409 ``target_exists``), and no job is queued."""
    world = replace_worlds(tmp_path, WRITERS["W3"])
    a_track_whose_master_is_missing(world, world.old.with_suffix(".mp3"))

    with pytest.raises(TargetPathTaken):
        world.orchestrator.enqueue(
            world.library(), world.uuid, "mp3", 128, must(world.track())["revision"]
        )

    assert world.sql("SELECT COUNT(*) AS n FROM conversion_jobs")[0]["n"] == 0
    check_settled(world, Expect(OLD, 0, "kept"))

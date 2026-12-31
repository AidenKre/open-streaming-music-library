"""At a start at which one of a row's files cannot be examined, or the library folder is
away, nothing of the row changes; the next start that can look finishes it."""

import errno
from pathlib import Path

import pytest

from tests.path_faults import refuse_looks_at
from tests.test_journal_settle import (
    A_NEW,
    A_OLD,
    A_TEMP,
    Expect,
    World,
    WorldArgs,
    _columns,
    _db_path,
    _regular_files,
    _rows,
    check,
    run,
    world,
)

# Per case: the row, the path that cannot be examined, and the end once it can.
UNREADABLE: dict[str, tuple[WorldArgs, str, Expect]] = {
    "the track's new file": (
        {"intent": "relocate", "db_at": "N", "o": 1, "n": 1},
        "N",
        Expect(db="N", present={"N": A_NEW}, deleted={A_OLD: "a"}),
    ),
    "the new file of a track still on its old one": (
        {"intent": "relocate", "db_at": "O", "o": 1, "n": 1},
        "N",
        Expect(db="O", present={"O": A_OLD}, deleted={A_NEW: "a"}),
    ),
    "the new file of a track that lost its own": (
        {"intent": "relocate", "db_at": "X", "o": 1, "n": 1, "x": 0},
        "N",
        Expect(db="N", present={"N": A_NEW}, deleted={A_OLD: "b"}, columns="A"),
    ),
    "the old file": (
        {"intent": "relocate", "db_at": "N", "o": 1, "n": 1},
        "O",
        Expect(db="N", present={"N": A_NEW}, deleted={A_OLD: "a"}),
    ),
    # Taken for a copy that was moved, it would prove that the row made the file at N.
    "the staged copy": (
        {"intent": "relocate", "db_at": "O", "o": 1, "n": 1, "t": 1, "contents": {"N": b"B|new"}},
        "T",
        Expect(db="O", present={"O": A_OLD, "N": b"B|new"}, tracks=("N",), deleted={A_TEMP: "a"}),
    ),
}


def _state(w: World) -> tuple[list[tuple[int]], str | None, tuple[str, float, int]]:
    return _rows(w), _db_path(w), _columns(w)


@pytest.mark.parametrize("error", [errno.EACCES, errno.EIO])
@pytest.mark.parametrize("case", list(UNREADABLE))
def test_a_row_waits_while_one_of_its_files_cannot_be_examined(
    tmp_path: Path, case: str, error: int
) -> None:
    args, unreadable, expect = UNREADABLE[case]
    w = world(tmp_path, **args)
    files, state = _regular_files(tmp_path), _state(w)

    with pytest.MonkeyPatch.context() as patch:
        refuse_looks_at(patch, w.paths[unreadable], error)
        run(w)
    assert (_regular_files(tmp_path), _state(w)) == (files, state)

    run(w)
    check(w, expect, files, state[1], state[2])


def test_a_row_waits_while_the_file_a_track_is_a_link_to_cannot_be_examined(
    tmp_path: Path,
) -> None:
    w = world(tmp_path, intent="relocate", db_at="N", o=1, n="link")
    files, state = _regular_files(tmp_path), _state(w)

    with pytest.MonkeyPatch.context() as patch:
        refuse_looks_at(patch, w.paths["N"], errno.EACCES, only_through_links=True)
        run(w)
    assert (_regular_files(tmp_path), _state(w)) == (files, state)

    run(w)
    expect = Expect(db="N", present={"O": A_OLD}, tracks=("O",), left=("N",))
    check(w, expect, files, state[1], state[2])


def test_a_row_waits_while_the_copy_an_earlier_start_placed_cannot_be_examined(
    tmp_path: Path,
) -> None:
    w = world(tmp_path, intent="relocate", db_at="X", t=1, x=0)
    w.paths["R"].parent.mkdir(parents=True)
    w.paths["T"].rename(w.paths["R"])
    files, state = _regular_files(tmp_path), _state(w)

    with pytest.MonkeyPatch.context() as patch:
        refuse_looks_at(patch, w.paths["R"], errno.EIO)
        run(w)
    assert (_regular_files(tmp_path), _state(w)) == (files, state)

    run(w)
    check(w, Expect(db="R", present={"R": A_TEMP}, columns="A"), files, state[1], state[2])


def test_a_staged_copy_is_not_put_in_place_while_the_library_folder_is_away(
    tmp_path: Path,
) -> None:
    w = world(tmp_path, intent="relocate", db_at="N", n=1, t=1)
    files, state = _regular_files(tmp_path), _state(w)
    aside = tmp_path / "aside"
    w.root.rename(aside)

    run(w)
    assert not w.root.exists()
    aside.rename(w.root)
    assert (_regular_files(tmp_path), _state(w)) == (files, state)

    run(w)
    check(w, Expect(db="N", present={"N": A_NEW}, deleted={A_TEMP: "b"}), files, state[1], state[2])

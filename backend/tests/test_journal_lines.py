"""Every line of both journal recoveries about a file names it as it lies inside
the music folder."""

from pathlib import Path

import pytest

from tests.owned_database import OwnedTestDatabase
from tests.sqlite_helpers import sqlite_error
from tests.test_journal_settle import (
    EDIT_ROWS,
    INITIAL,
    OPERATOR,
    WorldArgs,
    _add,
    _sql,
    run,
    settle,
    world,
)


def _operator_lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.name == OPERATOR]


def _rename_user(db: OwnedTestDatabase, name: str) -> None:
    with db._connection(commit=True) as conn:
        conn.execute("UPDATE users SET username = ? WHERE id = ?", (name, db.owner_id))


@pytest.mark.parametrize(
    ("kwargs", "name"),
    [
        (
            {
                "intent": "relocate",
                "db_at": "O",
                "o": 1,
                "n": 1,
                "t": 1,
                "contents": {"O": b"H|track", "N": b"X|junk"},
            },
            "owner/New/song.m4a",
        ),
        (
            {
                "intent": "convert",
                "db_at": "N",
                "o": 0,
                "n": 1,
                "t": 1,
                "contents": {"T": b"T|slow"},
            },
            "owner/Art/song (recovered {id}).m4a",
        ),
    ],
    ids=["where-it-lies", "staged-copy-at-its-new-place"],
)
def test_the_line_about_a_file_left_in_place_names_it(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, kwargs: WorldArgs, name: str
) -> None:
    w = world(tmp_path, **kwargs)

    run(w, caplog)

    name = name.format(id=w.entry_id)
    assert [line for line in _operator_lines(caplog) if "left in place" in line] == [
        f"journal entry {w.entry_id} for track {w.uuid}: "
        f'a file nothing could read was left in place: "{name}"'
    ]


def test_the_lines_about_a_removed_leftover_and_a_new_track_name_both_files(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    w = world(
        tmp_path,
        intent="relocate",
        db_at="X",
        o=1,
        n=1,
        t=1,
        x=1,
        contents={"O": b"B|foreign", "N": b"X|junk"},
    )

    run(w, caplog)

    [(new_uuid,)] = _sql(w, "SELECT uuid_id FROM tracks WHERE file_path = ?", (str(w.paths["O"]),))
    prefix = f"journal entry {w.entry_id} for track {w.uuid}"
    lines = _operator_lines(caplog)
    assert f'{prefix}: an unreadable leftover file was removed: "owner/New/song.m4a"' in lines
    assert (
        f'{prefix} settled: a leftover file became track {new_uuid} ("owner/Old/song.m4a"); '
        'an unreadable leftover file was removed ("owner/New/song.m4a")'
    ) in lines


@pytest.mark.parametrize(
    ("row", "summary"),
    [
        ("1", 'a redundant copy was removed ("owner/New/song.m4a")'),
        ("2", 'the unfinished copy was removed ("owner/New/song.m4a")'),
        ("10", 'the old file was removed ("owner/Old/song.m4a")'),
    ],
    ids=["same-audio", "unfinished-copy", "old-file"],
)
def test_the_summary_names_each_file_it_removed(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, row: str, summary: str
) -> None:
    kwargs, expect = EDIT_ROWS[row]
    w = settle(tmp_path, {"intent": "relocate", **kwargs}, expect, caplog)

    assert f"journal entry {w.entry_id} for track {w.uuid} settled: {summary}" in _operator_lines(
        caplog
    )


def test_a_kept_row_names_the_tracks_file_and_its_person(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    w = world(tmp_path, intent="relocate", db_at="N", o=1, n=1, t=0)
    _rename_user(w.db, "Sam")
    monkeypatch.setattr(w.db, "make_durable", lambda *a, **k: False)

    run(w, caplog)

    assert (
        f"journal entry {w.entry_id} for track {w.uuid} kept: the database flush failed; "
        '"owner/New/song.m4a" of user "Sam" cannot be edited, converted or deleted until '
        "its record is settled; every start tries again"
    ) in _operator_lines(caplog)


@pytest.mark.parametrize(
    ("kwargs", "name"),
    [
        ({"o": 1, "contents": {"O": b"T|slow"}}, "owner/Old/song.m4a"),
        ({"o": 0, "n": 1, "contents": {"N": b"T|slow"}}, "owner/New/song.m4a"),
    ],
    ids=["at-the-old-path", "at-the-new-path"],
)
def test_a_kept_row_of_a_gone_track_names_the_file_of_the_row(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, kwargs: WorldArgs, name: str
) -> None:
    w = world(tmp_path, **{"intent": "relocate", "db_at": "gone", **kwargs})

    run(w, caplog)

    assert (
        f"journal entry {w.entry_id} for track {w.uuid} kept: a file could not be examined; "
        f'no track has the file "{name}" of user "owner" now'
    ) in _operator_lines(caplog)


def test_a_kept_row_of_a_cut_off_import_names_its_file(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    w = world(tmp_path, intent="relocate", db_at="gone")
    cut_off = w.root / "cut.m4a"
    cut_off.write_bytes(b"T|slow")
    w.db.insert_journal_entry("relocate", "gone-uuid", None, str(cut_off), None)

    run(w, caplog)

    assert any(
        line.endswith('no track has the file "owner/cut.m4a" of user "owner" now')
        for line in _operator_lines(caplog)
    )


def test_a_file_that_cannot_be_named_never_stops_the_other_rows(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    w = world(tmp_path, intent="relocate", db_at="O", o=1)
    other = w.root / "Two" / "two.m4a"
    other.parent.mkdir()
    other.write_bytes(b"A|two")
    second = _add(w.db, other, INITIAL, title="Two")
    w.db.insert_journal_entry("inplace", second.uuid_id, str(other), None, None)
    real = w.db.get_track_file_path

    def first_fails(uuid_id: str, **kwargs: int) -> str | None:
        if uuid_id == w.uuid:
            raise sqlite_error("database disk image is malformed")
        return real(uuid_id, **kwargs)

    monkeypatch.setattr(w.db, "get_track_file_path", first_fails)

    run(w, caplog)

    assert _sql(w, "SELECT uuid_id FROM edit_journal") == [(w.uuid,)]
    assert (
        f"journal entry {w.entry_id} for track {w.uuid} kept: OperationalError; "
        "its file and user could not be read"
    ) in _operator_lines(caplog)


def test_a_name_with_control_characters_stays_on_its_line(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    w = world(tmp_path, intent="relocate", db_at="gone")
    odd = w.root / "a\nb\x1b.m4a"
    odd.write_bytes(b"X|junk")
    w.db.insert_journal_entry("relocate", "gone-uuid", str(odd), None, None)

    run(w, caplog)

    lines = _operator_lines(caplog)
    assert any(line.endswith('left in place: "owner/a\\nb\\x1b.m4a"') for line in lines)
    assert all(line.isprintable() for line in lines)

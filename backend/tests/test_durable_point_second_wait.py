"""The second durable point skips its wait when the first gave up.

A tag edit that moves the file and a conversion that changes its path take two
durable points: one after the journal row insert, before the move, and one
after the commit, before the old file is deleted. Each waits up to one second
for a busy database. When the first point answered False or raised, the second
tries once without waiting (``make_durable(timeout=0)``), so the extra wait
stays at about one second. If the database became free in between, the second
point works anyway and the old file goes as usual; if it is still busy, the
old file and the row are kept exactly as when any second point fails. When
the first point succeeded, the second waits as usual. Each failed point writes
one operator line with the entry's id and the track's uuid, and no path. A
failed first point never fails the edit or the job: the file still moves.

Timing-free: a stand-in records the ``timeout`` each call asks for; nothing sleeps.
"""

import logging
from pathlib import Path

import pytest

import tests.conversion_fixtures as conv
from app.models.write_mode import WriteMode
from app.services import metadata
from app.services import track_editor as track_editor_module
from app.services.track_editor import PendingOldMasters, TrackEditor
from tests.durable_point_stand_in import (
    FAILURE_IDS,
    FAILURES,
    OPERATOR,
    ORDINARY_WAIT,
    Failure,
    entry_ids,
    operator_lines,
    stand_in_durable_point,
)
from tests.identity_editor_fixtures import _settle
from tests.lossy_conversion_fixtures import install_lossy_conversion_tools
from tests.replace_matrix_rig import master
from tests.rows import must
from tests.tool_call_capture import bound_to
from tests.tool_stand_ins import copying_tags
from tests.track_editor_fixtures import _add_track, _db, _lib

NO_WAIT = 0
# The line of each failed point, as the operator reads it.
MOVING_LINE = (
    "journal entry {entry} for track {uuid}: the file is about to move although it could not be "
    "confirmed just now that database.db holds every saved change (the entry itself is "
    "already on disk)"
)
WAITING_LINE = "journal entry {entry} for track {uuid}: the old file waits for a database flush"


class _Edit:
    """A tag edit that moves the track's file to a new folder."""

    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(
            track_editor_module,
            "write_metadata_tags",
            bound_to(metadata.write_metadata_tags)(copying_tags),
        )
        library = tmp_path / "music"
        self.old = library / "owner" / "Art" / "song.m4a"
        self.old.parent.mkdir(parents=True)
        self.old.write_bytes(b"tiny m4a master")
        self.db = _db(tmp_path)
        self.track = _add_track(self.db, self.old, "Old", "Art")
        _settle(self.db, self.track.uuid_id)
        self.new = library / "owner" / "New" / self.old.name
        self.original = self.old.read_bytes()
        self.pending = PendingOldMasters()
        self.editor = TrackEditor(library, library / ".staging", pending_old_masters=self.pending)

    def run(self) -> None:
        revision, written = self.editor.apply_edit(
            _lib(self.db),
            self.track.uuid_id,
            {"artist": "New"},
            must(self.db.get_track_by_uuid(self.track.uuid_id)).revision,
            WriteMode.db_and_master,
        )
        assert (
            written is True
            and revision == must(self.db.get_track_by_uuid(self.track.uuid_id)).revision
        )


class _Conversion:
    """A flac -> aac conversion: the file's path changes (song.flac -> song.m4a)."""

    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.db, self.orch, self.coordinator = conv._make_orchestrator(tmp_path)
        install_lossy_conversion_tools(monkeypatch, self.orch)
        self.pending = PendingOldMasters()
        self.orch.pending_old_masters = self.pending
        self.old = conv._root(tmp_path) / "song.flac"
        self.old.write_bytes(master("F", "T", "Art"))
        self.track = conv._add_track(self.db, self.old, codec="flac")
        self.new = self.old.with_suffix(".m4a")
        self.original = self.old.read_bytes()

    def run(self) -> None:
        job_id = self.orch.enqueue(
            conv._lib(self.orch), self.track.uuid_id, "aac", 192, self.track.revision
        )
        conv._run_submitted(self.coordinator)
        assert must(self.db.get_conversion_job(job_id))["status"] == "done"


WRITERS = [_Edit, _Conversion]
WRITER_IDS = ["moving-edit", "path-changing-conversion"]


def _registered(w: _Edit | _Conversion) -> bool:
    [row] = w.db.list_journal_entries()
    return w.pending.holds(row)


@pytest.mark.parametrize("failure", FAILURES, ids=FAILURE_IDS)
@pytest.mark.parametrize("writer", WRITERS, ids=WRITER_IDS)
def test_a_failed_first_point_is_named_once_and_the_second_does_not_wait(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    writer: type[_Edit | _Conversion],
    failure: Failure,
) -> None:
    """The database became free in between: the second point, without waiting,
    answers True, and the old file and the row go as usual."""
    w = writer(tmp_path, monkeypatch)
    point = stand_in_durable_point(monkeypatch, w.db, [failure, True], lambda: entry_ids(w.db))

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        w.run()

    assert point.waits == [ORDINARY_WAIT, NO_WAIT]
    assert w.db.get_track_file_path(w.track.uuid_id) == str(w.new) and w.new.exists()
    assert not w.old.exists()
    assert w.db.list_journal_entries() == []
    [entry] = point.seen[0]
    assert operator_lines(caplog) == [MOVING_LINE.format(entry=entry, uuid=w.track.uuid_id)]


@pytest.mark.parametrize("second", FAILURES, ids=["second-" + i for i in FAILURE_IDS])
@pytest.mark.parametrize("first", FAILURES, ids=["first-" + i for i in FAILURE_IDS])
@pytest.mark.parametrize("writer", WRITERS, ids=WRITER_IDS)
def test_two_failed_points_keep_the_old_file_and_name_the_entry_in_both_lines(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    writer: type[_Edit | _Conversion],
    first: Failure,
    second: Failure,
) -> None:
    """Still busy: the old file, the row and the registry entry are kept."""
    w = writer(tmp_path, monkeypatch)
    point = stand_in_durable_point(monkeypatch, w.db, [first, second])

    with caplog.at_level(logging.WARNING, logger=OPERATOR):
        w.run()

    assert point.waits == [ORDINARY_WAIT, NO_WAIT]
    assert w.db.get_track_file_path(w.track.uuid_id) == str(w.new) and w.new.exists()
    assert w.old.read_bytes() == w.original
    assert _registered(w)
    [entry] = entry_ids(w.db)
    assert operator_lines(caplog) == [
        line.format(entry=entry, uuid=w.track.uuid_id) for line in (MOVING_LINE, WAITING_LINE)
    ]


@pytest.mark.parametrize("second", [True, False], ids=["second-succeeds", "second-fails"])
@pytest.mark.parametrize("writer", WRITERS, ids=WRITER_IDS)
def test_after_a_successful_first_point_the_second_waits_as_today(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, writer: type[_Edit | _Conversion], second: bool
) -> None:
    w = writer(tmp_path, monkeypatch)
    point = stand_in_durable_point(monkeypatch, w.db, [True, second])

    w.run()

    assert point.waits == [ORDINARY_WAIT, ORDINARY_WAIT]
    assert w.old.exists() is (not second)
    assert len(w.db.list_journal_entries()) == (0 if second else 1)
    if not second:
        assert _registered(w)

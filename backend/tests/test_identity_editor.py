"""The master writers as identity writers.

A writer bumps ``generation`` only after the new bytes are at the master
path. The relocating write marks ``tag_write`` in its commit
(``master_rewritten=True`` only from ``_relocate``); the in-place write marks
in a short transaction after ``os.replace`` and before the journal row is
deleted; journal recovery marks by intent. A DB-only edit, a WAV or a missing
master leaves identity byte-identical. Every mark signals after its commit.
"""

import os
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

import app.services.track_editor as track_editor_mod
from app.database.tracks import SIZE_UNCHANGED, RevisionConflict
from app.models.track import Track
from app.models.write_mode import WriteMode
from app.services.metadata import write_metadata_tags
from app.services.track_editor import reconcile_journal
from tests.identity_editor_fixtures import DIGEST, SpyWakeup, _editor, _identity, _settle, _world
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.rows import must
from tests.sqlite_helpers import sqlite_error
from tests.tool_call_capture import bound_to
from tests.tool_stand_ins import copying_tags
from tests.track_editor_fixtures import _add_track, _db, _lib

type _MastersWorld = Callable[[Path], tuple[Path, Path, OwnedTestDatabase, Track, dict | None]]


def _fake_master(path: Path, **tags: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"fake m4a")


@pytest.fixture
def fake_masters(monkeypatch: pytest.MonkeyPatch) -> _MastersWorld:
    """A `_world` whose master is a few stand-in bytes, with the tag writer
    copying them: no ffmpeg runs. The writer's call is still checked against
    the real function's signature."""
    monkeypatch.setattr(
        track_editor_mod, "write_metadata_tags", bound_to(write_metadata_tags)(copying_tags)
    )

    def world(
        tmp_path: Path, name: str = "song.m4a"
    ) -> tuple[Path, Path, OwnedTestDatabase, Track, dict | None]:
        return _world(tmp_path, name, write_audio=_fake_master)

    return world


def _tag_write_marked(row: dict) -> bool:
    return (
        row["generation"],
        row["exact_state"],
        row["exact_digest"],
        row["fp_state"],
        row["match_state"],
        row["priority"],
    ) == (4, "pending", DIGEST, "current", "pending", 0)


# --- the DB spine: master_rewritten ------------------------------------------------


def _plain_track(tmp_path: Path) -> tuple[OwnedTestDatabase, Track, dict | None]:
    db = _db(tmp_path)
    track = _add_track(db, tmp_path / "music" / "owner" / "a.m4a", "T", "Art")
    return db, track, _settle(db, track.uuid_id)


def test_a_plain_metadata_edit_never_touches_identity(tmp_path: Path) -> None:
    db, track, before = _plain_track(tmp_path)

    db.apply_track_metadata_edit(
        track.uuid_id, {"title": "New"}, track.revision, file_size=SIZE_UNCHANGED
    )

    assert _identity(db, track.uuid_id) == before


def test_a_rewritten_master_marks_the_exact_layer_stale_in_the_edit_commit(tmp_path: Path) -> None:
    db, track, _ = _plain_track(tmp_path)

    db.apply_track_metadata_edit(
        track.uuid_id,
        {"title": "New"},
        track.revision,
        master_rewritten=True,
        file_size=SIZE_UNCHANGED,
    )

    assert _tag_write_marked(must(_identity(db, track.uuid_id)))


def test_a_refused_edit_leaves_identity_untouched(tmp_path: Path) -> None:
    db, track, before = _plain_track(tmp_path)

    with pytest.raises(RevisionConflict):
        db.apply_track_metadata_edit(
            track.uuid_id,
            {"title": "New"},
            track.revision - 1,
            master_rewritten=True,
            file_size=SIZE_UNCHANGED,
        )

    assert _identity(db, track.uuid_id) == before


# --- relocation (the move happens before the commit) --------------------------------


def test_a_relocating_edit_marks_after_the_move_and_signals_after_commit(
    tmp_path: Path, fake_masters: _MastersWorld
) -> None:
    library, _audio, db, track, _ = fake_masters(tmp_path)
    wakeup = SpyWakeup(db, track.uuid_id)

    _editor(library, wakeup).apply_edit(
        _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_and_master
    )

    assert (library / "owner" / "New" / "song.m4a").is_file()
    assert _tag_write_marked(must(_identity(db, track.uuid_id)))
    assert wakeup.seen == [4]


def test_a_relocation_whose_commit_fails_leaves_identity_untouched(
    tmp_path: Path, fake_masters: _MastersWorld, monkeypatch: pytest.MonkeyPatch
) -> None:
    library, _audio, db, track, before = fake_masters(tmp_path)
    wakeup = SpyWakeup(db, track.uuid_id)

    def boom(*args: object, **kwargs: object) -> NoReturn:
        raise RuntimeError("commit failed after the move")

    monkeypatch.setattr(db, "apply_track_metadata_edit", boom)
    with pytest.raises(RuntimeError):
        _editor(library, wakeup).apply_edit(
            _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_and_master
        )

    assert _identity(db, track.uuid_id) == before
    assert wakeup.seen == []


# --- edits that never rewrite the master ------------------------------------------


def test_a_db_only_edit_leaves_identity_byte_identical(
    tmp_path: Path, fake_masters: _MastersWorld
) -> None:
    library, _audio, db, track, before = fake_masters(tmp_path)
    wakeup = SpyWakeup(db, track.uuid_id)

    _editor(library, wakeup).apply_edit(
        _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_only
    )

    assert _identity(db, track.uuid_id) == before
    assert wakeup.seen == []


def test_a_wav_master_edit_leaves_identity_byte_identical(tmp_path: Path) -> None:
    library = tmp_path / "music"
    wav = library / "owner" / "Art" / "song.wav"
    wav.parent.mkdir(parents=True)
    wav.write_bytes(b"RIFFfake")
    db = _db(tmp_path)
    track = _add_track(db, wav, "Old", "Art")
    before = _settle(db, track.uuid_id)
    wakeup = SpyWakeup(db, track.uuid_id)

    _, written = _editor(library, wakeup).apply_edit(
        _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_and_master
    )

    assert written is False
    assert _identity(db, track.uuid_id) == before
    assert wakeup.seen == []


def test_a_missing_master_edit_leaves_identity_byte_identical(tmp_path: Path) -> None:
    library = tmp_path / "music"
    db = _db(tmp_path)
    track = _add_track(db, library / "owner" / "Art" / "gone.m4a", "Old", "Art")
    before = _settle(db, track.uuid_id)
    wakeup = SpyWakeup(db, track.uuid_id)

    _, written = _editor(library, wakeup).apply_edit(
        _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_and_master
    )

    assert written is False
    assert _identity(db, track.uuid_id) == before
    assert wakeup.seen == []


# --- in place (the DB commits before os.replace) ----------------------------------


def test_an_in_place_edit_marks_after_the_replace_as_it_ends_its_journal_row(
    tmp_path: Path, fake_masters: _MastersWorld, monkeypatch: pytest.MonkeyPatch
) -> None:
    library, audio, db, track, _before = fake_masters(tmp_path)
    wakeup = SpyWakeup(db, track.uuid_id)
    at_replace, at_journal_delete = [], []
    real_replace, real_finish = os.replace, db.finish_swaps

    def replace(src: Path, dst: Path) -> None:
        at_replace.append(must(_identity(db, track.uuid_id))["generation"])
        return real_replace(src, dst)

    def finish_swaps(entry_ids: list[int], **kwargs: object) -> None:
        at_journal_delete.append(must(_identity(db, track.uuid_id))["generation"])
        real_finish(entry_ids, **kwargs)
        at_journal_delete.append(must(_identity(db, track.uuid_id))["generation"])

    monkeypatch.setattr(track_editor_mod.os, "replace", replace)
    monkeypatch.setattr(db, "finish_swaps", finish_swaps)
    _, written = _editor(library, wakeup).apply_edit(
        _lib(db), track.uuid_id, {"title": "New"}, track.revision, WriteMode.db_and_master
    )

    assert written is True and audio.is_file()
    assert at_replace == [3], "the edit's own commit must not mark: the bytes are not in place yet"
    assert at_journal_delete == [3, 4], "marked in the commit that ends the row"
    assert _tag_write_marked(must(_identity(db, track.uuid_id)))
    assert wakeup.seen == [4]


def test_a_failed_replace_leaves_identity_untouched_and_the_journal_for_recovery(
    tmp_path: Path, fake_masters: _MastersWorld, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Fault injection between the commit and os.replace: nothing is marked."""
    library, _audio, db, track, before = fake_masters(tmp_path)
    wakeup = SpyWakeup(db, track.uuid_id)

    def replace(src: Path, dst: Path) -> NoReturn:
        raise OSError("disk full")

    monkeypatch.setattr(track_editor_mod.os, "replace", replace)
    with pytest.raises(track_editor_mod.MasterSwapPending):
        _editor(library, wakeup).apply_edit(
            _lib(db), track.uuid_id, {"title": "New"}, track.revision, WriteMode.db_and_master
        )

    assert _identity(db, track.uuid_id) == before
    assert wakeup.seen == []
    assert [e["intent"] for e in db.list_journal_entries()] == ["inplace"]


# --- journal recovery marks by intent -----------------------------------------------


def _recovery_world(tmp_path: Path) -> tuple[OwnedTestDatabase, Path, Path, Path]:
    db = _db(tmp_path)
    (tmp_path / "owner" / "sub").mkdir(parents=True)
    (tmp_path / ".staging").mkdir()
    old = tmp_path / "owner" / "old.m4a"
    new = tmp_path / "owner" / "sub" / "new.m4a"
    temp = tmp_path / ".staging" / "temp.m4a"
    return db, old, new, temp


def _conversion_marked(row: dict) -> bool:
    # A 'conversion' mark means the audio changed, so the old digest is cleared
    # (unknown until re-hashed); every layer is still pending.
    return (
        row["generation"],
        row["exact_state"],
        row["exact_kind"],
        row["exact_digest"],
        row["fp_state"],
        row["match_state"],
        row["priority"],
    ) == (4, "pending", None, None, "pending", "pending", 0)


@pytest.mark.parametrize("temp_left", [True, False])
def test_recovering_an_in_place_edit_marks_a_tag_write(tmp_path: Path, temp_left: bool) -> None:
    db, old, _, temp = _recovery_world(tmp_path)
    old.write_bytes(b"stale")
    if temp_left:
        temp.write_bytes(b"fresh")
    track = _add_track(db, old, "T", "Art")
    _settle(db, track.uuid_id)
    db.insert_journal_entry("inplace", track.uuid_id, str(old), None, str(temp))
    wakeup = SpyWakeup(db, track.uuid_id)

    reconcile_journal(db, tmp_path, identity_signal=wakeup)

    assert _tag_write_marked(must(_identity(db, track.uuid_id)))
    assert wakeup.seen == [4]
    assert db.list_journal_entries() == []


def test_recovering_a_committed_relocation_marks_a_tag_write(tmp_path: Path) -> None:
    db, old, new, _ = _recovery_world(tmp_path)
    old.write_bytes(b"old")
    new.write_bytes(b"new")
    track = _add_track(db, new, "T", "Art")  # the DB already points at new_path
    _settle(db, track.uuid_id)
    db.insert_journal_entry("relocate", track.uuid_id, str(old), str(new), None)

    reconcile_journal(db, tmp_path)

    assert _tag_write_marked(must(_identity(db, track.uuid_id)))


@pytest.mark.parametrize("intent", ["relocate", "convert"])
def test_recovering_an_uncommitted_move_leaves_identity_untouched(
    tmp_path: Path, intent: str
) -> None:
    db, old, new, _ = _recovery_world(tmp_path)
    old.write_bytes(b"old")
    new.write_bytes(b"new")
    track = _add_track(db, old, "T", "Art")  # the DB still points at old_path
    before = _settle(db, track.uuid_id)
    db.insert_journal_entry(intent, track.uuid_id, str(old), str(new), None)
    wakeup = SpyWakeup(db, track.uuid_id)

    reconcile_journal(db, tmp_path, identity_signal=wakeup)

    assert _identity(db, track.uuid_id) == before
    assert wakeup.seen == []


def test_recovering_an_in_place_conversion_marks_every_layer(tmp_path: Path) -> None:
    db, old, _, temp = _recovery_world(tmp_path)
    old.write_bytes(b"alac")
    temp.write_bytes(b"aac")
    track = _add_track(db, old, "T", "Art")
    _settle(db, track.uuid_id)
    db.insert_journal_entry("convert", track.uuid_id, str(old), None, str(temp))

    reconcile_journal(db, tmp_path)

    assert old.read_bytes() == b"aac"
    assert _conversion_marked(must(_identity(db, track.uuid_id)))


def test_recovering_a_committed_relocating_conversion_marks_every_layer(tmp_path: Path) -> None:
    db, old, new, _ = _recovery_world(tmp_path)
    old.write_bytes(b"flac")
    new.write_bytes(b"alac")
    track = _add_track(db, new, "T", "Art")
    _settle(db, track.uuid_id)
    db.insert_journal_entry("convert", track.uuid_id, str(old), str(new), None)

    reconcile_journal(db, tmp_path)

    assert _conversion_marked(must(_identity(db, track.uuid_id)))


def test_recovery_marks_only_through_the_journal_owners_track(tmp_path: Path) -> None:
    """A journal row naming another owner's track marks nothing."""
    db, _, _, _ = _recovery_world(tmp_path)
    alex = add_test_user(db, "Alex")
    target = tmp_path / "alex" / "song.m4a"
    target.parent.mkdir()
    target.write_bytes(b"x")
    track = _add_track(db, tmp_path / "owner" / "song.m4a", "T", "Art")  # the test owner's
    before = _settle(db, track.uuid_id)
    db.insert_journal_entry("inplace", track.uuid_id, str(target), None, None, owner_id=alex)

    reconcile_journal(db, tmp_path)

    assert _identity(db, track.uuid_id) == before


# --- the wake-up order and a failing mark ---------------------------------------------


class JournalSpyWakeup:
    """Records how many journal rows exist at each notify (the worker skips a
    uuid that still has one, so a wake-up before the delete is wasted)."""

    def __init__(self, db: OwnedTestDatabase) -> None:
        self.db, self.journal_rows = db, []

    def notify(self) -> None:
        self.journal_rows.append(len(self.db.list_journal_entries()))


def test_a_relocating_edit_signals_only_after_its_journal_row_is_gone(
    tmp_path: Path, fake_masters: _MastersWorld
) -> None:
    """The wake-up comes after the journal delete, so the worker
    never wakes to a uuid it must skip."""
    library, _audio, db, track, _ = fake_masters(tmp_path)
    wakeup = JournalSpyWakeup(db)

    _editor(library, wakeup).apply_edit(
        _lib(db), track.uuid_id, {"artist": "New"}, track.revision, WriteMode.db_and_master
    )

    assert wakeup.journal_rows == [0]


def test_an_in_place_edit_whose_mark_fails_still_succeeds_and_recovery_marks(
    tmp_path: Path, fake_masters: _MastersWorld, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The edit and the new bytes are both committed when the mark runs, so a
    locked database there must not fail the edit (a retry would 409). The
    journal row stays, nothing is signalled, and recovery marks."""
    library, _audio, db, track, before = fake_masters(tmp_path)
    wakeup = SpyWakeup(db, track.uuid_id)

    def locked(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    with monkeypatch.context() as locked_mark:
        locked_mark.setattr(db, "finish_swaps", locked)
        rev, written = _editor(library, wakeup).apply_edit(
            _lib(db), track.uuid_id, {"title": "New"}, track.revision, WriteMode.db_and_master
        )

    assert written is True and rev > track.revision
    assert _identity(db, track.uuid_id) == before
    assert wakeup.seen == []
    assert [e["intent"] for e in db.list_journal_entries()] == ["inplace"]

    reconcile_journal(db, library)

    assert _tag_write_marked(must(_identity(db, track.uuid_id)))
    assert db.list_journal_entries() == []

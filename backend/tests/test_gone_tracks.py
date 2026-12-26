"""Which tracks count as having no file: the question behind every skip of an upload."""

from pathlib import Path

from app.library import Library
from app.services.lost_tracks import gone_tracks
from tests.chmod_denial import without_access
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import add_journal, add_track


def test_only_a_file_proven_absent_counts_as_gone(db: OwnedTestDatabase, tmp_path: Path) -> None:
    root = tmp_path / "library"
    closed = root / "closed"
    closed.mkdir(parents=True)
    (root / "present.flac").write_bytes(b"audio")
    present = add_track(db, root / "present.flac")
    missing = add_track(db, root / "missing.flac")
    being_edited = add_track(db, root / "moving.flac")
    add_journal(db, being_edited)
    unreadable = add_track(db, closed / "hidden.flac")
    asked = [unreadable, being_edited, missing, present, "no-such-track"]
    library = Library(db, db.owner_id, root=root)

    with without_access(closed):
        assert gone_tracks(library, asked) == {missing}

    # Without the library folder every file seems absent: nothing is known.
    root.rename(tmp_path / "unmounted")
    assert gone_tracks(library, asked) == frozenset()
    assert gone_tracks(Library(db, db.owner_id), asked) == frozenset()

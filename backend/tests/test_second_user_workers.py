"""``.staging`` stays flat, so ``reconcile_conversion_jobs`` (top level only)
still finds a second user's staged files: a temp owned by sam's journal row is
kept, sam's orphaned conversion temps are swept, and no per-owner
subdirectory is ever needed.

Rows carrying the owner, recovery against the owner's root, pruning no higher
than that root and workers reading the owner from the row are covered by
test_owner_isolation, test_track_editor and test_conversion; this file adds
the staging cases for a non-admin owner.
"""

from pathlib import Path

from app.database.track_writes import JournalRow
from app.library import Library
from app.services.conversion import reconcile_conversion_jobs
from tests.database_fixtures import OwnedTestDatabase
from tests.owned_database import add_test_user


def test_a_second_users_journal_owned_temp_is_kept_and_their_orphans_swept(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    sam = Library(db, add_test_user(db, "sam"))
    staging = tmp_path / ".staging"
    staging.mkdir()
    owned = staging / "s1.tagged.m4a"
    orphan_convert = staging / "s2.convert.m4a"
    orphan_tagged = staging / "s2.tagged.m4a"
    for path in (owned, orphan_convert, orphan_tagged):
        path.write_bytes(b"x")
    sam.insert_journal_entries(
        [
            JournalRow(
                "convert", "s1", old_path=str(tmp_path / "sam" / "s1.mp3"), temp_path=str(owned)
            )
        ]
    )

    reconcile_conversion_jobs(db, staging)

    assert owned.exists()
    assert not orphan_convert.exists()
    assert not orphan_tagged.exists()

"""``OwnedTestDatabase``: the direct-database tests' owner adapter.

Every owned ``Database`` method takes a required keyword-only
``owner_id``. The hundreds of existing direct-database call sites predate
owners, so the test helpers build an ``OwnedTestDatabase`` instead: it seeds
one test user on ``initialize()`` and passes that user's id to every
owner-requiring method the caller did not give an owner. An explicit
``owner_id`` always wins, so multi-user tests can use the same instance.

Production code never uses this class. ``OWNER_METHODS`` names the methods
it fills in an owner for; a method missing from it needs an explicit
``owner_id`` from the test.
"""

import functools
import sqlite3
from collections.abc import Callable
from typing import Any, cast

from app.database.browse import SearchResults, TrackChange
from app.database.database import Database
from app.database.track_writes import JournalRow, StagedMaster
from app.database.tracks import EditApplied
from app.models.album import Album
from app.models.artist import Artist
from app.models.lastfm import BindResult, EnableOutcome
from app.models.track import Track
from tests.track_removal import delete_track

TEST_OWNER_USERNAME = "owner"


def _with_default_owner[R](method: Callable[..., R]) -> Callable[..., R]:
    @functools.wraps(method)
    def wrapper(self: "OwnedTestDatabase", *args: object, **kwargs: object) -> R:
        kwargs.setdefault("owner_id", self.owner_id)
        return method(self, *args, **kwargs)

    return wrapper


class OwnedTestDatabase(Database):
    # None until initialize() seeds the owner (a few tests never initialize);
    # typed int so the tests that did initialize can use it as an owner.
    owner_id: int = cast("int", None)

    # Each method below is one the tests call without an owner: not every
    # method that requires ``owner_id`` (most are called with an explicit one).
    add_track: Callable[..., bool] = _with_default_owner(Database.add_track)
    insert_conversion_job: Callable[..., int] = _with_default_owner(Database.insert_conversion_job)
    insert_history_events: Callable[..., list[str]] = _with_default_owner(
        Database.insert_history_events
    )
    get_tracks: Callable[..., list[Track]] = _with_default_owner(Database.get_tracks)
    get_tracks_count: Callable[..., int | None] = _with_default_owner(Database.get_tracks_count)
    get_track_by_uuid: Callable[..., Track | None] = _with_default_owner(Database.get_track_by_uuid)
    apply_track_metadata_edit: Callable[..., EditApplied] = _with_default_owner(
        Database.apply_track_metadata_edit
    )
    get_track_file_path: Callable[..., str | None] = _with_default_owner(
        Database.get_track_file_path
    )
    get_all_track_uuids: Callable[..., list[str]] = _with_default_owner(
        Database.get_all_track_uuids
    )
    get_changes: Callable[..., tuple[list[TrackChange], int, int | None]] = _with_default_owner(
        Database.get_changes
    )
    get_artists: Callable[..., list[Artist] | None] = _with_default_owner(Database.get_artists)
    get_artists_count: Callable[..., int | None] = _with_default_owner(Database.get_artists_count)
    get_albums: Callable[..., list[Album] | None] = _with_default_owner(Database.get_albums)
    get_albums_count: Callable[..., int | None] = _with_default_owner(Database.get_albums_count)
    get_search_results: Callable[..., SearchResults] = _with_default_owner(
        Database.get_search_results
    )
    get_history_changes: Callable[..., tuple[list[dict[str, Any]], int, int | None]] = (
        _with_default_owner(Database.get_history_changes)
    )
    get_conversion_job: Callable[..., dict | None] = _with_default_owner(
        Database.get_conversion_job
    )
    list_conversion_jobs_with_status: Callable[..., list[dict]] = _with_default_owner(
        Database.list_conversion_jobs_with_status
    )
    list_conversion_jobs: Callable[..., tuple[list[dict], int | None]] = _with_default_owner(
        Database.list_conversion_jobs
    )
    mark_conversion_job_running: Callable[..., bool] = _with_default_owner(
        Database.mark_conversion_job_running
    )
    mark_conversion_job_failed: Callable[..., bool] = _with_default_owner(
        Database.mark_conversion_job_failed
    )
    mark_conversion_job_cancelled: Callable[..., bool] = _with_default_owner(
        Database.mark_conversion_job_cancelled
    )
    settle_swapped_conversion_job: Callable[..., bool] = _with_default_owner(
        Database.settle_swapped_conversion_job
    )
    complete_conversion_job: Callable[..., tuple[int, int | None]] = _with_default_owner(
        Database.complete_conversion_job
    )
    undo_inplace_conversion: Callable[..., int | None] = _with_default_owner(
        Database.undo_inplace_conversion
    )
    list_journal_entries: Callable[..., list[dict]] = _with_default_owner(
        Database.list_journal_entries
    )
    get_journal_entry: Callable[..., dict | None] = _with_default_owner(Database.get_journal_entry)
    has_journal_entry_for_uuid: Callable[..., bool] = _with_default_owner(
        Database.has_journal_entry_for_uuid
    )
    staged_master_copy: Callable[..., StagedMaster | None] = _with_default_owner(
        Database.staged_master_copy
    )
    delete_journal_entry: Callable[..., None] = _with_default_owner(Database.delete_journal_entry)
    get_tracks_missing_cover_art: Callable[..., list[Track]] = _with_default_owner(
        Database.get_tracks_missing_cover_art
    )
    update_track_cover_art_id: Callable[..., bool] = _with_default_owner(
        Database.update_track_cover_art_id
    )
    get_user_setting: Callable[..., str | None] = _with_default_owner(Database.get_user_setting)
    set_user_setting: Callable[..., None] = _with_default_owner(Database.set_user_setting)
    filter_owned_track_uuids: Callable[..., list[str]] = _with_default_owner(
        Database.filter_owned_track_uuids
    )
    owns_cover_art: Callable[..., bool] = _with_default_owner(Database.owns_cover_art)
    mark_audio_identity_stale: Callable[..., bool] = _with_default_owner(
        Database.mark_audio_identity_stale
    )
    write_conversion_identity: Callable[..., bool] = _with_default_owner(
        Database.write_conversion_identity
    )
    get_audio_identity: Callable[..., dict | None] = _with_default_owner(
        Database.get_audio_identity
    )
    set_duplicate_candidate_status: Callable[..., bool] = _with_default_owner(
        Database.set_duplicate_candidate_status
    )
    get_identity_coverage_summary: Callable[..., dict] = _with_default_owner(
        Database.get_identity_coverage_summary
    )
    is_pending_deletion: Callable[..., bool] = _with_default_owner(Database.is_pending_deletion)
    get_deletion_preview_facts: Callable[..., dict[str, dict]] = _with_default_owner(
        Database.get_deletion_preview_facts
    )
    create_deletion_job: Callable[..., bool] = _with_default_owner(Database.create_deletion_job)
    get_deletion_job: Callable[..., dict | None] = _with_default_owner(Database.get_deletion_job)
    list_deletion_jobs: Callable[..., list[dict]] = _with_default_owner(Database.list_deletion_jobs)
    list_duplicate_candidates: Callable[..., list[dict]] = _with_default_owner(
        Database.list_duplicate_candidates
    )
    count_duplicate_candidates: Callable[..., dict] = _with_default_owner(
        Database.count_duplicate_candidates
    )
    get_lastfm_connection: Callable[..., dict | None] = _with_default_owner(
        Database.get_lastfm_connection
    )
    store_lastfm_pending_token: Callable[..., None] = _with_default_owner(
        Database.store_lastfm_pending_token
    )
    clear_lastfm_pending_token: Callable[..., bool] = _with_default_owner(
        Database.clear_lastfm_pending_token
    )
    bind_lastfm_session: Callable[..., BindResult] = _with_default_owner(
        Database.bind_lastfm_session
    )
    enable_lastfm_scrobbling: Callable[..., EnableOutcome] = _with_default_owner(
        Database.enable_lastfm_scrobbling
    )
    disconnect_lastfm: Callable[..., None] = _with_default_owner(Database.disconnect_lastfm)
    get_lastfm_outbox_summary: Callable[..., dict] = _with_default_owner(
        Database.get_lastfm_outbox_summary
    )

    def initialize(self) -> bool:
        result = super().initialize()
        self.owner_id = self._seed_test_owner()
        return result

    def delete_track(
        self, uuid_id: str, timeout: float = 5, *, owner_id: int | None = None
    ) -> bool:
        """Test set-up, not a method of the product's ``Database`` (the server
        deletes a track only through a deletion job): see
        ``tests.track_removal.delete_track``."""
        return delete_track(self, uuid_id, owner_id=owner_id, timeout=timeout)

    def insert_journal_entry(
        self,
        intent: str,
        uuid_id: str,
        old_path: str | None = None,
        new_path: str | None = None,
        temp_path: str | None = None,
        conversion_job_id: int | None = None,
        *,
        owner_id: int | None = None,
    ) -> int:
        """Test set-up, not a method of the product's ``Database``: one journal row
        by its columns."""
        row = JournalRow(intent, uuid_id, old_path, new_path, temp_path, conversion_job_id)
        owner = self.owner_id if owner_id is None else owner_id
        return self.insert_journal_entries([row], owner_id=owner)[0]

    def _seed_test_owner(self) -> int:
        conn = sqlite3.connect(self.context.database_path)
        try:
            conn.execute(
                "INSERT OR IGNORE INTO users (username, username_key, password_hash, "
                "library_folder, created_at) VALUES (?, ?, 'unused', ?, 0)",
                (TEST_OWNER_USERNAME, TEST_OWNER_USERNAME, TEST_OWNER_USERNAME),
            )
            conn.commit()
            return conn.execute(
                "SELECT id FROM users WHERE username_key = ?", (TEST_OWNER_USERNAME,)
            ).fetchone()[0]
        finally:
            conn.close()


def add_test_user(db: Database, username: str) -> int:
    """Create another user row (two-user tests) and return its id."""
    conn = sqlite3.connect(db.context.database_path)
    try:
        uid = conn.execute(
            "INSERT INTO users (username, username_key, password_hash, "
            "library_folder, created_at) VALUES (?, ?, 'unused', ?, 0)",
            (username, username.lower(), username.lower()),
        ).lastrowid
        conn.commit()
        assert uid is not None
        return uid
    finally:
        conn.close()


OWNER_METHODS: tuple[str, ...] = tuple(
    name for name, member in vars(OwnedTestDatabase).items() if hasattr(member, "__wrapped__")
)

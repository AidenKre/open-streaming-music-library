"""The HTTP answers of failures that are not "the database is busy".

- ``PATCH /tracks/{uuid}`` that writes the file, when the file write fails:
  500 ``master_write_failed`` with the reason; the catalog and the file stay.
- The same route for a track that a kept journal row blocks: the same answer,
  with "an earlier file operation on this track could not be finished".
- The history routes when the database fails for a reason that is not "busy":
  the error reaches the client (a plain 500); a busy database answers
  ``database_busy`` (tests/test_database_busy.py).
"""

import sqlite3
from typing import NoReturn

import httpx
import pytest

import app.services.track_editor as track_editor_mod
from app.database.database import Database
from app.database.track_writes import JournalRow
from app.models.track import Track
from app.services.metadata import TagWriteError
from tests.conftest import AppClient
from tests.rows import MARKER, library_track


@pytest.fixture
def track(app_client: AppClient) -> Track:
    library = app_client.app.state.admin_library
    folder = app_client.app.state.settings.music_library_dir / "admin"
    return library_track(
        library, folder / "Radiohead" / "Airbag.flac", title="Airbag", write=MARKER
    )


def _patch_title(client: AppClient, track: Track, title: str = "New") -> httpx.Response:
    return client.patch(
        f"/tracks/{track.uuid_id}",
        json={"title": title, "base_revision": track.revision, "write_mode": "db_and_master"},
    )


def _title_and_bytes(client: AppClient, track: Track) -> tuple[str | None, int, bytes]:
    current = client.app.state.admin_library.get_track_by_uuid(track.uuid_id)
    return current.metadata.title, current.revision, track.file_path.read_bytes()


def _not_written(track: Track, reason: str) -> dict[str, object]:
    return {
        "detail": {
            "error": "master_write_failed",
            "message": f'The file of "Airbag" could not be written: {reason}. Nothing was changed.',
            "retryable": True,
            "uuid_id": track.uuid_id,
        }
    }


def test_a_failed_file_write_answers_500_and_changes_nothing(
    app_client: AppClient, track: Track, monkeypatch: pytest.MonkeyPatch
) -> None:
    def refuse(*args: object, **kwargs: object) -> NoReturn:
        raise TagWriteError("the tag writer stopped")

    monkeypatch.setattr(track_editor_mod, "write_metadata_tags", refuse)
    before = _title_and_bytes(app_client, track)

    response = _patch_title(app_client, track)

    assert response.status_code == 500
    assert response.json() == _not_written(track, "the tag writer stopped")
    assert _title_and_bytes(app_client, track) == before


def test_an_edit_of_a_track_a_kept_journal_row_blocks_answers_500(
    app_client: AppClient, track: Track, monkeypatch: pytest.MonkeyPatch
) -> None:
    library = app_client.app.state.admin_library
    library.insert_journal_entries(
        [
            JournalRow(
                "relocate",
                track.uuid_id,
                str(track.file_path),
                str(track.file_path.with_name("Moved.flac")),
                str(track.file_path.with_name("Moved.tmp")),
            )
        ]
    )
    # Recovery cannot finish the row (as when its files cannot be proven).
    monkeypatch.setattr(track_editor_mod, "finish_track_journal_rows", lambda *a, **k: None)
    before = _title_and_bytes(app_client, track)

    response = _patch_title(app_client, track)

    assert response.status_code == 500
    assert response.json() == _not_written(
        track, "an earlier file operation on this track could not be finished"
    )
    assert _title_and_bytes(app_client, track) == before
    assert library.has_journal_entry_for_uuid(track.uuid_id)


def test_a_history_read_lets_a_database_fault_that_is_not_busy_reach_the_client(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    def fail(self: Database, *args: object, **kwargs: object) -> NoReturn:
        raise sqlite3.OperationalError("disk I/O error")

    monkeypatch.setattr(Database, "get_history_changes", fail)

    with pytest.raises(sqlite3.OperationalError, match="disk I/O error"):
        app_client.get("/history/changes")


def test_a_history_post_lets_a_database_fault_that_is_not_busy_reach_the_client(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    def fail(self: Database, *args: object, **kwargs: object) -> NoReturn:
        raise sqlite3.OperationalError("disk I/O error")

    monkeypatch.setattr(Database, "insert_history_events", fail)
    event = {
        "event_uuid": "7a1f0d2e-1b2c-4d3e-8f4a-5b6c7d8e9f01",
        "kind": "listen",
        "entity_type": "track",
        "entity_ref": "t",
        "occurred_at": 1,
        "seconds_played": 1.0,
        "track_length": 2.0,
    }

    with pytest.raises(sqlite3.OperationalError, match="disk I/O error"):
        app_client.post("/history", json={"events": [event]})

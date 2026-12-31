from itertools import count
from pathlib import Path
from typing import Any

import pytest

from app.database.tracks import EDITABLE_METADATA_COLUMNS
from app.models import (
    ChangeEntry,
    GetChangesResponse,
    Track,
    TrackMetaData,
)
from app.services.track_edit import TrackPatchRequest
from tests.conftest import AppClient
from tests.track_paths import PATH_COLUMNS, PATH_MARKS, path_values
from tests.track_removal import delete_track


@pytest.fixture
def client(app_client: AppClient) -> AppClient:
    return app_client


_PATH_NUMBERS = count()  # one path per track, across calls


# Tests assume that each track has a unique artist and album
def add_tracks_to_client(
    client: AppClient,
    amount_to_add: int = 1,
    artist: str | None = None,
    album: str | None = None,
) -> list[Track]:
    tracks = []
    for i in range(amount_to_add):
        metadata = TrackMetaData(
            title=f"song_{i}",
            album=f"album_{i}",
            artist=f"artist_{i}",
            track_number=i,
            duration=1.0,
        )
        if artist:
            metadata.artist = artist

        if album:
            metadata.album = album

        track = Track(file_path=Path(f"path_{next(_PATH_NUMBERS)}"), metadata=metadata)

        tracks.append(track)

    for track in tracks:
        assert client.app.state.admin_library.add_track(track)

    return tracks


class TestGetSingleTrack:
    def test_returns_current_track_state(self, client: AppClient) -> None:
        tracks = add_tracks_to_client(client=client, amount_to_add=1)
        uuid = tracks[0].uuid_id

        r = client.get(f"/tracks/{uuid}")
        assert r.status_code == 200, r.text
        body = r.json()
        assert body["uuid_id"] == uuid
        assert isinstance(body["revision"], int)
        assert body["metadata"]["title"] == "song_0"

    def test_missing_track_404s(self, client: AppClient) -> None:
        r = client.get("/tracks/does-not-exist")
        assert r.status_code == 404, r.text


def _drain_changes(client: AppClient, limit: int = 500) -> list[dict[str, Any]]:
    """Page through /changes from 0 and return all change entries in order."""
    after = 0
    collected: list[dict[str, Any]] = []
    while True:
        r = client.get("/changes", params={"after_revision": after, "limit": limit})
        assert r.status_code == 200, r.text
        body = GetChangesResponse.model_validate(r.json())
        collected.extend(c.model_dump() for c in body.changes)
        if body.nextCursor is None:
            break
        after = body.nextCursor
    return collected


class TestGetChanges:
    def test_change_entry__validates_track_payload_shape(self, client: AppClient) -> None:
        with pytest.raises(ValueError, match="upsert"):
            ChangeEntry(type="upsert", revision=1, uuid_id="missing-track")

        add_tracks_to_client(client=client, amount_to_add=1)
        body = GetChangesResponse.model_validate(client.get("/changes").json())
        track = body.changes[0].track
        assert track is not None

        with pytest.raises(ValueError, match="delete"):
            ChangeEntry(
                type="delete",
                revision=2,
                uuid_id=body.changes[0].uuid_id,
                track=track,
            )

    def test_changes__from_zero__returns_all_upserts_in_order(self, client: AppClient) -> None:
        add_tracks_to_client(client=client, amount_to_add=3)

        r = client.get("/changes")
        assert r.status_code == 200, r.text
        body = GetChangesResponse.model_validate(r.json())

        assert [c.type for c in body.changes] == ["upsert"] * 3
        revisions = [c.revision for c in body.changes]
        assert revisions == sorted(revisions)
        assert body.latestRevision == revisions[-1]
        assert body.nextCursor is None  # short page → caught up
        # Upserts carry full track payloads.
        assert all(c.track is not None for c in body.changes)

    def test_changes__after_revision__excludes_already_seen(self, client: AppClient) -> None:
        add_tracks_to_client(client=client, amount_to_add=3)
        first = GetChangesResponse.model_validate(client.get("/changes").json())
        seen_through = first.changes[1].revision

        r = client.get("/changes", params={"after_revision": seen_through})
        body = GetChangesResponse.model_validate(r.json())
        assert all(c.revision > seen_through for c in body.changes)
        assert len(body.changes) == 1

    def test_changes__interleaves_upserts_and_deletes_by_revision(self, client: AppClient) -> None:
        tracks = add_tracks_to_client(client=client, amount_to_add=2)
        # Delete the first track so its tombstone gets the newest revision.
        assert delete_track(client.app.state.admin_library, uuid_id=tracks[0].uuid_id)

        entries = _drain_changes(client)
        # Strictly increasing revisions across the whole interleaved stream.
        revs = [e["revision"] for e in entries]
        assert revs == sorted(revs)
        # The delete is last (newest revision) and names the removed uuid.
        assert entries[-1]["type"] == "delete"
        assert entries[-1]["uuid_id"] == tracks[0].uuid_id
        assert entries[-1]["track"] is None

    def test_changes__delete_on_later_page__is_not_missed(self, client: AppClient) -> None:
        # With limit=1 the delete lands on a later page and must still surface.
        tracks = add_tracks_to_client(client=client, amount_to_add=3)
        assert delete_track(client.app.state.admin_library, uuid_id=tracks[0].uuid_id)

        entries = _drain_changes(client, limit=1)
        delete_entries = [e for e in entries if e["type"] == "delete"]
        assert len(delete_entries) == 1
        assert delete_entries[0]["uuid_id"] == tracks[0].uuid_id
        # It genuinely paginated past the first page.
        assert delete_entries[0]["revision"] > entries[0]["revision"]

    def test_changes__pagination_cursor_resumes(self, client: AppClient) -> None:
        tracks = add_tracks_to_client(client=client, amount_to_add=5)

        entries = _drain_changes(client, limit=2)
        assert [e["uuid_id"] for e in entries if e["type"] == "upsert"]
        # Every added track appears exactly once across the paged stream.
        upserted = sorted(e["uuid_id"] for e in entries if e["type"] == "upsert")
        assert upserted == sorted(t.uuid_id for t in tracks)

    def test_changes__upsert_unhydratable_on_full_page__still_paginates(
        self, client: AppClient
    ) -> None:
        # An upsert whose metadata can't hydrate (simulating a track
        # concurrently hard-deleted between the stream query and the hydration
        # JOIN) is dropped from `changes`, shrinking the page below the limit.
        # nextCursor must still be derived from the raw stream so pagination
        # does not falsely report "caught up" and strand newer rows.
        tracks = add_tracks_to_client(client=client, amount_to_add=2)

        # Insert a bare `tracks` row (revision 3, no trackmetadata) so the
        # change stream lists it as an upsert but the hydration JOIN misses it.
        # Advance the counter past it so the next real add gets revision 4.
        db = client.app.state.database
        with db._connection(commit=True) as conn:
            conn.execute(
                f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, created_at, "
                "last_updated, revision, change_revision, owner_id) VALUES "
                f"('orphan', {PATH_MARKS}, 0, 0, 3, 3, ?)",
                (*path_values("/o"), client.app.state.admin_user_id),
            )
            conn.execute("UPDATE revision_counter SET value = 3 WHERE id = 0")

        # A full raw page (limit == 3) that yields only 2 hydrated entries.
        r = client.get("/changes", params={"after_revision": 0, "limit": 3})
        body = GetChangesResponse.model_validate(r.json())
        assert len(body.changes) == 2
        assert {c.uuid_id for c in body.changes} == {t.uuid_id for t in tracks}
        assert body.nextCursor == 3

        # A later real change is reachable by resuming from the cursor.
        newer = add_tracks_to_client(client=client, amount_to_add=1)[0]
        r = client.get("/changes", params={"after_revision": body.nextCursor})
        body = GetChangesResponse.model_validate(r.json())
        assert [c.uuid_id for c in body.changes] == [newer.uuid_id]

    def test_changes__unhydratable_final_page_still_advances_cursor(
        self, client: AppClient
    ) -> None:
        # Same raw-row drop as above, but on a final short page. Even when no
        # newer rows remain, the client still needs a cursor so it can advance
        # past the consumed raw revision instead of requesting it forever.
        tracks = add_tracks_to_client(client=client, amount_to_add=1)

        db = client.app.state.database
        with db._connection(commit=True) as conn:
            conn.execute(
                f"INSERT INTO tracks (uuid_id, {PATH_COLUMNS}, created_at, "
                "last_updated, revision, change_revision, owner_id) VALUES ('final-orphan', "
                f"{PATH_MARKS}, 0, 0, 2, 2, ?)",
                (*path_values("/o"), client.app.state.admin_user_id),
            )
            conn.execute("UPDATE revision_counter SET value = 2 WHERE id = 0")

        r = client.get("/changes", params={"after_revision": 0, "limit": 500})
        body = GetChangesResponse.model_validate(r.json())
        assert [c.uuid_id for c in body.changes] == [tracks[0].uuid_id]
        assert body.nextCursor == 2

        r = client.get("/changes", params={"after_revision": body.nextCursor})
        body = GetChangesResponse.model_validate(r.json())
        assert body.changes == []
        assert body.nextCursor is None
        assert body.latestRevision == 2

    def test_changes__db_error__returns_500(self, client: AppClient) -> None:
        # A DB failure must surface as a 5xx, not a silent empty page that the
        # client would read as "caught up" and stop syncing on.
        db = client.app.state.database
        with db._connection(commit=True) as conn:
            # latestRevision is per owner (MAX over the owner's rows), so
            # break a table the change stream itself reads.
            conn.execute("DROP TABLE track_tombstones")

        r = client.get("/changes")
        assert r.status_code == 500

    def test_changes__caught_up__returns_empty(self, client: AppClient) -> None:
        add_tracks_to_client(client=client, amount_to_add=2)
        latest = GetChangesResponse.model_validate(client.get("/changes").json()).latestRevision

        r = client.get("/changes", params={"after_revision": latest})
        body = GetChangesResponse.model_validate(r.json())
        assert body.changes == []
        assert body.nextCursor is None
        assert body.latestRevision == latest

    def test_changes__invalid_after_revision__fails_validation(self, client: AppClient) -> None:
        r = client.get("/changes", params={"after_revision": -1})
        assert r.status_code == 422, r.text

    def test_changes__invalid_limit__fails_validation(self, client: AppClient) -> None:
        for limit in (0, -1, 1001):
            r = client.get("/changes", params={"limit": limit})
            assert r.status_code == 422, r.text

    def test_changes__exactly_full_final_page_returns_empty_followup(
        self, client: AppClient
    ) -> None:
        add_tracks_to_client(client=client, amount_to_add=2)

        r = client.get("/changes", params={"after_revision": 0, "limit": 2})
        assert r.status_code == 200, r.text
        body = GetChangesResponse.model_validate(r.json())

        assert len(body.changes) == 2
        assert body.nextCursor == body.changes[-1].revision

        r = client.get("/changes", params={"after_revision": body.nextCursor, "limit": 2})
        assert r.status_code == 200, r.text
        followup = GetChangesResponse.model_validate(r.json())

        assert followup.changes == []
        assert followup.nextCursor is None
        assert followup.latestRevision == body.latestRevision


class TestGetTracksStream:
    def test_tracks_stream__invalid_uuid__fails(self, client: AppClient) -> None:
        add_tracks_to_client(client=client, amount_to_add=5)

        r = client.get("/tracks/fake_uuid/stream")
        assert r.status_code == 404, r.text

    def test_tracks_stream__valid_uuid__streams(self, client: AppClient, tmp_path: Path) -> None:
        metadata = TrackMetaData(duration=1.0)

        track_path = tmp_path / "track.mp3"
        track = Track(file_path=track_path, metadata=metadata)
        data = b"track" * 1000
        track_path.touch()
        track_path.write_bytes(data)

        track_added = client.app.state.admin_library.add_track(track=track)
        assert track_added

        track_uuid = track.uuid_id
        with client.stream("GET", f"/tracks/{track_uuid}/stream") as resp:
            assert resp.status_code == 200
            assert resp.headers.get("accept-ranges") == "bytes"
            assert int(resp.headers["content-length"]) == len(data)
            body = b"".join(resp.iter_bytes())

        assert body == data

        headers = {"Range": "bytes=10-19"}
        with client.stream("GET", f"/tracks/{track_uuid}/stream", headers=headers) as resp:
            assert resp.status_code == 206
            assert resp.headers["content-range"].startswith("bytes 10-19/")
            assert int(resp.headers["content-length"]) == 10
            body = b"".join(resp.iter_bytes())

        assert body == data[10:20]


class TestAppInfo:
    # The convert action is advertised when start-up's encoder
    # probe (the test default set) finds an encoder.
    def test_app_info__advertises_track_edit_fields(self, client: AppClient) -> None:
        r = client.get("/app/info")
        assert r.status_code == 200, r.text
        body = r.json()

        track = body["entities"]["track"]
        keys = [f["key"] for f in track["fields"]]
        assert keys == EDITABLE_METADATA_COLUMNS
        accepted = set(TrackPatchRequest.model_fields) - {"base_revision", "write_mode"}
        assert accepted == set(keys)
        assert track["actions"] == ["convert"]  # master-type conversion
        assert all(f["editable"] for f in track["fields"])


class TestPatchTrack:
    def _add_one(self, client: AppClient, **meta: str | None) -> Track:
        return add_tracks_to_client(client=client, amount_to_add=1, **meta)[0]

    def test_patch__db_only_edit__200_bumps_revision_and_shows_in_changes(
        self, client: AppClient
    ) -> None:
        track = self._add_one(client)

        r = client.patch(
            f"/tracks/{track.uuid_id}",
            json={"base_revision": track.revision, "title": "Renamed"},
        )
        assert r.status_code == 200, r.text
        body = r.json()
        assert body["uuid_id"] == track.uuid_id
        assert body["revision"] > track.revision

        changes = GetChangesResponse.model_validate(client.get("/changes").json())
        edited = next(c for c in changes.changes if c.uuid_id == track.uuid_id)
        assert edited.track is not None
        assert edited.track.metadata.title == "Renamed"
        assert edited.track.revision == body["revision"]

    def test_patch__stale_base_revision__409(self, client: AppClient) -> None:
        track = self._add_one(client)
        r = client.patch(
            f"/tracks/{track.uuid_id}",
            json={"base_revision": track.revision + 999, "title": "X"},
        )
        assert r.status_code == 409, r.text

    def test_patch__missing_uuid__404(self, client: AppClient) -> None:
        r = client.patch(
            "/tracks/does-not-exist",
            json={"base_revision": 1, "title": "X"},
        )
        assert r.status_code == 404, r.text

    def test_patch__non_allowlisted_field__422(self, client: AppClient) -> None:
        track = self._add_one(client)
        # `codec` is audio-derived — not in the edit allowlist.
        r = client.patch(
            f"/tracks/{track.uuid_id}",
            json={"base_revision": track.revision, "codec": "mp3"},
        )
        assert r.status_code == 422, r.text

    def test_patch__missing_base_revision__422(self, client: AppClient) -> None:
        track = self._add_one(client)
        r = client.patch(f"/tracks/{track.uuid_id}", json={"title": "X"})
        assert r.status_code == 422, r.text

    def test_patch__null_base_revision__409_conflict_not_422(self, client: AppClient) -> None:
        # A NULL client-side revision means "unknown base" and must force the
        # conflict-prompt path (do NOT treat NULL as 0). The client really
        # sends null — e.g. resolveKeepMine rebasing onto an unparseable 409
        # body. A 422 would be fatal client-side: the outbox treats 422 as a
        # permanent rejection and silently reverts + discards the user's edit,
        # so null must get the 409 conflict shape instead.
        track = self._add_one(client)
        r = client.patch(
            f"/tracks/{track.uuid_id}",
            json={"base_revision": None, "title": "Renamed"},
        )
        assert r.status_code == 409, r.text
        body = r.json()
        assert body["detail"]["error"] == "revision_conflict"
        assert body["detail"]["current_revision"] == track.revision

    def test_patch__blanks_whole_track__422(self, client: AppClient) -> None:
        track = self._add_one(client)
        r = client.patch(
            f"/tracks/{track.uuid_id}",
            json={
                "base_revision": track.revision,
                "title": "",
                "artist": "",
                "album": "",
            },
        )
        assert r.status_code == 422, r.text

    def test_patch__db_and_master__missing_master_degrades_to_db_only(
        self, client: AppClient
    ) -> None:
        # The test track's file_path is a placeholder that doesn't exist on
        # disk, so db_and_master degrades to DB-only: the edit applies but the
        # response reports the master was not written.
        (client.app.state.settings.music_library_dir / "admin").mkdir(parents=True)
        track = self._add_one(client)
        r = client.patch(
            f"/tracks/{track.uuid_id}",
            json={
                "base_revision": track.revision,
                "write_mode": "db_and_master",
                "title": "X",
            },
        )
        assert r.status_code == 200, r.text
        body = r.json()
        assert body["master_written"] is False
        assert body["revision"] > track.revision

    def test_patch__committed_edit_whose_master_swap_fails__200_then_old_conflict(
        self, client: AppClient, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        # The edit commits, then swapping the new master in fails.
        # The edit is saved, so the answer is 200 with the new revision and the
        # master not written; a resend with the same base revision gets the
        # unchanged revision_conflict body.
        import os

        from app.services.metadata import write_metadata_tags
        from tests.tool_call_capture import bound_to
        from tests.tool_stand_ins import copying_tags

        monkeypatch.setattr(
            "app.services.track_editor.write_metadata_tags",
            bound_to(write_metadata_tags)(copying_tags),
        )
        library = client.app.state.admin_library
        audio = client.app.state.settings.music_library_dir / "admin" / "Art" / "song.m4a"
        audio.parent.mkdir(parents=True, exist_ok=True)
        audio.write_bytes(b"old master")
        track = Track(
            file_path=audio,
            metadata=TrackMetaData(codec="aac", duration=1.0, title="Old", artist="Art"),
        )
        assert library.add_track(track)

        real_replace = os.replace
        refused = []

        def replace_fails_once(
            src: str | os.PathLike[str],
            dst: str | os.PathLike[str],
            *a: int | None,
            **k: int | None,
        ) -> None:
            if Path(dst) == audio and not refused:
                refused.append(dst)
                raise PermissionError("swap refused")
            return real_replace(src, dst, *a, **k)

        monkeypatch.setattr(os, "replace", replace_fails_once)
        body = {
            "base_revision": track.revision,
            "write_mode": "db_and_master",
            "title": "New",
        }

        r = client.patch(f"/tracks/{track.uuid_id}", json=body)
        assert refused
        assert r.status_code == 200, r.text

        current = client.get(f"/tracks/{track.uuid_id}").json()
        assert current["metadata"]["title"] == "New"
        assert current["revision"] > track.revision

        retry = client.patch(f"/tracks/{track.uuid_id}", json=body)
        assert retry.status_code == 409, retry.text
        assert retry.json()["detail"] == {
            "error": "revision_conflict",
            "current_revision": current["revision"],
        }

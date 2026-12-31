"""An upload while a deletion of the same song is accepted and not yet done.

The track goes once the deletion runs, so the uploaded file may be the only copy
left: a track that an accepted deletion still names is no duplicate of it.
"""

import json
import sqlite3
import uuid
from collections.abc import Callable
from contextlib import closing
from pathlib import Path

import pytest

from app.database.library_tracks import LibraryTracks
from app.library import Library, library_root
from app.models.uploads import ResolveDuplicateRequest
from app.services import uploads
from app.services.audio_identity import KIND_PCM, AudioIdentity, ExactAudioHash, FingerprintIdentity
from app.services.duplicate_detection import (
    TrackRef,
    find_duplicates,
    find_matches,
    fingerprint_matches,
)
from app.services.upload_errors import UploadError
from tests.database_fixtures import OwnedTestDatabase
from tests.deletion_world import NOW, accept_deletion_of, end_next_item
from tests.fingerprint_fixtures import ALGO, BASE, EXPLICIT, fp_track
from tests.identity_worker_fixtures import add_track, set_identity
from tests.rows import must
from tests.sqlite_helpers import count_steps, sql_exec
from tests.test_fast_upload_decision import fast_item
from tests.test_query_plans import _seed_deletion_jobs
from tests.upload_commit_fixtures import accept, journal, make_commit_worker, ready_item
from tests.upload_publish_fixtures import import_item, library_copy, make_publisher, track_row
from tests.upload_test_fixtures import music as music
from tests.upload_validation_fixtures import item_row, make_worker, stage_item

DIGEST = "ab" * 32
UPLOADED = AudioIdentity(
    exact=ExactAudioHash(KIND_PCM, DIGEST, 44100, 2, 16),
    tool_versions=None,
    computed_at=1,
    fingerprint=FingerprintIdentity("current", "fpcalc", ALGO, 200.0, tuple(BASE)),
)


def _upload(db: OwnedTestDatabase, music: Path) -> tuple[str, str | None]:
    """Upload the song without a review: the item's last state, and its track."""
    staged = fast_item(db, music / ".uploads", content=b"audio-A")
    make_worker(db, music / ".uploads").process_one()
    make_commit_worker(db, music, after_prepared=make_publisher(db, music)).process_one()
    row = item_row(db, staged)
    return row["state"], row["result_track_uuid"]


def test_a_song_uploaded_again_is_imported_only_while_its_deletion_waits(
    db: OwnedTestDatabase, music: Path
) -> None:
    old = library_copy(db, music)
    assert _upload(db, music) == ("duplicate", old)

    accept_deletion_of(db, old)
    state, new = _upload(db, music)

    assert state == "imported"
    assert new is not None and new != old
    assert track_row(db, new) is not None
    # The new track is there to stay, so the third file is a copy of that one.
    assert _upload(db, music) == ("duplicate", new)


def test_a_match_by_hash_or_by_sound_leaves_out_a_song_that_waits_for_deletion(
    db: OwnedTestDatabase,
) -> None:
    same_file = fp_track(db, "same file", None, state="unavailable", digest=DIGEST)
    sounds_alike = fp_track(db, "sounds alike")
    path = str(db.context.database_path)
    printed = UPLOADED.fingerprint
    assert isinstance(printed, FingerprintIdentity)

    def by_an_upload() -> tuple[set[object], set[object]]:
        """In the server's process, and by sound in the helper's."""
        with closing(sqlite3.connect(path)) as conn:
            here = find_duplicates(conn, UPLOADED, owner_id=db.owner_id, params=EXPLICIT).matches
        there = fingerprint_matches(path, db.owner_id, printed, EXPLICIT, frozenset(), None)
        return {m.subject for m in here}, {m.subject for m in there}

    def by_the_library() -> tuple[set[object], set[object]]:
        """The pairs of tracks that the server lists as possible duplicates."""
        here = db.find_duplicates_for_track(str(uuid.uuid4()), UPLOADED, owner_id=db.owner_id)
        there = fingerprint_matches(
            path, db.owner_id, printed, EXPLICIT, frozenset(), None, include_waiting=False
        )
        return {m.subject for m in here}, {m.subject for m in there}

    exact, alike = TrackRef(same_file), TrackRef(sounds_alike)
    assert by_an_upload() == ({exact, alike}, {alike})

    accept_deletion_of(db, same_file)
    assert by_an_upload() == ({alike}, {alike})

    accept_deletion_of(db, sounds_alike, now=NOW + 1)  # the worker takes the older one first
    assert by_an_upload() == (set(), set())
    # A pair is looked for once, and both deletions may still end without deleting.
    assert by_the_library() == ({exact, alike}, {alike})

    end_next_item(db, "conflict")
    assert by_an_upload() == ({exact}, set())


def test_a_song_that_waits_for_deletion_leaves_nothing_to_compare(db: OwnedTestDatabase) -> None:
    waiting = fp_track(db, "waiting", None, state="unavailable")
    set_identity(db, waiting, exact_state="pending", exact_kind=None, exact_digest=None)
    accept_deletion_of(db, waiting)

    def report() -> tuple[int | None, int | None, bool]:
        with closing(sqlite3.connect(db.context.database_path)) as conn:
            found = find_duplicates(conn, UPLOADED, owner_id=db.owner_id, params=EXPLICIT)
        return (
            found.exact.library_pending,
            found.fingerprint.library_pending,
            found.no_duplicates_found(layers=("exact", "fingerprint")),
        )

    assert report() == (0, 0, True)
    end_next_item(db, "busy")
    assert report() == (1, 1, False)


def test_a_server_made_commit_is_not_skipped_for_a_track_that_waits_for_deletion(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    commit = accept(db, ready_item(db, music / ".uploads"))
    sql_exec(db, "UPDATE upload_commit_journal SET decided_by = 'server'")
    copy = add_track(db, "/m/copy.flac")

    def found_then_deleted(**_: object) -> list[str]:
        """The commit's match is found, and its deletion accepted before that is recorded."""
        tags = json.loads(journal(db, commit)["final_metadata"])
        sql_exec(
            db,
            "UPDATE trackmetadata SET title = ?, artist = ?, album = ? WHERE uuid_id = ?",
            (tags.get("title"), tags.get("artist"), tags.get("album"), copy),
        )
        accept_deletion_of(db, copy)
        return [copy]

    monkeypatch.setattr(db, "upload_commit_preflight", found_then_deleted)
    make_commit_worker(db, music, after_prepared=make_publisher(db, music)).process_one()

    assert item_row(db, commit)["state"] == "duplicate_conflict"


def _remembered_file(db: OwnedTestDatabase, music: Path, track: str) -> tuple[str, int]:
    file = ("a" * 64, 10)
    sql_exec(
        db,
        "INSERT INTO uploaded_files (owner_id, sha256, byte_length, track_uuid, recorded_at)"
        " VALUES (?, ?, ?, ?, 1)",
        (db.owner_id, *file, track),
    )
    return file


def _imported_item(db: OwnedTestDatabase, music: Path, track: str) -> tuple[str, int]:
    row = item_row(db, import_item(db, music, track))
    return row["expected_sha256"], row["expected_bytes"]


@pytest.mark.parametrize("known_by", [_remembered_file, _imported_item])
def test_a_file_is_not_known_by_a_track_that_waits_for_deletion(
    db: OwnedTestDatabase,
    music: Path,
    known_by: Callable[[OwnedTestDatabase, Path, str], tuple[str, int]],
) -> None:
    track = library_copy(db, music)
    file = known_by(db, music, track)

    def answers() -> list[tuple[str, str]]:
        known = db.known_uploaded_files([file], owner_id=db.owner_id)
        return [(k["status"], k["track_uuid"]) for k in known]

    assert answers() == [("in_library", track)]
    accept_deletion_of(db, track)
    assert answers() == []
    end_next_item(db, "conflict")
    assert answers() == [("in_library", track)]


def test_a_review_offers_and_accepts_no_track_that_waits_for_deletion(
    db: OwnedTestDatabase, music: Path
) -> None:
    root = library_root(music, db.get_user(db.owner_id))
    root.mkdir(parents=True, exist_ok=True)
    library = Library(db, db.owner_id, root)
    track = library_copy(db, music)
    staged = stage_item(db, music / ".uploads", content=b"audio-A")
    make_worker(db, music / ".uploads").process_one()

    def offered() -> list[tuple[str | None, bool]]:
        check = must(uploads.item_out(item_row(db, staged), library).duplicate_check)
        return [(m.track_uuid, m.available) for m in check.matches]

    assert offered() == [(track, True)]
    accept_deletion_of(db, track)
    assert offered() == [(track, False)]

    request = ResolveDuplicateRequest(
        operation_uuid=uuid.uuid4(),
        expected_review_version=item_row(db, staged)["review_version"],
        existing_track_uuid=uuid.UUID(track),
    )
    with pytest.raises(UploadError) as refused:
        uploads.resolve_duplicate(
            library, request, staged["item_uuid"], now=10, uploads_root=music / ".uploads"
        )
    assert refused.value.code == "upload_duplicate_match_unavailable"
    assert item_row(db, staged)["state"] == "review_ready"


def test_what_an_upload_reads_does_not_grow_with_the_deletions_that_ended(
    db: OwnedTestDatabase, music: Path
) -> None:
    track = library_copy(db, music)
    fp_track(db, "same file", digest=DIGEST)
    file = _remembered_file(db, music, track)
    accept_deletion_of(db, track)

    def reads() -> tuple[object, ...]:
        with db._connection() as conn:
            matches = find_matches(
                conn,
                UPLOADED,
                owner_id=db.owner_id,
                params=EXPLICIT,
                tracks=LibraryTracks.STAYING,
            )
        known = db.known_uploaded_files([file], owner_id=db.owner_id)
        page = db.upload_page_tracks([track], owner_id=db.owner_id)
        stays = db.tracks_stay([track], owner_id=db.owner_id)
        return len(matches), known, page[track]["pending_deletion"], stays

    few_steps, few = count_steps(reads)
    ended = [(f"gone-{n}", n, "deleted") for n in range(20)]
    _seed_deletion_jobs(db, db.owner_id, [(f"op-{n:03d}", 5, ended) for n in range(100)])
    sql_exec(db, "UPDATE deletion_jobs SET status = 'completed' WHERE created_at = 5")
    many_steps, many = count_steps(reads)

    assert few == many == (1, [], True, False)
    # 2,000 ended items: a walk of them would cost hundreds of steps more.
    assert many_steps <= few_steps + 20, (few_steps, many_steps)

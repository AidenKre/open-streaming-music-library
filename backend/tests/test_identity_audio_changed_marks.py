"""Once a track's audio has changed, its old exact digest must not keep
matching as "exact".

The finder matches ``pending`` rows that still carry a digest: a library copy
whose new file has not been re-verified yet, where the audio did not change (its
tags were written, or a lost file was put back). After a conversion, and when
the file changed for an unknown reason, the audio itself changed or may have
changed, so the old digest describes audio the file no longer holds.

The questions are the ones a person's action asks: does an upload of the
original audio still meet the changed track as an exact copy (the upload
duplicate check), does the finder still call them exact matches, and does
Possible duplicates still list the pair as exact?
"""

from collections.abc import Callable
from pathlib import Path
from uuid import UUID

import pytest

from app.database.batch_edits import PreparedCopy
from app.database.database import Database
from app.database.track_writes import AudioColumns, ConversionResult, ConversionUndo
from app.database.tracks import SIZE_UNCHANGED
from app.models.batch_edit import BatchEditTrack, TrackBatchEditRequest
from app.models.track_meta_data import TrackMetaData
from app.services.audio_identity import AudioIdentity, ExactAudioHash
from app.services.duplicate_detection import TrackRef, find_duplicates
from app.services.journal_recovery import mark_identity_stale
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import DIGEST_A, add_track, identity, set_identity, sql
from tests.rows import must, running_conversion_job

ORIGINAL = ExactAudioHash("pcm_sha256", DIGEST_A, 44100, 2, 16)
CURRENT = {
    "exact_state": "current",
    "exact_kind": "pcm_sha256",
    "exact_digest": DIGEST_A,
    "sample_rate_hz": 44100,
    "channels": 2,
    "bits_per_sample": 16,
    "match_state": "current",
}


def _twins(db: OwnedTestDatabase, music: Path) -> list[str]:
    """Two tracks holding the same audio, matched: an open exact pair."""
    uuids = []
    for name in ("original", "copy"):
        path = music / f"{name}.flac"
        path.write_bytes(b"audio")
        uuids.append(add_track(db, path, identity=dict(CURRENT)))
    _pair_up(db, *uuids, kind="exact")
    return uuids


def _pair_up(db: OwnedTestDatabase, one: str, other: str, *, kind: str) -> None:
    a, b = sorted((one, other))
    sql(
        db,
        "INSERT INTO track_duplicate_candidates (owner_id, uuid_a, uuid_b, kind, band_rank,"
        " sort_score, matcher_version, detected_at) VALUES (?, ?, ?, ?, 0, 1.0, 'm1', 0)",
        (db.owner_id, a, b, kind),
    )


def _exact_matches_of_the_original(
    db: OwnedTestDatabase, *, exclude: frozenset[str] = frozenset()
) -> tuple[list[str], list[str]]:
    """The finder's exact matches for the original audio, and the uuids the
    upload duplicate check would refuse an upload of that audio against."""
    original = AudioIdentity(exact=ORIGINAL, tool_versions=None, computed_at=0)
    with db._connection() as conn:
        report = find_duplicates(conn, original, owner_id=db.owner_id, exclude=exclude)
        _, refused = Database._exact_library_matches_in(
            conn,
            owner_id=db.owner_id,
            item_uuid="item-1",
            identity=original,
            acknowledged={},
            exclude=exclude,
        )
    finder = [
        m.subject.uuid_id
        for m in report.matches
        if isinstance(m.subject, TrackRef) and m.kind == "exact"
    ]
    return finder, refused


def _open_exact_pairs(db: OwnedTestDatabase) -> list[dict]:
    return sql(
        db,
        "SELECT uuid_a, uuid_b FROM track_duplicate_candidates"
        " WHERE kind = 'exact' AND status = 'open'",
    )


def _settle(db: OwnedTestDatabase, uuid_id: str) -> int | None:
    """The settle check found the file changed after import (settle_check.make_settle_refresh)."""
    return db.refresh_track_audio_properties(
        uuid_id,
        AudioColumns("flac", None, 44100, 2),
        owner_id=db.owner_id,
        file_size=None,
    )


def _conversion_recovered(db: OwnedTestDatabase, uuid_id: str) -> bool:
    """Journal recovery after an in-place conversion (journal_recovery.mark_identity_stale)."""
    return db.mark_audio_identity_stale(uuid_id, audio_unchanged=False, owner_id=db.owner_id)


AUDIO_CHANGED = {"settle": _settle, "conversion": _conversion_recovered}


def _write_tags(db: OwnedTestDatabase, uuid_id: str) -> None:
    [row] = sql(db, "SELECT revision FROM tracks WHERE uuid_id = ?", (uuid_id,))
    db.apply_track_metadata_edit(
        uuid_id, {"title": "New"}, row["revision"], file_size=7, master_rewritten=True
    )


def _write_tags_of_a_batch(db: OwnedTestDatabase, uuid_id: str) -> None:
    """A batch of the one track, whose copy with the new tags is at its new path."""
    [row] = sql(db, "SELECT revision FROM tracks WHERE uuid_id = ?", (uuid_id,))
    named = db.apply_track_metadata_edit(
        uuid_id, {"artist": "Artist"}, row["revision"], file_size=SIZE_UNCHANGED
    )
    request = TrackBatchEditRequest(
        batch_id=UUID(int=1),
        artist_id=must(db.get_track_by_uuid(uuid_id)).metadata.artist_id,
        tracks=[BatchEditTrack(uuid_id=UUID(uuid_id), base_revision=named.revision)],
        genre="Rock",
    )
    copies = {uuid_id: PreparedCopy("/moved.flac", file_size=7, staged=None)}
    db.apply_batch_metadata_edit(request, owner_id=db.owner_id, now=1, copies=copies)


def _recover(db: OwnedTestDatabase, uuid_id: str, intent: str) -> None:
    mark_identity_stale(db, {"intent": intent, "uuid_id": uuid_id, "owner_id": db.owner_id}, None)


def _put_back(db: OwnedTestDatabase, uuid_id: str) -> None:
    columns = AudioColumns.of(TrackMetaData(codec="flac", sample_rate_hz=44100, channels=2))
    assert db.refresh_same_audio_file(uuid_id, columns, owner_id=db.owner_id, file_size=7)


def _convert_in_place(db: OwnedTestDatabase, uuid_id: str) -> tuple[int, int]:
    """The job and the journal row of a conversion whose swap is still to come."""
    job_id = running_conversion_job(db, uuid_id)
    result = ConversionResult(
        AudioColumns("alac", None, 48000, 2),
        inplace_journal=("/a.m4a", "/a.staged"),
        identity=AudioIdentity(ExactAudioHash("pcm_sha256", "f" * 64, 48000, 2, 24), "t", 1),
    )
    _, journal_id = db.complete_conversion_job(
        job_id, uuid_id, result=result, owner_id=db.owner_id, file_size=7
    )
    return job_id, must(journal_id)


def _convert_and_take_it_back(db: OwnedTestDatabase, uuid_id: str) -> None:
    job_id, journal_id = _convert_in_place(db, uuid_id)
    undo = ConversionUndo(journal_id, "refused", AudioColumns("flac", None, 44100, 2))
    assert db.undo_inplace_conversion(job_id, uuid_id, undo=undo, owner_id=db.owner_id, file_size=5)


WAYS_A_FILE_CHANGES: dict[str, Callable[[OwnedTestDatabase, str], object]] = {
    "tags written": _write_tags,
    "tags written in a batch": _write_tags_of_a_batch,
    "tags written, recovered": lambda db, uuid_id: _recover(db, uuid_id, "inplace"),
    "moved, recovered": lambda db, uuid_id: _recover(db, uuid_id, "relocate"),
    "put back": _put_back,
    "changed by somebody": _settle,
    "converted": _convert_in_place,
    "converted, recovered": lambda db, uuid_id: _recover(db, uuid_id, "convert"),
    "conversion taken back": _convert_and_take_it_back,
}


def _known_of_the_audio(db: OwnedTestDatabase, uuid_id: str) -> tuple:
    """(digest, state of the fingerprint, bit depth, kinds of the open pairs)"""
    row = must(identity(db, uuid_id))
    [track] = sql(db, "SELECT bits_per_sample FROM tracks WHERE uuid_id = ?", (uuid_id,))
    pairs = sql(
        db,
        "SELECT kind FROM track_duplicate_candidates"
        " WHERE status = 'open' AND ? IN (uuid_a, uuid_b) ORDER BY kind",
        (uuid_id,),
    )
    kinds = [pair["kind"] for pair in pairs]
    return row["exact_digest"], row["fp_state"], track["bits_per_sample"], kinds


def test_what_is_known_of_the_audio_goes_only_where_the_audio_may_have_changed(
    db: OwnedTestDatabase, music: Path
) -> None:
    known = {}
    for way, change in WAYS_A_FILE_CHANGES.items():
        folder = music / way
        folder.mkdir()
        _, changed = _twins(db, folder)
        alike = add_track(db, folder / "alike.flac", identity=dict(CURRENT))
        _pair_up(db, changed, alike, kind="fingerprint")
        set_identity(db, changed, fp_state="current")
        sql(db, "UPDATE tracks SET bits_per_sample = 16 WHERE uuid_id = ?", (changed,))

        change(db, changed)
        known[way] = _known_of_the_audio(db, changed)

    kept = (DIGEST_A, "current", 16, ["exact", "fingerprint"])
    gone = (None, "pending", None, ["fingerprint"])
    assert known == {
        "tags written": kept,
        "tags written in a batch": kept,
        "tags written, recovered": kept,
        "moved, recovered": kept,
        "put back": kept,
        "changed by somebody": gone,
        "converted": gone,
        "converted, recovered": gone,
        "conversion taken back": gone,
    }


@pytest.mark.parametrize("reason", sorted(AUDIO_CHANGED))
def test_after_an_audio_change_the_old_digest_no_longer_matches_as_exact(
    db: OwnedTestDatabase, music: Path, reason: str
) -> None:
    original, changed = _twins(db, music)
    assert _exact_matches_of_the_original(db, exclude=frozenset({original})) == (
        [changed],
        [changed],
    )

    assert AUDIO_CHANGED[reason](db, changed)

    # Unknown until the worker hashes the new bytes: never a wrong exact match.
    assert _exact_matches_of_the_original(db, exclude=frozenset({original})) == ([], [])
    assert _open_exact_pairs(db) == []
    row = must(identity(db, changed))
    assert (row["exact_state"], row["exact_kind"], row["exact_digest"]) == ("pending", None, None)


@pytest.mark.parametrize("reason", sorted(AUDIO_CHANGED))
def test_after_an_audio_change_a_dismissed_pair_stays_dismissed(
    db: OwnedTestDatabase, music: Path, reason: str
) -> None:
    _original, changed = _twins(db, music)
    sql(db, "UPDATE track_duplicate_candidates SET status = 'dismissed', status_changed_at = 5")

    AUDIO_CHANGED[reason](db, changed)

    assert sql(db, "SELECT status, status_changed_at FROM track_duplicate_candidates") == [
        {"status": "dismissed", "status_changed_at": 5}
    ]


def test_a_tag_write_keeps_the_digest_matchable(db: OwnedTestDatabase, music: Path) -> None:
    # A tag write does not change the audio, so the stale digest still
    # matches (the safe direction for every consumer) and the pair stays open.
    original, edited = _twins(db, music)

    assert db.mark_audio_identity_stale(edited, audio_unchanged=True, owner_id=db.owner_id)

    assert _exact_matches_of_the_original(db, exclude=frozenset({original})) == ([edited], [edited])
    assert len(_open_exact_pairs(db)) == 1
    row = must(identity(db, edited))
    assert (row["exact_state"], row["exact_digest"]) == ("pending", DIGEST_A)


def test_a_lossy_conversion_ends_the_exact_pair_but_no_dismissed_one(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    converted, _ = _twins(db, tmp_path)
    third = add_track(db, tmp_path / "third.flac", identity=dict(CURRENT))
    a, b = sorted((converted, third))
    sql(
        db,
        "INSERT INTO track_duplicate_candidates (owner_id, uuid_a, uuid_b, kind, band_rank,"
        " sort_score, matcher_version, detected_at, status)"
        " VALUES (?, ?, ?, 'exact', 0, 1.0, 'm1', 0, 'dismissed')",
        (db.owner_id, a, b),
    )
    mp3 = AudioIdentity(
        exact=ExactAudioHash("pcm_sha256", "f" * 64, 44100, 2, None),
        tool_versions="ffmpeg 8.1",
        computed_at=1,
    )

    assert db.write_conversion_identity(converted, mp3, owner_id=db.owner_id)

    pairs = sql(db, "SELECT uuid_a, uuid_b, status FROM track_duplicate_candidates")
    assert [(p["uuid_a"], p["uuid_b"], p["status"]) for p in pairs] == [(a, b, "dismissed")]

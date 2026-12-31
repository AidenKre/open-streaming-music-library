"""The size and the bit depth of a track's file on their way to a client.

Both are kept on the track's row and sent with every ``ClientTrack``. A write
of them alone is sent once more by the change stream (``change_revision``) and
is no change of the track (``revision``); every other write moves both numbers
together.
"""

import random
from collections.abc import Callable
from pathlib import Path
from typing import cast

import pytest

from app.database.browse import TrackChange
from app.database.revisions import FileFacts, Revisions
from app.database.size_pass_queries import FoundSize
from app.database.track_writes import AudioColumns, ConversionResult, ConversionUndo
from app.database.tracks import SIZE_UNCHANGED
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from app.services.audio_identity import (
    KIND_PACKETS,
    KIND_PCM,
    AudioIdentity,
    ExactAudioHash,
    ExactUnavailable,
)
from tests.conftest import AppClient
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_rows import DIGEST
from tests.identity_worker_fakes import FakeCompute, make_worker
from tests.rows import must, running_conversion_job, track_of
from tests.sqlite_helpers import sql_dicts, sql_rows
from tests.track_removal import delete_track


def _identity(bits: int | None, kind: str = KIND_PCM) -> AudioIdentity:
    return AudioIdentity(
        exact=ExactAudioHash(kind, DIGEST, 44100, 2, bits), tool_versions="t", computed_at=1
    )


def _add(
    db: OwnedTestDatabase, path: Path, *, write: bytes | None = None, bits: int | None = None
) -> Track:
    """An imported track: its size is known when ``write`` gives the file's bytes,
    its bit depth when the import analysed the file (``bits``)."""
    track = track_of(path, path.stem, write=write)
    track.audio_identity = None if bits is None else _identity(bits)
    assert db.add_track(track)
    return track


def _numbers(db: OwnedTestDatabase, track: Track) -> tuple[int, int]:
    """(revision, change_revision) as stored."""
    [(revision, change_revision)] = sql_rows(
        db, "SELECT revision, change_revision FROM tracks WHERE uuid_id = ?", (track.uuid_id,)
    )
    return revision, change_revision


def _latest(db: OwnedTestDatabase) -> int:
    return db.get_changes(after_revision=0, limit=1)[1]


def _entries_after(db: OwnedTestDatabase, cursor: int, limit: int = 100) -> list[TrackChange]:
    """Every entry after ``cursor``, page by page as a client asks for them."""
    entries: list[TrackChange] = []
    after: int | None = cursor
    while after is not None:
        page, latest, after = db.get_changes(after_revision=after, limit=limit)
        entries.extend(page)
        assert all(entry.revision <= latest for entry in page)
    return entries


def _fill(db: OwnedTestDatabase, *sizes: tuple[Track, int]) -> int:
    """What the size pass writes for files it measured just now."""
    return db.fill_track_sizes(
        [FoundSize(t.uuid_id, str(t.file_path), t.revision, size) for t, size in sizes]
    )


def _analyse(
    db: OwnedTestDatabase, exact: ExactAudioHash | ExactUnavailable, outcome: str = "written"
) -> None:
    """One step of the identity worker, whose analysis answers ``exact``."""
    compute = FakeCompute()
    compute.results.append(exact)
    assert make_worker(db, compute=compute).process_one().outcome == outcome


# --- the answers ----------------------------------------------------------------------------------


def test_every_answer_with_a_track_gives_the_size_and_the_bit_depth_or_null(
    app_client: AppClient, tmp_path: Path
) -> None:
    library = app_client.app.state.admin_library
    known = track_of(tmp_path / "known.flac", "Lucky", write=b"x" * 1234)
    known.audio_identity = _identity(24)
    unknown = track_of(tmp_path / "missing.flac", "Lucky too")
    assert library.add_track(known) and library.add_track(unknown)

    single = [app_client.get(f"/tracks/{t.uuid_id}").json() for t in (known, unknown)]
    streamed = [entry["track"] for entry in app_client.get("/changes").json()["changes"]]

    for tracks in (single, streamed):
        assert {t["uuid_id"]: (t["master_size"], t["bits_per_sample"]) for t in tracks} == {
            known.uuid_id: (1234, 24),
            unknown.uuid_id: (None, None),
        }


def test_the_change_answer_gives_the_streams_number_and_the_tracks_own(
    app_client: AppClient, tmp_path: Path
) -> None:
    db = app_client.app.state.database
    first = track_of(tmp_path / "first.flac", "First")
    second = track_of(tmp_path / "second.flac", "Second")
    for track in (first, second):
        assert app_client.app.state.admin_library.add_track(track)
    seen = second.revision
    assert _fill(db, (second, 20), (first, 10)) == 2

    page = app_client.get("/changes", params={"after_revision": seen, "limit": 1}).json()

    [entry] = page["changes"]
    assert (entry["uuid_id"], entry["revision"]) == (second.uuid_id, seen + 1)
    assert entry["track"]["revision"] == second.revision
    assert (page["nextCursor"], page["latestRevision"]) == (seen + 1, seen + 2)


# --- a write of the size or the bit depth alone ---------------------------------------------------


def test_sizes_the_size_pass_fills_in_bring_each_track_once_more_unchanged(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    tracks = [_add(db, tmp_path / f"{name}.flac") for name in "abc"]
    moved = _add(db, tmp_path / "moved.flac")
    cursor = moved.revision
    db.bump_track_revision(moved.uuid_id, owner_id=db.owner_id)
    [moved_entry] = _entries_after(db, cursor)

    # The size of ``moved`` was measured before its last change: it is not written.
    written = _fill(db, (moved, 99), *((t, 100 + i) for i, t in enumerate(tracks)))

    assert written == 3
    # One entry a page: tracks of one write that shared a number would be skipped here.
    entries = _entries_after(db, moved_entry.revision, limit=1)
    assert [(e.uuid_id, must(e.track).master_size) for e in entries] == [
        (tracks[0].uuid_id, 100),
        (tracks[1].uuid_id, 101),
        (tracks[2].uuid_id, 102),
    ]
    assert [must(e.track).revision for e in entries] == [t.revision for t in tracks]


def test_an_analysis_that_corrects_the_size_and_finds_the_bit_depth_is_sent_once(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    track = _add(db, tmp_path / "a.flac", write=b"old")
    before = must(db.get_track_by_uuid(track.uuid_id))
    assert (before.master_size, before.bits_per_sample) == (3, None)
    track.file_path.write_bytes(b"longer now")

    _analyse(db, ExactAudioHash(KIND_PCM, DIGEST, 44100, 2, 24))

    [entry] = _entries_after(db, track.revision)
    after = must(entry.track)
    assert (after.master_size, after.bits_per_sample) == (10, 24)
    assert (after.revision, after.last_updated) == (before.revision, before.last_updated)


def test_an_analysis_of_a_lossy_file_leaves_the_bit_depth_unknown(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    track = _add(db, tmp_path / "a.mp3", write=b"old")
    track.file_path.write_bytes(b"longer now")

    _analyse(db, ExactAudioHash(KIND_PACKETS, DIGEST, 44100, 2, None))

    [entry] = _entries_after(db, track.revision)
    assert (must(entry.track).master_size, must(entry.track).bits_per_sample) == (10, None)


def test_an_edit_made_before_the_size_and_bit_depth_arrived_is_still_accepted(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    track = _add(db, tmp_path / "a.flac")
    _fill(db, (track, 50))
    track.file_path.write_bytes(b"x" * 50)
    _analyse(db, ExactAudioHash(KIND_PCM, DIGEST, 44100, 2, 16))
    [entry] = _entries_after(db, track.revision)

    edit = db.apply_track_metadata_edit(
        track.uuid_id, {"title": "New"}, track.revision, file_size=SIZE_UNCHANGED
    )

    [edited] = _entries_after(db, entry.revision)
    assert edited.revision == edit.revision == must(edited.track).revision
    assert (must(edited.track).master_size, must(edited.track).bits_per_sample) == (50, 16)


def test_facts_written_as_they_are_recorded_move_nothing(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    track = _add(db, tmp_path / "a.flac", write=b"12345", bits=16)

    def write(size: int, bits: int) -> None:
        assert db.write_conversion_identity(
            track.uuid_id, _identity(bits), owner_id=db.owner_id, file_size=size
        )

    write(5, 24)
    revision, change_revision = _numbers(db, track)
    assert (revision, change_revision) == (track.revision, track.revision + 1)

    write(5, 24)
    db.mark_audio_identity_stale(track.uuid_id, audio_unchanged=True, owner_id=db.owner_id)
    _analyse(db, ExactAudioHash(KIND_PCM, DIGEST, 44100, 2, 24))

    assert _numbers(db, track) == (revision, change_revision)
    assert _entries_after(db, change_revision) == []
    assert _latest(db) == change_revision


def test_an_analysis_that_could_not_read_the_file_keeps_what_is_known(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    track = _add(db, tmp_path / "a.flac", write=b"12345", bits=24)
    db.mark_audio_identity_stale(track.uuid_id, audio_unchanged=True, owner_id=db.owner_id)

    _analyse(db, ExactUnavailable("failed", "decode_error"), outcome="failed")

    kept = must(db.get_track_by_uuid(track.uuid_id))
    assert (kept.master_size, kept.bits_per_sample) == (5, 24)
    assert _entries_after(db, track.revision) == []


@pytest.mark.parametrize("fact", list(FileFacts.__annotations__))
def test_each_fact_of_a_file_is_recorded_and_moves_only_the_streams_number(
    db: OwnedTestDatabase, tmp_path: Path, fact: str
) -> None:
    track = _add(db, tmp_path / "a.flac")

    with db._connection(commit=True) as conn:
        Revisions._record_file_facts_in(conn, track.uuid_id, cast(FileFacts, {fact: 7}))

    [row] = sql_dicts(db, "SELECT * FROM tracks WHERE uuid_id = ?", (track.uuid_id,))
    assert row[fact] == 7
    assert _numbers(db, track) == (track.revision, track.revision + 1)


def test_audio_that_changed_has_no_known_bit_depth_until_its_analysis(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    track = _add(db, tmp_path / "a.flac", write=b"12345", bits=24)

    db.mark_audio_identity_stale(track.uuid_id, audio_unchanged=False, owner_id=db.owner_id)

    [entry] = _entries_after(db, track.revision)
    assert (must(entry.track).master_size, must(entry.track).bits_per_sample) == (5, None)
    assert must(entry.track).revision == track.revision


def test_what_was_read_from_a_changed_file_is_stored_on_its_track(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    track = _add(db, tmp_path / "a.flac")
    title = must(db.get_track_by_uuid(track.uuid_id)).metadata.title
    read = TrackMetaData(
        title="A tag",
        codec="alac",
        duration=2.5,
        bitrate_kbps=900.0,
        sample_rate_hz=48000,
        channels=1,
    )

    db.refresh_track_audio_properties(
        track.uuid_id, AudioColumns.of(read), owner_id=db.owner_id, file_size=77
    )

    stored = must(db.get_track_by_uuid(track.uuid_id)).metadata
    assert (stored.codec, stored.duration, stored.bitrate_kbps) == ("alac", 2.5, 900.0)
    assert (stored.sample_rate_hz, stored.channels) == (48000, 1)
    assert stored.title == title != "A tag"


# --- every other write moves both numbers together ------------------------------------------------


def _edit(db: OwnedTestDatabase, track: Track) -> None:
    db.apply_track_metadata_edit(track.uuid_id, {"title": "New"}, track.revision, file_size=77)


def _move(db: OwnedTestDatabase, track: Track) -> None:
    db.apply_track_metadata_edit(
        track.uuid_id,
        {"title": "New"},
        track.revision,
        str(track.file_path.with_name("moved.flac")),
        file_size=77,
    )


def _refresh(db: OwnedTestDatabase, track: Track) -> None:
    db.refresh_track_audio_properties(
        track.uuid_id,
        AudioColumns("flac", 700.0, 48000, 2, 1.0),
        owner_id=db.owner_id,
        file_size=77,
    )


def _convert(
    db: OwnedTestDatabase,
    track: Track,
    identity: AudioIdentity | None,
    *,
    in_place: bool = False,
) -> None:
    path = str(track.file_path)
    db.complete_conversion_job(
        running_conversion_job(db, track.uuid_id),
        track.uuid_id,
        result=ConversionResult(
            AudioColumns("aac", 256.0, 44100, 2),
            file_path=None if in_place else str(track.file_path.with_suffix(".m4a")),
            inplace_journal=(path, path + ".staged") if in_place else None,
            identity=identity,
        ),
        owner_id=db.owner_id,
        file_size=77,
    )


def _convert_to_lossy(db: OwnedTestDatabase, track: Track) -> None:
    _convert(db, track, _identity(None, KIND_PACKETS))


def _convert_without_an_analysis(db: OwnedTestDatabase, track: Track) -> None:
    _convert(db, track, None)


def _convert_in_place(db: OwnedTestDatabase, track: Track) -> None:
    _convert(db, track, None, in_place=True)


def _convert_to_16_bits(db: OwnedTestDatabase, track: Track) -> None:
    _convert(db, track, _identity(16))


@pytest.mark.parametrize(
    ("write", "bits"),
    [
        (_edit, 24),
        (_move, 24),
        (_refresh, None),
        (_convert_to_lossy, None),
        (_convert_without_an_analysis, None),
        (_convert_in_place, None),
        (_convert_to_16_bits, 16),
    ],
)
def test_a_change_of_the_track_moves_both_numbers_to_one_value_and_is_sent_once(
    db: OwnedTestDatabase,
    tmp_path: Path,
    write: Callable[[OwnedTestDatabase, Track], None],
    bits: int | None,
) -> None:
    track = _add(db, tmp_path / "a.flac", bits=24)
    _fill(db, (track, 50))
    old_revision, cursor = _numbers(db, track)
    assert cursor > old_revision

    write(db, track)

    [entry] = _entries_after(db, cursor)
    sent = must(entry.track)
    assert _numbers(db, track) == (entry.revision, entry.revision)
    assert sent.revision == entry.revision
    assert (sent.master_size, sent.bits_per_sample) == (77, bits)


def _fill_the_size(db: OwnedTestDatabase, track: Track) -> None:
    _fill(db, (track, 77))


def _edit_the_library_alone(db: OwnedTestDatabase, track: Track) -> None:
    db.apply_track_metadata_edit(
        track.uuid_id, {"title": "New"}, track.revision, file_size=SIZE_UNCHANGED
    )


def _bump(db: OwnedTestDatabase, track: Track) -> None:
    db.bump_track_revision(track.uuid_id, owner_id=db.owner_id)


def _convert_in_place_and_take_it_back(db: OwnedTestDatabase, track: Track) -> None:
    job_id = running_conversion_job(db, track.uuid_id)
    path = str(track.file_path)
    was = AudioColumns("flac", 700.0, 44100, 2)
    _, journal_id = db.complete_conversion_job(
        job_id,
        track.uuid_id,
        result=ConversionResult(
            AudioColumns("alac", 800.0, 44100, 2), inplace_journal=(path, path + ".staged")
        ),
        owner_id=db.owner_id,
        file_size=77,
    )
    undo = ConversionUndo(must(journal_id), "refused", was, retryable=True)
    assert db.undo_inplace_conversion(
        job_id, track.uuid_id, undo=undo, owner_id=db.owner_id, file_size=50
    )


@pytest.mark.parametrize(
    ("write", "version"),
    [
        (_edit, 2),
        (_move, 2),
        (_refresh, 2),
        (_convert_to_lossy, 2),
        (_convert_in_place, 2),
        # Version 2 was given out: the old file coming back is a version of its own.
        (_convert_in_place_and_take_it_back, 3),
        (_fill_the_size, 1),
        (_edit_the_library_alone, 1),
        (_bump, 1),
    ],
)
def test_the_files_version_counts_new_files_and_nothing_else(
    db: OwnedTestDatabase,
    tmp_path: Path,
    write: Callable[[OwnedTestDatabase, Track], None],
    version: int,
) -> None:
    other = _add(db, tmp_path / "other.flac")
    track = _add(db, tmp_path / "a.flac")

    write(db, track)

    assert must(db.get_track_by_uuid(track.uuid_id)).file_version == version
    assert must(db.get_track_by_uuid(other.uuid_id)).file_version == 1


def test_an_import_starts_with_both_numbers_equal_and_its_facts_on_the_track(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    _add(db, tmp_path / "other.flac")
    track = _add(db, tmp_path / "a.flac", write=b"12345", bits=24)

    assert _numbers(db, track) == (track.revision, track.revision)
    assert (track.master_size, track.bits_per_sample) == (5, 24)
    assert must(db.get_track_by_uuid(track.uuid_id)).master_size == 5


# --- deletions and paging -------------------------------------------------------------------------


def test_a_deletion_after_a_size_write_arrives_across_a_page_border(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    a, b, c = (_add(db, tmp_path / f"{name}.flac") for name in "abc")
    cursor = c.revision
    _fill(db, (c, 30), (a, 10), (b, 20))
    assert delete_track(db, a.uuid_id)

    pages = []
    after: int | None = cursor
    while after is not None:
        page, _, after = db.get_changes(after_revision=after, limit=2)
        pages.append([(e.type, e.uuid_id) for e in page])

    assert pages == [[("upsert", c.uuid_id), ("upsert", b.uuid_id)], [("delete", a.uuid_id)]]


def test_a_client_that_took_an_entry_for_a_size_alone_is_up_to_date(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    track = _add(db, tmp_path / "a.flac")
    _fill(db, (track, 10))
    [entry] = _entries_after(db, track.revision)

    changes, latest, next_cursor = db.get_changes(after_revision=entry.revision, limit=100)

    assert entry.revision > track.revision
    assert (changes, next_cursor) == ([], None)
    assert latest == entry.revision


def test_a_client_that_syncs_now_and_then_ends_with_what_the_server_has(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    rng = random.Random(7)
    live: dict[str, tuple[Track, str, int | None]] = {}  # uuid -> (track, title, size)
    mirror: dict[str, tuple[str, int | None]] = {}
    cursor = 0

    for step in range(120):
        action = rng.choice(["add", "size", "size", "edit", "delete", "sync"])
        uuid_id = rng.choice(list(live)) if live else None
        if action == "add" or uuid_id is None:
            track = _add(db, tmp_path / f"{step}.flac")
            live[track.uuid_id] = (track, str(step), None)
        elif action == "size":
            track, title, _ = live[uuid_id]
            db.write_conversion_identity(
                uuid_id, _identity(None), owner_id=db.owner_id, file_size=step
            )
            live[uuid_id] = (track, title, step)
        elif action == "edit":
            track, _, size = live[uuid_id]
            # The base is the track's own number, whatever was written to its size since.
            track.revision = db.apply_track_metadata_edit(
                uuid_id, {"title": f"t{step}"}, track.revision, file_size=SIZE_UNCHANGED
            ).revision
            live[uuid_id] = (track, f"t{step}", size)
        elif action == "delete":
            assert delete_track(db, uuid_id)
            del live[uuid_id]
        if action == "sync" or step == 119:
            entries = _entries_after(db, cursor, limit=2)
            numbers = [e.revision for e in entries]
            assert numbers == sorted(set(numbers))
            assert len({e.uuid_id for e in entries}) == len(entries)
            for entry in entries:
                if entry.track is None:
                    mirror.pop(entry.uuid_id, None)
                else:
                    title = must(entry.track.metadata.title)
                    mirror[entry.uuid_id] = (title, entry.track.master_size)
            cursor = numbers[-1] if numbers else cursor
            assert _latest(db) == cursor
            assert mirror == {u: (title, size) for u, (_, title, size) in live.items()}

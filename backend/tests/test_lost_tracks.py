"""A track's file is gone from the library folder and the same song is dropped into
the import folder: the file takes the place of the lost one."""

import functools
import zipfile
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from dataclasses import replace
from pathlib import Path
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from app.database import DatabaseRefused
from app.database.track_writes import JournalRow
from app.models import Track, TrackMetaData
from app.services import pipeline
from app.services.cover_art_manager import CoverArtAddResult
from app.services.import_outcome import ImportOutcome
from app.services.pipeline import make_pipeline
from app.services.track_locks import TrackLocks
from tests import name_clash_rig
from tests.conftest import ConfigureApp
from tests.identity_worker_fixtures import set_identity, sql
from tests.import_startup_fixtures import admin_pipeline
from tests.name_clash_rig import META, ImportRig
from tests.observer_stand_in import InertObserver
from tests.pending_deletion import clear_pending_deletion, mark_pending_deletion
from tests.rows import must

# What the probe says of the song dropped in: other values than the lost file's.
DROPPED = TrackMetaData(
    title="Title in the file",
    artist="Artist",
    album="Album",
    codec="alac",
    duration=2.5,
    bitrate_kbps=900,
    sample_rate_hz=48000,
    channels=1,
)


class LocksWithAHook(TrackLocks):
    """Track locks that run ``before`` while a caller waits for its lock."""

    def __init__(self) -> None:
        super().__init__()
        self.before: Callable[[str], object] = lambda uuid_id: None

    @contextmanager
    def lock(self, key: str) -> Iterator[None]:
        self.before(key)
        with super().lock(key):
            yield


class LostRig(ImportRig):
    """The import rig with the server's track locks and lost files."""

    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        self.locks = LocksWithAHook()
        self.identity_signal = Mock()
        monkeypatch.setattr(
            name_clash_rig,
            "make_pipeline",
            functools.partial(
                make_pipeline, track_locks=self.locks, identity_signal=self.identity_signal
            ),
        )
        super().__init__(tmp_path, monkeypatch)

    def lose(
        self, name: str, content: bytes, *, album: str = "Album", stored: bool = True
    ) -> Track:
        """A track whose file was deleted outside the server."""
        folder = self.root / "Artist" / album
        path = self.seed_track(name, content, stored=stored, folder=folder)
        path.unlink()
        return self.track_at(path)

    def track_at(self, path: Path) -> Track:
        [track] = [t for t in self.tracks() if Path(t.file_path) == path]
        return track

    def track(self, uuid_id: str) -> Track:
        return must(self.db.get_track_by_uuid(uuid_id, owner_id=self.db.owner_id))

    def look_at(
        self, path: Path, meta: TrackMetaData = DROPPED, art: bytes | None = b"art"
    ) -> ImportOutcome:
        return super().look_at(path, meta, art)


@pytest.fixture
def rig(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> LostRig:
    return LostRig(tmp_path, monkeypatch)


def test_the_same_song_takes_the_place_of_the_lost_file(rig: LostRig) -> None:
    lost = rig.lose("song.flac", b"one|tags")
    edited = rig.db.apply_track_metadata_edit(
        lost.uuid_id, {"title": "Edited"}, lost.revision, owner_id=rig.db.owner_id, file_size=None
    )

    assert rig.drop("song.flac", b"one|other tags") is ImportOutcome.IMPORTED

    assert (rig.folder / "song.flac").read_bytes() == b"one|other tags"
    assert rig.waiting() == []
    [track] = rig.tracks()
    assert (track.uuid_id, Path(track.file_path)) == (lost.uuid_id, rig.folder / "song.flac")
    assert track.metadata.title == "Edited"
    assert track.revision > edited.revision
    assert track.master_size == 14
    meta = track.metadata
    assert (meta.codec, meta.duration, meta.bitrate_kbps) == ("alac", 2.5, 900)
    assert (meta.sample_rate_hz, meta.channels) == (48000, 1)
    rig.identity_signal.notify.assert_called_once_with()


def test_putting_the_file_back_keeps_what_is_known_about_its_audio(rig: LostRig) -> None:
    rig.seed_track("other.flac", b"one|tags")
    lost = rig.lose("song.flac", b"one|tags")
    set_identity(rig.db, lost.uuid_id, fp_state="current")
    a, b = sorted(t.uuid_id for t in rig.tracks())
    sql(
        rig.db,
        "INSERT INTO track_duplicate_candidates (owner_id, uuid_a, uuid_b, kind, band_rank,"
        " sort_score, matcher_version, detected_at) VALUES (?, ?, ?, 'exact', 0, 1.0, 'm1', 0)",
        (rig.db.owner_id, a, b),
    )
    known = (
        "SELECT exact_digest, fp_state FROM track_audio_identity WHERE uuid_id = ?",
        (lost.uuid_id,),
    )
    pairs = ("SELECT uuid_a, uuid_b, status FROM track_duplicate_candidates",)
    before = sql(rig.db, *known), sql(rig.db, *pairs)

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.IMPORTED

    assert (sql(rig.db, *known), sql(rig.db, *pairs)) == before


def test_a_lost_numbered_file_is_put_back_and_other_audio_goes_beside_it(rig: LostRig) -> None:
    rig.seed_track("song.flac", b"one|tags")
    lost = rig.lose("song (2).flac", b"two|tags")

    assert rig.drop("song.flac", b"three|tags") is ImportOutcome.IMPORTED
    assert rig.names() == ["song (3).flac", "song.flac"]

    assert rig.drop("song.flac", b"two|tags") is ImportOutcome.IMPORTED
    assert rig.names() == ["song (2).flac", "song (3).flac", "song.flac"]
    assert (rig.folder / "song (2).flac").read_bytes() == b"two|tags"
    assert (rig.folder / "song.flac").read_bytes() == b"one|tags"
    assert rig.track_at(rig.folder / "song (2).flac").uuid_id == lost.uuid_id
    assert len(rig.tracks()) == 3


def test_a_lost_numbered_file_is_put_back_though_the_plain_name_is_free(rig: LostRig) -> None:
    rig.lose("song (2).flac", b"two|tags")

    assert rig.drop("song.flac", b"two|tags") is ImportOutcome.IMPORTED

    assert rig.names() == ["song (2).flac"]
    assert len(rig.tracks()) == 1


def test_a_song_under_another_name_takes_the_place_of_the_lost_file(rig: LostRig) -> None:
    lost = rig.lose("song.flac", b"one|tags")

    assert rig.drop("other.flac", b"one|tags") is ImportOutcome.IMPORTED

    assert rig.names() == ["song.flac"]
    assert [t.uuid_id for t in rig.tracks()] == [lost.uuid_id]
    assert rig.waiting() == []


def test_a_song_with_its_old_tags_takes_the_place_of_an_edited_lost_track(rig: LostRig) -> None:
    rig.seed_track("copy.flac", b"one|tags", folder=rig.root / "Artist" / "Another album")
    lost = rig.lose("song.flac", b"one|tags", album="Edited album")
    owner = rig.db.owner_id
    rig.db.apply_track_metadata_edit(
        lost.uuid_id, {"title": "Edited"}, lost.revision, owner_id=owner, file_size=None
    )
    # As after an edit that was written into the file: the hash is due again.
    rig.db.mark_audio_identity_stale(lost.uuid_id, "tag_write", owner_id=owner)

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.IMPORTED

    track = rig.track(lost.uuid_id)
    assert Path(track.file_path) == rig.root / "Artist" / "Edited album" / "song.flac"
    assert Path(track.file_path).read_bytes() == b"one|tags"
    assert track.metadata.title == "Edited"
    assert len(rig.tracks()) == 2


def test_two_lost_tracks_with_one_sound_are_left_and_the_song_is_imported(rig: LostRig) -> None:
    first = rig.lose("song.flac", b"one|tags")
    second = rig.lose("b.flac", b"one|tags", album="Old album")

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.IMPORTED

    assert rig.names() == ["song (2).flac"]
    assert not Path(first.file_path).exists()
    assert not Path(second.file_path).exists()
    new = rig.track_at(rig.folder / "song (2).flac")
    assert new.uuid_id not in (first.uuid_id, second.uuid_id)
    assert len(rig.tracks()) == 3


def test_a_lost_track_being_deleted_does_not_make_the_sound_ambiguous(rig: LostRig) -> None:
    deleted = rig.lose("a.flac", b"one|tags", album="Old album")
    lost = rig.lose("b.flac", b"one|tags", album="Old album")
    mark_pending_deletion(rig.tmp / "db.sqlite", deleted.uuid_id)

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.IMPORTED

    assert Path(rig.track(lost.uuid_id).file_path).read_bytes() == b"one|tags"
    assert not Path(deleted.file_path).exists()


def test_a_file_of_another_format_does_not_take_the_lost_files_name(rig: LostRig) -> None:
    lost = rig.lose("song.flac", b"one|tags")

    assert rig.drop("song.wav", b"one|tags") is ImportOutcome.IMPORTED
    assert rig.names() == ["song.wav"]

    assert rig.drop("renamed.flac", b"one|tags") is ImportOutcome.IMPORTED
    assert rig.names() == ["song.flac", "song.wav"]
    assert rig.track_at(rig.folder / "song.flac").uuid_id == lost.uuid_id


def test_a_lost_track_without_a_sound_print_is_left_and_named(
    rig: LostRig, caplog: pytest.LogCaptureFixture
) -> None:
    lost = rig.lose("song.flac", b"one|tags", stored=False)
    deleted = rig.lose("song (9).flac", b"two|tags", stored=False)
    mark_pending_deletion(rig.tmp / "db.sqlite", deleted.uuid_id)

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.IMPORTED

    assert rig.names() == ["song (10).flac"]
    assert rig.track_at(rig.folder / "song (10).flac").uuid_id != lost.uuid_id
    assert [m for m in caplog.messages if m.startswith("The lost file")] == [
        f'The lost file of "song.flac" of user {rig.db.owner_id} has no stored sound print;'
        " it is not replaced"
    ]


def test_a_lost_track_whose_due_hash_was_given_up_is_left_and_named(
    rig: LostRig, caplog: pytest.LogCaptureFixture
) -> None:
    lost = rig.lose("song.flac", b"one|tags")
    set_identity(rig.db, lost.uuid_id, exact_state="failed", failure_reason="master_missing")

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.IMPORTED

    assert rig.names() == ["song (2).flac"]
    assert any(m.startswith('The lost file of "song.flac"') for m in caplog.messages)


def test_a_missing_library_folder_replaces_nothing_under_another_name(rig: LostRig) -> None:
    lost = rig.lose("b.flac", b"one|tags", album="Old album")
    disk = rig.tmp / "disk"
    rig.root.rename(disk)

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.TOOL_UNAVAILABLE
    assert rig.waiting() == ["song.flac"]
    assert not rig.root.exists()

    disk.rename(rig.root)
    assert rig.look_at(rig.import_folder / "song.flac") is ImportOutcome.IMPORTED
    assert [t.uuid_id for t in rig.tracks()] == [lost.uuid_id]


def test_the_song_waits_while_the_library_folder_is_not_there(
    rig: LostRig, caplog: pytest.LogCaptureFixture
) -> None:
    lost = rig.lose("song.flac", b"one|tags")
    disk = rig.tmp / "disk"
    rig.root.rename(disk)

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.TOOL_UNAVAILABLE
    assert rig.waiting() == ["song.flac"]
    assert not rig.root.exists()
    assert "import deferred: the library folder is not there" in caplog.messages

    disk.rename(rig.root)
    assert rig.look_at(rig.import_folder / "song.flac") is ImportOutcome.IMPORTED
    assert [t.uuid_id for t in rig.tracks()] == [lost.uuid_id]


@pytest.mark.requires_chmod_denial
def test_the_song_waits_while_the_tracks_folder_cannot_be_entered(rig: LostRig) -> None:
    rig.seed_track("song.flac", b"one|tags")
    rig.folder.chmod(0)
    try:
        outcome = rig.drop("song.flac", b"one|tags")
    finally:
        rig.folder.chmod(0o755)

    assert outcome is ImportOutcome.TOOL_UNAVAILABLE
    assert rig.waiting() == ["song.flac"]


def test_a_track_being_deleted_gets_no_file_until_the_deletion_is_taken_back(
    rig: LostRig,
) -> None:
    lost = rig.lose("song.flac", b"one|tags")
    database = rig.tmp / "db.sqlite"
    mark_pending_deletion(database, lost.uuid_id)

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.DUPLICATE
    assert rig.names() == []

    clear_pending_deletion(database, lost.uuid_id)
    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.IMPORTED
    assert [t.uuid_id for t in rig.tracks()] == [lost.uuid_id]


def test_a_deletion_that_starts_while_the_song_waits_for_the_track_wins(rig: LostRig) -> None:
    lost = rig.lose("song.flac", b"one|tags")
    waited_for: list[str] = []

    def delete(uuid_id: str) -> None:
        waited_for.append(uuid_id)
        mark_pending_deletion(rig.tmp / "db.sqlite", uuid_id)

    rig.locks.before = delete

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.DUPLICATE
    assert waited_for == [lost.uuid_id]
    assert rig.names() == []


def test_the_song_waits_while_an_edit_of_the_track_is_not_finished(
    rig: LostRig, caplog: pytest.LogCaptureFixture
) -> None:
    lost = rig.lose("song.flac", b"one|tags")
    owner = rig.db.owner_id
    [entry] = rig.db.insert_journal_entries([JournalRow("inplace", lost.uuid_id)], owner_id=owner)

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.TOOL_UNAVAILABLE
    assert rig.names() == []
    assert "import deferred: an edit of the track is not finished" in caplog.messages

    rig.db.delete_journal_entry(entry, owner_id=owner)
    assert rig.look_at(rig.import_folder / "song.flac") is ImportOutcome.IMPORTED


@pytest.mark.parametrize(
    ("stopping", "outcome"),
    [(False, ImportOutcome.TOOL_UNAVAILABLE), (True, ImportOutcome.STOPPED)],
)
def test_the_song_waits_when_an_edit_starts_while_it_waits_for_the_track(
    rig: LostRig, caplog: pytest.LogCaptureFixture, *, stopping: bool, outcome: ImportOutcome
) -> None:
    rig.lose("song.flac", b"one|tags")
    stop = Mock(return_value=False)
    rig.organizer.ctx = replace(rig.organizer.ctx, should_stop=stop)

    def edit(uuid_id: str) -> None:
        rig.db.insert_journal_entries([JournalRow("inplace", uuid_id)], owner_id=rig.db.owner_id)
        stop.return_value = stopping

    rig.locks.before = edit

    assert rig.drop("song.flac", b"one|tags") is outcome
    assert "import deferred: an edit of the track is not finished" in caplog.messages
    assert rig.waiting() == ["song.flac"]
    assert rig.names() == []


def test_a_file_the_database_does_not_take_goes_back_to_the_import_folder(
    rig: LostRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    lost = rig.lose("song.flac", b"one|tags")
    monkeypatch.setattr(
        rig.db, "refresh_same_audio_file", Mock(side_effect=DatabaseRefused("locked"))
    )

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.DATABASE_ERROR

    assert rig.names() == []
    assert (rig.import_folder / "song.flac").read_bytes() == b"one|tags"
    assert rig.track(lost.uuid_id).metadata.codec == META.codec


def test_an_archive_is_deleted_once_its_song_is_back(rig: LostRig) -> None:
    lost = rig.lose("song.flac", b"one|tags")
    archive = rig.import_folder / "album.zip"
    with zipfile.ZipFile(archive, "w") as z:
        z.writestr("song.flac", b"one|tags")

    assert rig.look_at(archive) is ImportOutcome.IMPORTED

    assert rig.waiting() == []
    assert (rig.folder / "song.flac").read_bytes() == b"one|tags"
    assert [t.uuid_id for t in rig.tracks()] == [lost.uuid_id]


def test_the_new_files_art_is_released_and_the_file_is_checked_again_as_the_tracks(
    rig: LostRig, monkeypatch: pytest.MonkeyPatch
) -> None:
    lost = rig.lose("song.flac", b"one|tags")
    release, on_imported = Mock(return_value=True), Mock()
    rig.organizer.ctx = replace(
        rig.organizer.ctx,
        add_cover_art=Mock(return_value=CoverArtAddResult(cover_art_id=7, was_created=True)),
        release_cover_art=release,
        on_imported=on_imported,
    )
    monkeypatch.setattr(DROPPED, "has_album_art", True)

    assert rig.drop("song.flac", b"one|tags") is ImportOutcome.IMPORTED

    release.assert_called_once_with(7)
    assert rig.track(lost.uuid_id).metadata.cover_art_id is None
    [(track, signature)] = [call.args for call in on_imported.call_args_list]
    assert (track.uuid_id, track.file_path) == (lost.uuid_id, rig.folder / "song.flac")
    assert signature.size == 8


def test_the_servers_imports_wait_for_the_locks_its_deletions_hold(
    configure_app: ConfigureApp,
    inert_observer: type[InertObserver],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    spy = Mock(side_effect=make_pipeline)
    monkeypatch.setattr(pipeline, "make_pipeline", spy)

    app = configure_app(env={"ENABLE_FILE_WATCHER": "true"}).app
    with TestClient(app) as client:
        admin_pipeline(client)
        locks = app.state.track_locks

    assert [call.kwargs["track_locks"] for call in spy.call_args_list] == [locks]

"""``open_track_source`` is the stream route's only way to a file.

Races are instrumented, never timed: ``track_source._after_row_read`` runs on
the request thread right after the row the headers will come from is read and
before the encode / ``open()``; a test replaces it to mutate the library at
exactly that point. ``track_source._open_source`` is wrapped to record every
path the helper opens.
"""

from collections.abc import Callable
from pathlib import Path
from typing import BinaryIO, NoReturn

import pytest

from app.core.api_errors import database_busy_error
from app.database.database import Database
from app.models import Track, TrackMetaData
from app.services import track_source
from app.services.encoder_coordinator import EncodeResult, SourceChanged, TranscodeFn
from tests.conftest import AppClient
from tests.encoder_pool_fixtures import replace_app_encoder
from tests.pending_deletion import mark_pending_deletion
from tests.sqlite_helpers import sql_rows, sqlite_error
from tests.track_removal import delete_track

UNKNOWN = "00000000-0000-4000-8000-000000000000"


@pytest.fixture
def client(app_client: AppClient) -> AppClient:
    return app_client


@pytest.fixture
def opened(monkeypatch: pytest.MonkeyPatch) -> list[tuple[Path, BinaryIO]]:
    """Every file object the helper opened, in order (path, file)."""
    record: list[tuple[Path, BinaryIO]] = []
    real = track_source._open_source

    def spy(path: Path) -> BinaryIO:
        f = real(path)
        record.append((Path(path), f))
        return f

    monkeypatch.setattr(track_source, "_open_source", spy)
    return record


def _on_row_read(monkeypatch: pytest.MonkeyPatch, action: Callable[[Track], object]) -> list[Track]:
    """Run ``action(track)`` once, at the first pause between row read and open."""
    calls: list[Track] = []

    def hook(track: Track) -> None:
        calls.append(track)
        if len(calls) == 1:
            action(track)

    monkeypatch.setattr(track_source, "_after_row_read", hook)
    return calls


def _db_path(client: AppClient) -> Path:
    return Path(client.app.state.database.context.database_path)


def _add(
    client: AppClient,
    tmp_path: Path,
    name: str = "song.mp3",
    data: bytes = b"original-bytes" * 50,
    codec: str = "mp3",
) -> tuple[str, Path]:
    path = tmp_path / name
    path.write_bytes(data)
    track = Track(
        file_path=path,
        metadata=TrackMetaData(title=name, duration=1.0, codec=codec, bitrate_kbps=320.0),
    )
    assert client.app.state.admin_library.add_track(track=track)
    return track.uuid_id, path


def _unknown_body(uuid_id: str, client: AppClient) -> dict[str, str]:
    """The exact 404 an unknown uuid answers, re-keyed to ``uuid_id``."""
    r = client.get(f"/tracks/{UNKNOWN}/stream")
    assert r.status_code == 404
    return {"detail": r.json()["detail"].replace(UNKNOWN, uuid_id)}


def _fake_transcode(calls: list[Path]) -> TranscodeFn:
    def transcode(src: Path, dst: Path, bitrate: int, options: object | None = None) -> bool:
        calls.append(Path(src))
        if not Path(src).exists():
            return False
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(b"aac:" + Path(src).read_bytes()[:32])
        return True

    return transcode


def _evict(client: AppClient, uuid_id: str) -> None:
    client.app.state.encoded_cache.remove_all_for_uuid(uuid_id)
    if client.app.state.default_cache is not None:
        client.app.state.default_cache.remove_all_for_uuid(uuid_id)


# ── Pending deletion and tombstones before any open ──────────────────────────


def test_a_pending_track_answers_410_and_opens_nothing(
    client: AppClient, tmp_path: Path, opened: list[tuple[Path, BinaryIO]]
) -> None:
    uuid_id, _ = _add(client, tmp_path)
    mark_pending_deletion(_db_path(client), uuid_id)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 410
    assert r.json()["detail"]["error"] == "track_pending_deletion"
    assert r.json()["detail"]["retryable"] is True
    assert str(tmp_path) not in r.text
    assert opened == []


def test_a_tombstoned_track_answers_exactly_like_an_unknown_one(
    client: AppClient, tmp_path: Path, opened: list[tuple[Path, BinaryIO]]
) -> None:
    uuid_id, _ = _add(client, tmp_path)
    assert delete_track(client.app.state.admin_library, uuid_id)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 404
    assert r.json() == _unknown_body(uuid_id, client)
    assert opened == []


# ── Races at the pause between row read and open (deletion half) ────────────


def test_a_deletion_committed_after_the_row_read_answers_404(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    uuid_id, _ = _add(client, tmp_path)
    _on_row_read(monkeypatch, lambda t: delete_track(client.app.state.admin_library, uuid_id))

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 404
    assert r.json() == _unknown_body(uuid_id, client)
    assert all(f.closed for _, f in opened)


def test_a_marker_planted_after_the_row_read_answers_410_and_closes_the_file(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    # The master is still in place, so the open succeeds; the re-read refuses it.
    uuid_id, _ = _add(client, tmp_path)
    _on_row_read(monkeypatch, lambda t: mark_pending_deletion(_db_path(client), uuid_id))

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 410
    assert r.json()["detail"]["error"] == "track_pending_deletion"
    assert all(f.closed for _, f in opened)


def test_a_master_moved_to_quarantine_is_never_opened(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    uuid_id, master = _add(client, tmp_path)
    quarantine = tmp_path / ".deleting" / f"{uuid_id}.mp3"

    def delete_pending(track: object) -> None:
        mark_pending_deletion(_db_path(client), uuid_id)
        quarantine.parent.mkdir(parents=True)
        master.rename(quarantine)

    _on_row_read(monkeypatch, delete_pending)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 410
    assert r.json()["detail"]["error"] == "track_pending_deletion"
    assert opened == []  # nothing at all was opened, the moved master included
    assert str(tmp_path) not in r.text


# ── Encoder path: failures re-read and map, never 500 for a gone track ──────


def test_a_late_encode_for_a_pending_track_answers_410_not_500(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    calls: list[Path] = []
    replace_app_encoder(client, transcode_fn=_fake_transcode(calls))
    uuid_id, _ = _add(client, tmp_path)

    def delete_pending(track: object) -> None:
        mark_pending_deletion(_db_path(client), uuid_id)
        _evict(client, uuid_id)

    _on_row_read(monkeypatch, delete_pending)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert r.status_code == 410
    assert r.json()["detail"]["error"] == "track_pending_deletion"
    assert len(calls) == 1  # the encode ran ...
    assert not client.app.state.encoded_cache.has(uuid_id, "128")  # ... and was dropped


def test_a_late_encode_for_a_deleted_track_answers_404_not_500(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    calls: list[Path] = []
    replace_app_encoder(client, transcode_fn=_fake_transcode(calls))
    uuid_id, _ = _add(client, tmp_path)

    def delete(track: object) -> None:
        delete_track(client.app.state.admin_library, uuid_id)
        _evict(client, uuid_id)

    _on_row_read(monkeypatch, delete)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert r.status_code == 404
    assert r.json() == _unknown_body(uuid_id, client)
    assert not client.app.state.encoded_cache.has(uuid_id, "128")


def test_an_encode_failure_for_a_pending_track_answers_410_not_500(
    client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    replace_app_encoder(client, transcode_fn=lambda src, dst, bitrate, options=None: False)
    uuid_id, _ = _add(client, tmp_path)
    _on_row_read(monkeypatch, lambda t: mark_pending_deletion(_db_path(client), uuid_id))

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert r.status_code == 410


def test_an_encode_failure_for_a_live_unchanged_track_keeps_the_existing_500(
    client: AppClient, tmp_path: Path
) -> None:
    replace_app_encoder(client, transcode_fn=lambda src, dst, bitrate, options=None: False)
    uuid_id, _ = _add(client, tmp_path)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert r.status_code == 500
    assert str(tmp_path) not in r.text


def test_a_cached_encode_of_a_pending_track_is_not_served(
    client: AppClient, tmp_path: Path
) -> None:
    calls: list[Path] = []
    replace_app_encoder(client, transcode_fn=_fake_transcode(calls))
    uuid_id, _ = _add(client, tmp_path)
    assert client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"}).status_code == 200
    mark_pending_deletion(_db_path(client), uuid_id)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert r.status_code == 410


# ── Ordinary streaming through the helper ────────────────────────────────────


def test_an_ordinary_stream_reads_one_row_and_serves_the_master(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    uuid_id, master = _add(client, tmp_path)
    calls = _on_row_read(monkeypatch, lambda t: None)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 200
    assert r.content == master.read_bytes()
    assert len(calls) == 1
    assert [p for p, _ in opened] == [master]


# ── One retry on a path change or a replaced master ──────────────────────────


def _revision(client: AppClient, uuid_id: str) -> int:
    return sql_rows(client, "SELECT revision FROM tracks WHERE uuid_id = ?", (uuid_id,))[0][0]


def _commit_row(
    client: AppClient, uuid_id: str, *, file_path: Path | None = None, codec: str | None = None
) -> int:
    """Commit a new row revision (optionally a new path / codec), as the
    in-place writers do *before* they touch the file. Returns the revision."""
    sql_rows(
        client,
        "UPDATE tracks SET revision = (SELECT MAX(revision) FROM tracks) + 1, "
        "file_path = COALESCE(?, file_path) WHERE uuid_id = ?",
        (None if file_path is None else str(file_path), uuid_id),
    )
    if codec is not None:
        sql_rows(client, "UPDATE trackmetadata SET codec = ? WHERE uuid_id = ?", (codec, uuid_id))
    return _revision(client, uuid_id)


def test_a_relocation_after_the_row_read_retries_once_and_serves_the_new_path(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    original = b"the-real-master" * 40
    uuid_id, old_path = _add(client, tmp_path, data=original)
    new_path = tmp_path / "Artist" / "song.mp3"

    def relocate(track: object) -> None:
        new_path.parent.mkdir()
        old_path.rename(new_path)
        _commit_row(client, uuid_id, file_path=new_path)
        old_path.write_bytes(b"another-file-now-at-the-old-path")  # a reused path

    calls = _on_row_read(monkeypatch, relocate)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 200
    assert r.content == original
    assert len(calls) == 2
    assert [p for p, _ in opened][-1] == new_path
    assert opened[0][1].closed


def test_a_conversion_commit_to_a_new_path_retries_once_with_the_new_headers(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    uuid_id, old_path = _add(client, tmp_path)
    converted = tmp_path / "song.m4a"
    revisions = {}

    def convert(track: object) -> None:
        converted.write_bytes(b"alac-master-bytes" * 30)
        revisions["new"] = _commit_row(client, uuid_id, file_path=converted, codec="alac")
        _evict(client, uuid_id)
        old_path.unlink()

    calls = _on_row_read(monkeypatch, convert)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 200
    assert r.content == converted.read_bytes()
    assert r.headers["X-Audio-Codec"] == "alac"
    assert r.headers["X-Track-Revision"] == str(revisions["new"])
    assert len(calls) == 2


def test_an_in_place_conversion_commit_retries_once(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    uuid_id, master = _add(client, tmp_path)
    revisions = {}

    def convert_in_place(track: object) -> None:
        revisions["new"] = _commit_row(client, uuid_id, codec="alac")  # DB first ...
        staged = tmp_path / "staged.tmp"
        staged.write_bytes(b"in-place-converted" * 30)
        staged.replace(master)  # ... then os.replace ...
        _evict(client, uuid_id)  # ... then eviction (conversion.py order)

    calls = _on_row_read(monkeypatch, convert_in_place)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 200
    assert r.content == b"in-place-converted" * 30
    assert r.headers["X-Audio-Codec"] == "alac"
    assert r.headers["X-Track-Revision"] == str(revisions["new"])
    assert len(calls) == 2
    assert opened[0][1].closed


def test_an_in_place_conversion_racing_a_transcode_drops_the_late_encode_and_retries(
    client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    transcodes: list[Path] = []
    replace_app_encoder(client, transcode_fn=_fake_transcode(transcodes))
    uuid_id, master = _add(client, tmp_path)

    def convert_in_place(track: object) -> None:
        _commit_row(client, uuid_id, codec="alac")
        staged = tmp_path / "staged.tmp"
        staged.write_bytes(b"in-place-converted" * 30)
        staged.replace(master)
        _evict(client, uuid_id)

    calls = _on_row_read(monkeypatch, convert_in_place)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert r.status_code == 200
    assert len(transcodes) == 2  # the first encode was dropped by the generation guard
    assert len(calls) == 2
    assert client.app.state.encoded_cache.has(uuid_id, "128")


def test_a_song_replaced_before_its_encode_is_stored_is_streamed_from_the_new_file(
    client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    replace_app_encoder(client, transcode_fn=_fake_transcode([]))
    encoder = client.app.state.encoder_coordinator
    uuid_id, master = _add(client, tmp_path, data=b"before" * 50)
    encode, store = encoder.encode_for_stream, encoder.cache.insert
    answers: list[str] = []

    def noted_encode(*args: object, **kwargs: object) -> EncodeResult | None:
        try:
            result = encode(*args, **kwargs)
        except SourceChanged:
            answers.append("changed")
            raise
        answers.append("nothing" if result is None else "encoded")
        return result

    def store_after_a_conversion(*args: object, **kwargs: object) -> Path | None:
        if answers == []:
            master.write_bytes(b"after!" * 50)
            _evict(client, uuid_id)
        return store(*args, **kwargs)

    monkeypatch.setattr(encoder, "encode_for_stream", noted_encode)
    monkeypatch.setattr(encoder.cache, "insert", store_after_a_conversion)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert answers == ["changed", "encoded"]
    assert (r.status_code, r.content) == (200, b"aac:" + b"after!after!after!after!after!af")


def _retagged_during_the_encode(
    client: AppClient, tmp_path: Path, *, times: int
) -> tuple[str, list[Path]]:
    """A track whose file an edit replaces while the tool reads it, for its first
    ``times`` encodes; and the encodes that ran."""
    uuid_id, master = _add(client, tmp_path, data=b"tags 0" * 50)
    encodes: list[Path] = []
    encode = _fake_transcode(encodes)

    def transcode(src: Path, dst: Path, bitrate: int, options: object | None = None) -> bool:
        done = encode(src, dst, bitrate, options)
        if len(encodes) <= times:
            staged = tmp_path / "staged.tmp"
            staged.write_bytes(f"tags {len(encodes)}".encode() * (50 + len(encodes)))
            staged.replace(master)
        return done

    replace_app_encoder(client, transcode_fn=transcode)
    return uuid_id, encodes


def test_a_download_whose_file_is_retagged_during_the_encode_is_encoded_again(
    client: AppClient, tmp_path: Path
) -> None:
    uuid_id, encodes = _retagged_during_the_encode(client, tmp_path, times=1)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert (r.status_code, r.content) == (200, b"aac:" + b"tags 1tags 1tags 1tags 1tags 1ta")
    assert len(encodes) == 2
    assert client.app.state.encoded_cache.has(uuid_id, "128")


def test_a_download_whose_file_changes_during_both_encodes_may_be_asked_for_again(
    client: AppClient, tmp_path: Path
) -> None:
    uuid_id, encodes = _retagged_during_the_encode(client, tmp_path, times=2)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    # A client repeats a 503 by itself, and gives up after a 500.
    assert r.status_code == 503
    assert r.json() == {"detail": "The track's file changed while it was being opened. Try again."}
    assert len(encodes) == 2
    assert not client.app.state.encoded_cache.has(uuid_id, "128")
    assert client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"}).status_code == 200


def test_a_download_whose_encode_is_dropped_twice_may_be_asked_for_again(
    client: AppClient, tmp_path: Path
) -> None:
    uuid_id, _ = _add(client, tmp_path)
    encodes: list[Path] = []
    encode = _fake_transcode(encodes)

    def transcode(src: Path, dst: Path, bitrate: int, options: object | None = None) -> bool:
        done = encode(src, dst, bitrate, options)
        if len(encodes) <= 2:
            _evict(client, uuid_id)  # as a conversion does once its file is in place
        return done

    replace_app_encoder(client, transcode_fn=transcode)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert r.status_code == 503
    assert len(encodes) == 2
    assert client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"}).status_code == 200


def test_a_track_deleted_during_the_last_encode_answers_410(
    client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    uuid_id, encodes = _retagged_during_the_encode(client, tmp_path, times=2)
    encoder = client.app.state.encoder_coordinator
    encode = encoder.transcode_fn

    def deleted_at_the_second(*args: object, **kwargs: object) -> bool:
        if len(encodes) == 1:
            mark_pending_deletion(_db_path(client), uuid_id)
        return encode(*args, **kwargs)

    monkeypatch.setattr(encoder, "transcode_fn", deleted_at_the_second)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert r.status_code == 410
    assert len(encodes) == 2


def test_an_in_place_edit_keeps_the_earlier_revision_in_the_headers(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    # `_inplace` tag writes commit the DB, then os.replace, and evict
    # nothing: the bytes may be newer than the header, never older.
    uuid_id, master = _add(client, tmp_path)
    before = _revision(client, uuid_id)

    def edit_in_place(track: object) -> None:
        _commit_row(client, uuid_id)
        staged = tmp_path / "staged.tmp"
        staged.write_bytes(b"retagged-bytes" * 30)
        staged.replace(master)

    calls = _on_row_read(monkeypatch, edit_in_place)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 200
    assert r.headers["X-Track-Revision"] == str(before)
    assert len(calls) == 1


def test_db_only_edits_after_the_row_read_do_not_retry(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    # Never compare `revision`; two quick PATCHes must not 404 a live track.
    uuid_id, master = _add(client, tmp_path)
    before = _revision(client, uuid_id)

    def two_edits(track: object) -> None:
        _commit_row(client, uuid_id)
        _commit_row(client, uuid_id)

    calls = _on_row_read(monkeypatch, two_edits)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 200
    assert r.content == master.read_bytes()
    assert r.headers["X-Track-Revision"] == str(before)
    assert len(calls) == 1


def test_a_second_relocation_during_the_retry_gives_up_without_a_third_attempt(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    uuid_id, first = _add(client, tmp_path)
    paths = [first, tmp_path / "second.mp3", tmp_path / "third.mp3"]
    calls: list[Track] = []

    def relocate_every_time(track: Track) -> None:
        calls.append(track)
        src, dst = paths[len(calls) - 1], paths[len(calls)]
        src.rename(dst)
        _commit_row(client, uuid_id, file_path=dst)
        src.write_bytes(b"not-this-track")

    monkeypatch.setattr(track_source, "_after_row_read", relocate_every_time)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 503
    assert r.json()["detail"] == "The track's file changed while it was being opened. Try again."
    assert len(calls) == 2
    assert all(f.closed for _, f in opened)
    assert str(tmp_path) not in r.text


# ── the opened file is closed on every error path ────────────────────────────


def test_a_database_error_in_the_post_open_re_read_closes_the_file(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    uuid_id, _ = _add(client, tmp_path)
    database = client.app.state.database
    real = type(database).is_pending_deletion
    broken = {"on": False}

    def flaky(self: Database, *args: object, **kwargs: object) -> bool:
        if broken["on"]:
            raise sqlite_error("database is locked")
        return real(self, *args, **kwargs)

    monkeypatch.setattr(type(database), "is_pending_deletion", flaky)
    _on_row_read(monkeypatch, lambda t: broken.update(on=True))

    response = client.get(f"/tracks/{uuid_id}/stream")

    assert response.status_code == 503
    assert response.json() == {"detail": database_busy_error().detail}
    assert len(opened) == 1
    assert opened[0][1].closed


# ── any open error is mapped, never a bare 500 ─────────────────────────────


@pytest.mark.parametrize(
    "error",
    [
        PermissionError(13, "Permission denied"),
        IsADirectoryError(21, "Is a directory"),
        OSError(24, "Too many open files"),
        OSError(5, "Input/output error"),
    ],
    ids=["EACCES", "EISDIR", "EMFILE", "EIO"],
)
def test_an_open_error_on_a_track_marked_meanwhile_answers_410(
    client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, error: OSError
) -> None:
    uuid_id, _ = _add(client, tmp_path)

    def failing(path: Path) -> NoReturn:
        mark_pending_deletion(_db_path(client), uuid_id)  # the deletion began
        raise error

    monkeypatch.setattr(track_source, "_open_source", failing)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 410
    assert r.json()["detail"]["error"] == "track_pending_deletion"
    assert str(tmp_path) not in r.text


# ── only proof of absence is "gone" ────────────────────────────────────────
#
# A passthrough open that finds no file (FNF / ENOTDIR) proves the master is
# missing: 404. Any other open error says nothing about the track: 503, the
# stream route's plain-string shape, so a client checking the track (GET
# /tracks/{uuid} → 200) keeps it. A transcoded stream opens the encoded
# *cache* file, whose absence proves only a prune: 503, never 404.

_TRANSIENT = [
    IsADirectoryError(21, "Is a directory"),
    OSError(24, "Too many open files"),
    OSError(5, "Input/output error"),
]
_TRANSIENT_IDS = ["EISDIR", "EMFILE", "EIO"]


@pytest.mark.parametrize("error", _TRANSIENT, ids=_TRANSIENT_IDS)
def test_an_open_error_on_a_live_track_answers_503_without_a_path(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    error: OSError,
) -> None:
    # A transient error is not proof of absence.
    uuid_id, _ = _add(client, tmp_path)

    def failing(path: Path) -> NoReturn:
        raise type(error)(error.errno, error.strerror, str(path))

    monkeypatch.setattr(track_source, "_open_source", failing)

    with caplog.at_level("DEBUG"):
        r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 503
    assert isinstance(r.json()["detail"], str)  # the legacy plain-string shape
    assert str(tmp_path) not in r.text
    assert str(tmp_path) not in caplog.text
    assert type(error).__name__ in caplog.text
    # The client classifies through the track check: the track is still there.
    assert client.get(f"/tracks/{uuid_id}").status_code == 200


@pytest.mark.parametrize(
    "error",
    [PermissionError(13, "Permission denied"), PermissionError(1, "Operation not permitted")],
    ids=["EACCES", "EPERM"],
)
def test_a_refused_open_on_a_live_track_says_the_permission_sentence(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    error: OSError,
) -> None:
    """A refusal of access is final, with the one sentence in the error shape and
    no path; the operator reads one line, and the generic warning is not written."""
    from app.core import permission_refusal

    monkeypatch.setattr(permission_refusal, "_named", permission_refusal.NamedPaths(limit=1000))
    uuid_id, _ = _add(client, tmp_path)

    def failing(path: Path) -> NoReturn:
        raise type(error)(error.errno, error.strerror, str(path))

    monkeypatch.setattr(track_source, "_open_source", failing)

    with caplog.at_level("DEBUG"):
        r = client.get(f"/tracks/{uuid_id}/stream")
        again = client.get(f"/tracks/{uuid_id}/stream")

    for answer in (r, again):
        assert answer.status_code == 503
        assert answer.json()["detail"] == {
            "error": "track_file_unreadable",
            "message": "The server doesn't have permission to read this music."
            " The server's admin needs to fix it.",
            "retryable": False,
        }
        assert str(tmp_path) not in answer.text
    lines = [
        rec.getMessage()
        for rec in caplog.records
        if rec.name == "uvicorn.error" and "Permission refused for user" in rec.getMessage()
    ]
    assert len(lines) == 1  # one line per path per start, however often it is met
    assert "the server tried to open the file for reading" in lines[0]
    assert f'the system answered "{error.strerror}"' in lines[0]
    assert 'on "(a path outside the music folder)"' in lines[0]  # never an absolute path
    assert str(tmp_path) not in caplog.text
    assert "track file could not be opened" not in caplog.text  # the generic warning
    # The client classifies through the track check: the track is still there.
    assert client.get(f"/tracks/{uuid_id}").status_code == 200


@pytest.mark.parametrize("look", ["is_symlink", "exists"])
def test_a_refusal_met_under_the_encoders_lock_says_the_permission_sentence(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    look: str,
) -> None:
    """A transcode that waited for the same key's lock finds access to the master
    revoked at the encoder's own look: the answer is the one sentence, no 500, and
    no tool started."""
    from app.core import permission_refusal

    monkeypatch.setattr(permission_refusal, "_named", permission_refusal.NamedPaths(limit=1000))
    calls: list[Path] = []
    coordinator = replace_app_encoder(client, transcode_fn=_fake_transcode(calls))
    uuid_id, master = _add(client, tmp_path)
    lock = coordinator._key_lock(uuid_id, "128")
    real = getattr(Path, look)

    def refused_while_the_lock_is_held(self: Path, *args: object, **kwargs: object) -> bool:
        if self == master and lock.locked():
            raise PermissionError(13, "Permission denied", str(self))
        return real(self, *args, **kwargs)

    monkeypatch.setattr(Path, look, refused_while_the_lock_is_held)

    with caplog.at_level("DEBUG"):
        r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert r.status_code == 503
    assert r.json()["detail"] == {
        "error": "track_file_unreadable",
        "message": "The server doesn't have permission to read this music."
        " The server's admin needs to fix it.",
        "retryable": False,
    }
    assert str(tmp_path) not in r.text
    assert calls == []
    lines = [
        rec.getMessage()
        for rec in caplog.records
        if rec.name == "uvicorn.error" and "Permission refused for user" in rec.getMessage()
    ]
    assert len(lines) == 1


@pytest.mark.parametrize(
    "error",
    [FileNotFoundError(2, "No such file or directory"), NotADirectoryError(20, "Not a directory")],
    ids=["ENOENT", "ENOTDIR"],
)
def test_a_passthrough_open_that_finds_no_file_answers_404(
    client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, error: OSError
) -> None:
    uuid_id, _ = _add(client, tmp_path)

    def failing(path: Path) -> NoReturn:
        raise type(error)(error.errno, error.strerror, str(path))

    monkeypatch.setattr(track_source, "_open_source", failing)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 404
    assert r.json()["detail"] == "The track's file is no longer available"
    assert str(tmp_path) not in r.text


def test_a_master_unlinked_before_the_passthrough_open_answers_404(
    client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    uuid_id, master = _add(client, tmp_path)
    real = track_source._open_source

    def unlink_then_open(path: Path) -> BinaryIO:
        Path(path).unlink()  # a real FileNotFoundError from the real open
        return real(path)

    monkeypatch.setattr(track_source, "_open_source", unlink_then_open)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 404
    assert not master.exists()


def test_an_open_error_on_a_track_tombstoned_meanwhile_answers_like_an_unknown_one(
    client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    uuid_id, _ = _add(client, tmp_path)

    def failing(path: Path) -> NoReturn:
        delete_track(client.app.state.admin_library, uuid_id)  # the deletion committed
        raise PermissionError(13, "Permission denied")

    monkeypatch.setattr(track_source, "_open_source", failing)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 404
    assert r.json() == _unknown_body(uuid_id, client)


def test_a_relocation_with_an_open_error_retries_once_and_serves_the_new_path(
    client: AppClient,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    opened: list[tuple[Path, BinaryIO]],
) -> None:
    original = b"the-real-master" * 40
    uuid_id, old_path = _add(client, tmp_path, data=original)
    new_path = tmp_path / "Artist" / "song.mp3"
    spy = track_source._open_source  # the `opened` recorder
    attempts: list[Path] = []

    def failing_first(path: Path) -> BinaryIO:
        attempts.append(Path(path))
        if len(attempts) == 1:
            new_path.parent.mkdir()
            old_path.rename(new_path)
            _commit_row(client, uuid_id, file_path=new_path)
            raise PermissionError(13, "Permission denied")
        return spy(path)

    monkeypatch.setattr(track_source, "_open_source", failing_first)

    r = client.get(f"/tracks/{uuid_id}/stream")

    assert r.status_code == 200
    assert r.content == original
    assert attempts == [old_path, new_path]


def test_a_pruned_cache_file_on_a_transcoded_stream_answers_503_not_404(
    client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls: list[Path] = []
    replace_app_encoder(client, transcode_fn=_fake_transcode(calls))
    uuid_id, master = _add(client, tmp_path)
    real = track_source._open_source
    pruned: list[Path] = []

    def prune_then_open(path: Path) -> BinaryIO:
        if Path(path) != master:
            pruned.append(Path(path))
            Path(path).unlink()  # the cache prune wins the race: a real FNF
        return real(path)

    monkeypatch.setattr(track_source, "_open_source", prune_then_open)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert len(calls) == 1 and len(pruned) == 1  # a transcoded open, not the master
    assert r.status_code == 503
    assert r.json()["detail"] == "The track's file could not be opened right now"
    assert str(tmp_path) not in r.text
    assert master.exists()
    assert client.get(f"/tracks/{uuid_id}").status_code == 200


# ── a master that is a symbolic link is not served ───────────────────────────


@pytest.mark.parametrize("quality", [None, "128"], ids=["original", "transcoded"])
def test_a_master_that_is_a_symbolic_link_answers_404_and_serves_nothing(
    client: AppClient, tmp_path: Path, opened: list[tuple[Path, BinaryIO]], quality: str | None
) -> None:
    """Imports refuse links; a master put in place by hand as a link to a real
    audio file is neither streamed nor downloaded, at the original or a preset."""
    calls: list[Path] = []
    replace_app_encoder(client, transcode_fn=_fake_transcode(calls))
    target = tmp_path / "elsewhere" / "real.mp3"
    target.parent.mkdir()
    target.write_bytes(b"someone-elses-audio" * 50)
    uuid_id, master = _add(client, tmp_path)
    master.unlink()
    master.symlink_to(target)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": quality} if quality else {})

    assert r.status_code == 404
    assert r.json() == {"detail": f"Source file for track {uuid_id} is no longer available"}
    assert str(tmp_path) not in r.text
    assert opened == []
    assert calls == []


@pytest.mark.parametrize("quality", [None, "128"], ids=["original", "transcoded"])
def test_a_master_under_a_linked_library_folder_still_streams(
    client: AppClient, tmp_path: Path, opened: list[tuple[Path, BinaryIO]], quality: str | None
) -> None:
    """Only the last component is checked: a library folder that is itself a
    link (or a mounted disk) keeps working."""
    calls: list[Path] = []
    replace_app_encoder(client, transcode_fn=_fake_transcode(calls))
    disk = tmp_path / "disk"
    disk.mkdir()
    folder = tmp_path / "library"
    folder.symlink_to(disk, target_is_directory=True)
    uuid_id, master = _add(client, folder)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": quality} if quality else {})

    assert r.status_code == 200
    if quality is None:
        assert r.content == master.read_bytes()
        assert [p for p, _ in opened] == [master]
    else:
        assert calls == [master]
        assert r.content == b"aac:" + master.read_bytes()[:32]


def test_a_cached_preset_is_not_served_once_the_master_is_a_link(
    client: AppClient, tmp_path: Path, opened: list[tuple[Path, BinaryIO]]
) -> None:
    """A preset cached while the master was a real file is not served after
    the master was replaced by hand with a link: the link check comes before
    the cache is consulted."""
    calls: list[Path] = []
    replace_app_encoder(client, transcode_fn=_fake_transcode(calls))
    target = tmp_path / "elsewhere" / "real.mp3"
    target.parent.mkdir()
    target.write_bytes(b"someone-elses-audio" * 50)
    uuid_id, master = _add(client, tmp_path)
    first = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})
    assert first.status_code == 200 and calls == [master]  # the preset is now cached
    master.unlink()
    master.symlink_to(target)

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert r.status_code == 404
    assert r.json() == {"detail": f"Source file for track {uuid_id} is no longer available"}
    assert calls == [master]  # no new encode either


def test_a_master_under_a_linked_library_folder_is_still_served_from_the_cache(
    client: AppClient, tmp_path: Path, opened: list[tuple[Path, BinaryIO]]
) -> None:
    calls: list[Path] = []
    replace_app_encoder(client, transcode_fn=_fake_transcode(calls))
    disk = tmp_path / "disk"
    disk.mkdir()
    folder = tmp_path / "library"
    folder.symlink_to(disk, target_is_directory=True)
    uuid_id, master = _add(client, folder)
    first = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})
    assert first.status_code == 200

    r = client.get(f"/tracks/{uuid_id}/stream", params={"quality": "128"})

    assert r.status_code == 200
    assert r.content == first.content == b"aac:" + master.read_bytes()[:32]
    assert calls == [master]  # the second answer came from the cache


# ── one name per meaning ───────────────────────────────────────────────────


def test_the_stream_refusal_does_not_share_the_mutator_exceptions_name() -> None:
    from app.database.errors import TrackPendingDeletion as MutatorRefusal

    assert not hasattr(track_source, "TrackPendingDeletion")
    assert track_source.StreamTrackPendingDeletion is not MutatorRefusal
    assert issubclass(track_source.StreamTrackPendingDeletion, track_source.TrackSourceError)

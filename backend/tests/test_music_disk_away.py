"""A start of the server while the disk with the music is not mounted: the music
folder is then an empty mount point. Nothing in it is made, judged or given up, and
the next start with the disk goes on where the last one stopped."""

import logging
import os
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
from types import ModuleType, SimpleNamespace
from typing import NoReturn
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient
from httpx import Response

from app.database import Database, DatabaseContext
from app.services import audio_identity, disk_marks, metadata
from app.services.disk_marks import MARK_FILE, MARK_KEY, disk_mark_problem
from tests.cli_fixtures import cli_settings, run_cli
from tests.conftest import ConfigureApp, bearer, log_in
from tests.identity_worker_fixtures import add_track, sql
from tests.owned_database import add_test_user
from tests.rows import must
from tests.schema_fixtures import INIT_SQL
from tests.test_upload_recovery import assert_imported_once
from tests.test_worker_teardown import ALL_ON
from tests.upload_commit_fixtures import FakeArt, FakeExact, journal, ready_item, reservations
from tests.upload_recovery_fixtures import World, png
from tests.upload_validation_fixtures import item_row, stage_item

ITEM = "/tracks/uploads/items/7a1f0d2e-1b2c-4d3e-8f4a-5b6c7d8e9f01"
TRACK = "/tracks/7a1f0d2e-1b2c-4d3e-8f4a-5b6c7d8e9f01"
DISK_AWAY = {
    "error": "music_disk_away",
    "message": "The server's music disk is not there. The server's admin needs to connect it"
    " and start the server again.",
}


@pytest.fixture
def server(
    configure_app: ConfigureApp, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> SimpleNamespace:
    """A server that ran once with its music disk, and stopped. No start runs a tool."""
    monkeypatch.setattr(audio_identity, "_tool_versions_cache", "ffmpeg test")
    monkeypatch.setattr(audio_identity, "compute_exact", FakeExact())
    monkeypatch.setattr(metadata, "extract_cover_art_bytes", FakeArt(png()))

    def app(**env: str) -> ModuleType:
        return configure_app(encoders=(), env=env)

    main = app()
    with TestClient(main.app):
        state = main.app.state
        path, owner = state.database.context.database_path, state.admin_user_id
        root = state.admin_library.root
    db = Database(DatabaseContext(database_path=path, init_sql_path=INIT_SQL))
    music = tmp_path / "music"
    return SimpleNamespace(
        app=app, db=db, owner=owner, root=root, music=music, world=World(db, music)
    )


@contextmanager
def _disk_away(music: Path) -> Iterator[None]:
    aside = music.parent / "aside"
    music.rename(aside)
    music.mkdir()
    yield
    music.rmdir()  # only an empty folder can be removed: nothing was made in it
    aside.rename(music)


def _start(server: SimpleNamespace, **env: str) -> None:
    with TestClient(server.app(**env).app):
        pass


def _finds_the_disk(server: SimpleNamespace, **env: str) -> bool:
    main = server.app(**env)
    with TestClient(main.app):
        return main.app.state.music_disk_there


def _crashed_import(server: SimpleNamespace, point: str) -> dict:
    staged = ready_item(server.db, server.music / ".uploads", owner_id=server.owner)
    return server.world.crash_at(point, server.world.commit(staged))


def _errors(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.levelno == logging.ERROR]


# ── what waits goes on once the disk is back ────────────────────────────────


@pytest.mark.parametrize("linked", [False, True])
@pytest.mark.parametrize("point", ["before_link", "after_work_unlink"])
def test_an_import_waits_for_the_music_disk_and_is_finished_once_it_is_back(
    server: SimpleNamespace, point: str, linked: bool
) -> None:
    """Also when the library folder is a link to another folder."""
    if linked:
        (server.music / "real-library").mkdir()
        server.root.symlink_to(server.music / "real-library", target_is_directory=True)
    commit = _crashed_import(server, point)
    before = (journal(server.db, commit), item_row(server.db, commit))

    with _disk_away(server.music):
        _start(server, **ALL_ON)
        assert (journal(server.db, commit), item_row(server.db, commit)) == before

    _start(server)

    assert_imported_once(server.world, commit, before[0]["final_path"])


@pytest.mark.parametrize("state", ["validating", "review_ready", "cancelled"])
def test_an_upload_waits_for_the_music_disk_and_counts_toward_the_limit(
    server: SimpleNamespace, state: str
) -> None:
    staged = stage_item(server.db, server.music / ".uploads", owner_id=server.owner, state=state)
    before = (item_row(server.db, staged), reservations(server.db, server.owner))
    assert [row["purpose"] for row in before[1]] == ["upload_source"]

    with _disk_away(server.music):
        _start(server, **ALL_ON)
        assert (item_row(server.db, staged), reservations(server.db, server.owner)) == before

    assert staged["source"].is_file()
    if state != "cancelled":  # the first start with the disk clears an ended upload
        _start(server)
        assert (item_row(server.db, staged), reservations(server.db, server.owner)) == before
        assert staged["source"].is_file()


def test_an_import_whose_file_alone_is_gone_fails(server: SimpleNamespace) -> None:
    commit = _crashed_import(server, "after_work_unlink")
    os.unlink(journal(server.db, commit)["final_path"])

    _start(server)

    item = item_row(server.db, commit)
    assert (item["state"], item["error_code"]) == ("review_ready", "upload_commit_failed")
    assert sql(server.db, "SELECT uuid_id FROM tracks") == []


def test_conversions_and_the_deletion_of_a_user_wait_for_the_music_disk(
    server: SimpleNamespace,
) -> None:
    server.root.mkdir()
    for status in ("queued", "running"):
        master = server.root / f"{status}.flac"
        master.write_bytes(b"audio")
        track = add_track(server.db, master, owner_id=server.owner)
        sql(
            server.db,
            "INSERT INTO conversion_jobs (uuid_id, target_codec, target_container, status,"
            " owner_id) VALUES (?, 'flac', 'flac', ?, ?)",
            (track, status, server.owner),
        )
    leaving = add_test_user(server.db, "sam")
    server.db.mark_user_deleting(leaving, 1)

    with _disk_away(server.music):
        _start(server, **ALL_ON)
        jobs = sql(server.db, "SELECT DISTINCT status FROM conversion_jobs")
        assert jobs == [{"status": "queued"}]  # a stop queues a running one again
        assert must(server.db.get_user(leaving))["deleting_at"] == 1


# ── the server without the disk ─────────────────────────────────────────────


def test_no_worker_that_touches_the_music_folder_runs_without_the_disk(
    server: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    started: list[str] = []
    with _disk_away(server.music):
        main = server.app(**ALL_ON)
        for owner, name in (
            (main.EncoderCoordinator, "startup"),
            (main.ConversionOrchestrator, "resume_queued"),
        ):
            monkeypatch.setattr(owner, name, lambda _self, name=name: started.append(name))
        with TestClient(main.app):
            state = main.app.state
            running = {name for name, _ in main._BACKGROUND_WORKERS if getattr(state, name)}
            assert running == {"waiting_work", "work_pool_clock", "work_monitor", "lastfm_sender"}
            assert state.file_watcher is None and state.user_file_watcher is None
    assert started == []


def test_a_change_below_the_music_folder_is_refused_and_reading_is_not(
    server: SimpleNamespace,
) -> None:
    with _disk_away(server.music), TestClient(server.app().app) as client:
        client.headers.update(bearer(log_in(client)["token"]))
        for method, url in (
            ("POST", "/tracks/uploads"),
            ("PUT", f"{ITEM}/content"),
            ("POST", f"{ITEM}/retry"),
            ("POST", f"{ITEM}/commit"),
            ("POST", f"{ITEM}/resolve-duplicate"),
            ("DELETE", ITEM),
            ("PATCH", TRACK),
            ("POST", "/tracks/batch-edit"),
            ("POST", "/jobs"),
        ):
            answer = client.request(method, url)
            assert answer.status_code == 503, url
            assert answer.json()["detail"] == {**DISK_AWAY, "retryable": False}, url
        for url in ("/tracks/uploads", "/tracks/uploads/usage", "/jobs", "/changes"):
            assert client.get(url).status_code == 200, url


def test_no_account_is_made_without_the_music_disk(server: SimpleNamespace) -> None:
    (server.music / "sam").mkdir()  # nobody's folder: a new "sam" must not get it
    new = {"username": "sam", "password": "correct horse battery"}

    with _disk_away(server.music), TestClient(server.app().app) as client:
        answer = client.post("/auth/register", json=new)
        assert answer.status_code == 503
        assert answer.json()["detail"] == {**DISK_AWAY, "retryable": False}

    assert server.db.get_user_by_username_key("sam") is None


@pytest.mark.parametrize("quality", ["original", "128"])
def test_a_song_without_a_prepared_copy_waits_for_the_music_disk(
    server: SimpleNamespace, tmp_path: Path, quality: str
) -> None:
    server.root.mkdir()
    songs = {}
    for name in ("song", "prepared", "lost"):
        master = server.root / f"{name}.flac"
        master.write_bytes(b"audio")
        songs[name] = add_track(server.db, master, owner_id=server.owner)
    (server.root / "lost.flac").unlink()

    def stream(client: TestClient, track: str, asked: str) -> Response:
        return client.get(f"/tracks/{track}/stream", params={"quality": asked})

    with TestClient(server.app().app) as client:
        client.headers.update(bearer(log_in(client)["token"]))
        assert stream(client, songs["lost"], quality).status_code == 404

    main = server.app()
    with _disk_away(server.music), TestClient(main.app) as client:
        client.headers.update(bearer(log_in(client)["token"]))
        encoded = tmp_path / "encoded.m4a"
        encoded.write_bytes(b"prepared copy")
        main.app.state.encoded_cache.insert(songs["prepared"], "128", encoded)

        answer = stream(client, songs["song"], quality)
        assert answer.status_code == 503
        assert answer.json()["detail"] == {**DISK_AWAY, "retryable": True}
        played = stream(client, songs["prepared"], "128")
        assert (played.status_code, played.content) == (200, b"prepared copy")
        assert stream(client, str(uuid4()), quality).status_code == 404


# ── the sign that the disk is there ─────────────────────────────────────────


def _drop_the_marks(server: SimpleNamespace) -> None:
    sql(server.db, "DELETE FROM app_settings WHERE key = ?", (MARK_KEY,))
    (server.music / MARK_FILE).unlink()


def _problem(server: SimpleNamespace) -> str | None:
    return disk_mark_problem(server.db, server.music, server.music.parent / "import-users")


def test_the_first_start_marks_the_music_folder_and_later_ones_keep_the_mark(
    server: SimpleNamespace,
) -> None:
    mark = server.db.read_setting(MARK_KEY)
    assert (server.music / MARK_FILE).read_text() == mark
    assert _problem(server) is None

    assert _finds_the_disk(server)

    assert (server.music / MARK_FILE).read_text() == mark == server.db.read_setting(MARK_KEY)


def test_a_new_database_marks_a_folder_anew(server: SimpleNamespace) -> None:
    old = server.db.read_setting(MARK_KEY)
    sql(server.db, "DELETE FROM app_settings WHERE key = ?", (MARK_KEY,))

    assert _finds_the_disk(server)

    assert server.db.read_setting(MARK_KEY) != old
    assert _problem(server) is None


def test_a_mark_that_cannot_be_written_does_not_stop_the_work(
    server: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    _drop_the_marks(server)

    def fails(_path: Path) -> NoReturn:
        raise OSError("not flushed")

    with monkeypatch.context() as patch:
        patch.setattr(disk_marks, "fsync_file", fails)
        assert _finds_the_disk(server)
        assert server.db.read_setting(MARK_KEY) is None

    assert _finds_the_disk(server)
    assert _problem(server) is None


def test_an_import_folder_that_cannot_be_marked_leaves_the_music_folder_protected(
    server: SimpleNamespace, monkeypatch: pytest.MonkeyPatch
) -> None:
    _drop_the_marks(server)
    write = disk_marks._write_file

    def fails_for_imports(path: Path, value: str) -> None:
        if path.parent.name == "import-users":
            raise OSError("read-only")
        write(path, value)

    monkeypatch.setattr(disk_marks, "_write_file", fails_for_imports)
    assert _finds_the_disk(server)

    with _disk_away(server.music):
        assert not _finds_the_disk(server)


def test_only_the_mark_in_the_music_folder_counts(server: SimpleNamespace) -> None:
    (server.music.parent / "import-users" / MARK_FILE).unlink()

    assert _finds_the_disk(server)
    assert "import folder" in must(_problem(server))


def test_a_missing_music_folder_is_not_made(server: SimpleNamespace) -> None:
    server.music.rename(server.music.parent / "aside")

    assert not _finds_the_disk(server)

    assert not server.music.exists()


def test_another_folder_is_used_once_the_command_in_the_log_ran(
    server: SimpleNamespace, tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (server.music / MARK_FILE).write_text("0" * 32)

    assert not _finds_the_disk(server)
    away, no_deletion = _errors(caplog)
    assert away.startswith("The music disk is not there")
    assert no_deletion.startswith("Account deletion is stopped")
    for line in (away, no_deletion):
        assert "run `library write-marks`" in line
        assert str(server.music) not in line

    caplog.clear()
    assert run_cli(cli_settings(tmp_path), tmp_path, "library", "write-marks").code == 0
    assert _finds_the_disk(server)
    assert _errors(caplog) == []


def test_marking_that_fails_at_the_import_folder_leaves_the_music_disk_accepted(
    server: SimpleNamespace, tmp_path: Path
) -> None:
    import_mark = tmp_path / "import-users" / MARK_FILE
    import_mark.unlink()
    import_mark.mkdir()

    assert run_cli(cli_settings(tmp_path), tmp_path, "library", "write-marks").code == 1

    assert _finds_the_disk(server)


def test_a_new_disk_without_an_import_folder_is_used_after_a_start_and_the_command(
    server: SimpleNamespace, tmp_path: Path
) -> None:
    """The README's steps for a moved library, on a copy that left the mark file out."""
    music, imports = tmp_path / "new" / "music", tmp_path / "new" / "import-users"
    music.mkdir(parents=True)
    env = {"MUSIC_LIBRARY_DIR": str(music), "USER_IMPORT_DIR": str(imports)}
    settings = cli_settings(tmp_path, music_library_dir=music, user_import_dir=imports)

    assert not _finds_the_disk(server, **env)
    marked = run_cli(settings, tmp_path, "library", "write-marks")

    assert marked.code == 0, marked.err
    assert _finds_the_disk(server, **env)
    assert disk_mark_problem(server.db, music, imports) is None


def test_a_music_folder_that_is_a_link_is_accepted(server: SimpleNamespace) -> None:
    real = server.music.parent / "disk"
    server.music.rename(real)
    server.music.symlink_to(real, target_is_directory=True)

    assert _finds_the_disk(server)

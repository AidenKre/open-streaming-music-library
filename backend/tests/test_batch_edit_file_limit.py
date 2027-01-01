"""Which batch edits are answered with their result, by the number of tracks and whether
the files are written, and what a batch over the limit leaves free while it runs."""

from pathlib import Path

import httpx
import pytest

from app.models.track import Track
from tests.conftest import AppClient, OpenAppClient
from tests.rows import track_of
from tests.test_batch_edit_jobs import JobRig
from tests.test_batch_edit_turns import ONE_SLOT, TurnRig
from tests.upload_test_fixtures import second_user


def _files(jobs: JobRig, count: int, album: str) -> list[Track]:
    return [jobs.add_file(f"{album} {n}", album=album) for n in range(count)]


def test_files_are_written_within_the_request_for_20_tracks_and_in_the_background_for_21(
    app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    jobs = JobRig(app_client, tmp_path, monkeypatch, inline_limit=None)
    rows_only = [jobs.add(f"Creep {n}", album="Pablo Honey") for n in range(200)]
    twenty = _files(jobs, 20, "Kid A")
    twenty_one = _files(jobs, 21, "Amnesiac")

    database_only = jobs.post(jobs.body(rows_only, genre="Rock"))
    assert (database_only.status_code, database_only.json()["changed_count"]) == (200, 200)
    with_files = jobs.post(jobs.file_body(twenty, genre="Rock"))
    assert (with_files.status_code, with_files.json()["changed_count"]) == (200, 20)

    body = jobs.file_body(twenty_one, genre="Rock")
    jobs.accept(body)

    assert jobs.status(body) == {
        "batch_id": body["batch_id"],
        "status": "waiting",
        "track_count": 21,
        "tracks_prepared": 0,
        "result": None,
    }
    assert jobs.genres(twenty_one) == [None] * 21


def _sams_track(jobs: JobRig) -> tuple[Track, dict]:
    """A track of another account with its file, and the headers that sign that account in."""
    sam, headers = second_user(jobs.client)
    track = track_of(
        jobs.music / "sam" / "Muse" / "Absolution" / "Hysteria.flac",
        "Hysteria",
        artist="Muse",
        album="Absolution",
        write=b"Hysteria|{}",
    )
    assert jobs.db.add_track(track, owner_id=sam)
    return jobs.track(track.uuid_id, sam), headers


def test_another_person_saves_a_file_on_a_one_slot_server_while_21_files_are_written(
    open_app_client: OpenAppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    with open_app_client(env=ONE_SLOT) as client:
        jobs = TurnRig(client, tmp_path, monkeypatch, inline_limit=None)
        album = _files(jobs, 21, "Amnesiac")
        sams, headers = _sams_track(jobs)
        edit = {"base_revision": sams.revision, "genre": "Pop", "write_mode": "db_and_master"}
        body = jobs.file_body(album, genre="Rock")
        answers: list[tuple[httpx.Response, str]] = []

        def during_the_first_copy(_source: Path) -> None:
            if len(jobs.writer.sources) == 1:
                answer = client.patch(f"/tracks/{sams.uuid_id}", json=edit, headers=headers)
                answers.append((answer, jobs.status(body)["status"]))

        jobs.during_each_copy(during_the_first_copy)
        jobs.accept(body)

        assert jobs.worker.process_one() == "done"

        [(answer, batch_then)] = answers
        assert (answer.status_code, batch_then) == (200, "running"), answer.text
        assert answer.json()["master_written"] is True
        assert jobs.status(body)["status"] == "saved"
        assert [jobs.tags(t)["genre"] for t in album] == ["Rock"] * 21

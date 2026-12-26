"""The answer to an edit of one track while an earlier file operation on it is
one that only the server's next start finishes."""

from pathlib import Path

from app.database.track_writes import JournalRow
from app.models import Track, TrackMetaData
from tests.conftest import AppClient


def test_an_edit_of_a_file_that_waits_for_the_next_start_says_so(
    app_client: AppClient, tmp_path: Path
) -> None:
    master = tmp_path / "music" / "admin" / "Old" / "song.m4a"
    master.parent.mkdir(parents=True)
    master.write_bytes(b"master")
    track = Track(
        file_path=master,
        metadata=TrackMetaData(
            codec="aac",
            duration=1.0,
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
            title="T",
            artist="Old",
        ),
    )
    state = app_client.app.state
    library = state.admin_library
    assert state.database.add_track(track, owner_id=library.owner_id)
    job_id = library.insert_conversion_job(track.uuid_id, "aac", "m4a", 192, base_revision=1)
    assert library.mark_conversion_job_failed(job_id, "The swap failed.")
    staging = state.conversion_orchestrator.staging_dir
    staging.mkdir(parents=True, exist_ok=True)
    staged = staging / f"{track.uuid_id}.{job_id}.tagged.m4a"
    staged.write_bytes(b"converted")
    library.insert_journal_entries(
        [
            JournalRow(
                "convert",
                track.uuid_id,
                old_path=str(master),
                temp_path=str(staged),
                conversion_job_id=job_id,
            )
        ]
    )

    r = app_client.patch(
        f"/tracks/{track.uuid_id}",
        json={"base_revision": 1, "write_mode": "db_and_master", "title": "New"},
    )

    assert r.status_code == 500
    assert r.json()["detail"] == {
        "error": "master_write_failed",
        "message": "The server could not finish an earlier change to this track's file. "
        "It checks this track at its next start. Nothing was changed.",
        "retryable": True,
    }
    assert master.read_bytes() == b"master"

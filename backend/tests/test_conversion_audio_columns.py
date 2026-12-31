"""What a finished conversion says of its new file on the track's row."""

from pathlib import Path

import pytest

from app.database.track_writes import AudioColumns
from app.models import TrackMetaData
from app.services import conversion
from tests.conversion_fixtures import _run_submitted
from tests.rows import must
from tests.sqlite_helpers import sql_exec
from tests.test_conversion_error_paths import _stubbed_job


def test_a_conversion_keeps_the_tracks_length_and_forgets_its_bit_depth(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, _orch, coordinator, source, job_id = _stubbed_job(tmp_path, monkeypatch)
    uuid_id = must(db.get_conversion_job(job_id))["uuid_id"]
    sql_exec(db, "UPDATE tracks SET bits_per_sample = 24 WHERE uuid_id = ?", (uuid_id,))
    read = TrackMetaData(
        codec="aac", duration=9.0, bitrate_kbps=192.0, sample_rate_hz=48000, channels=1
    )
    monkeypatch.setattr(conversion, "build_track_metadata", lambda raw: read)

    _run_submitted(coordinator)

    assert must(db.get_conversion_job(job_id))["status"] == "done"
    track = must(db.get_track_by_uuid(uuid_id))
    meta = track.metadata
    assert (meta.codec, meta.bitrate_kbps) == ("aac", 192.0)
    assert (meta.sample_rate_hz, meta.channels) == (48000, 1)
    assert (meta.duration, track.bits_per_sample) == (0.3, None)
    # The length of the new file is left out where the file is read.
    probed = conversion._probe_intrinsic_fields(source.with_suffix(".m4a"), "aac")
    assert probed == AudioColumns("aac", 192.0, 48000, 1)

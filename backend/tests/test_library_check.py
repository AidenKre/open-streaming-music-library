"""``check_library`` called directly: what it does when the shared reach is missing a user."""

import io
import os
from pathlib import Path

import pytest

from app.services.library_check import ReportOutput, TrackReach, check_library
from tests.cli_fixtures import add_track, add_user, cli_settings, open_server_database
from tests.rows import must

LUCKY = "Radiohead/OK Computer/01 Lucky.flac"


def test_a_user_missing_from_the_reach_gets_no_unused_list_and_is_not_checked_in_full(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # The user's folder could not be listed when the reach was made, so the reach
    # has no entry for them: what other tracks reach is unknown, not nothing.
    monkeypatch.chdir(tmp_path)
    settings = cli_settings(tmp_path)
    db = open_server_database(settings)
    add_user(db, "admin", master=True)
    sam = add_user(db, "Sam")
    alex = add_user(db, "Alex")
    add_track(db, settings, alex)
    lucky = settings.music_library_dir / "Alex" / LUCKY
    second = settings.music_library_dir / "Sam" / "Lucky again.flac"
    second.parent.mkdir(parents=True, exist_ok=True)
    os.link(lucky, second)

    out = io.StringIO()
    in_full = check_library(
        db,
        settings,
        must(db.get_user(sam)),
        ReportOutput(out),
        TrackReach(set(), frozenset()),
        now=4_000_000_000,  # every file is old
    )

    assert "\tunused\t" not in out.getvalue(), out.getvalue()
    assert "Sam: files no track uses: not checked;" in out.getvalue()
    assert in_full is False

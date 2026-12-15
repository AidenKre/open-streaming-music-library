"""A shutdown ends the cover extraction of an upload commit (the organizer's
import does the same through ``metadata.probes_killed_by``).

The commit worker reads the work copy's embedded art, and the publisher it
hands over to reads the final file's art again when the art row vanished. Both
run on the commit worker's thread; shutdown asks the worker to stop and closes
its kill registry. Each extraction runs registered in that registry, so the
close ends it instead of waiting out its own bound.

The real ``metadata.extract_cover_art_bytes`` runs on the path it is given; its
tool runner is a stand-in that answers what ffmpeg would: the picture for a
run in an open registry, a killed exit for a run registered in a closed one
(what the registry does to a process registered after its close).
"""

import json
import signal
from pathlib import Path

import pytest

from app.database import ANY_OWNER
from app.services import metadata
from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from app.services.ffmpeg_runner import CaptureResult, FfmpegProcessRegistry, ToolOptions
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.rows import must
from tests.upload_commit_fixtures import (
    FakeArt,
    FakeCoverArt,
    FakeProbe,
    accept,
    journal,
    make_commit_worker,
    ready_item,
)
from tests.upload_publish_fixtures import make_publisher
from tests.upload_recovery_fixtures import png
from tests.upload_validation_fixtures import detected


class _ToolRecorder:
    """``run_capture`` stand-in for the cover extraction: records each request
    and answers the 16x16 picture, or a killed exit when the run's registry is closed."""

    def __init__(self) -> None:
        self.calls: list[dict] = []

    def __call__(
        self, cmd: list[str], *, timeout_s: float, max_stdout_bytes: int, options: ToolOptions
    ) -> CaptureResult:
        self.calls.append({"cmd": cmd, "options": options})
        if options.registry is not None and options.registry.closed:
            return CaptureResult(returncode=-signal.SIGKILL, stdout=b"", stderr="")
        return CaptureResult(returncode=0, stdout=png(color="red"), stderr="")


@pytest.fixture
def tool(monkeypatch: pytest.MonkeyPatch) -> _ToolRecorder:
    recorder = _ToolRecorder()
    monkeypatch.setattr(metadata, "run_capture", recorder)
    return recorder


def _assert_one_request(
    tool: _ToolRecorder, path: Path | str, registry: FfmpegProcessRegistry
) -> None:
    [call] = tool.calls
    cmd = call["cmd"]
    assert cmd[cmd.index("-i") + 1] == str(path)
    assert cmd[cmd.index("-f") + 1] == "flac"  # the demuxer the extraction was asked for
    assert call["options"].registry is registry
    assert call["options"].job_id is not None  # registered, so the close reaches it


def _extract(path: Path, input_format: str | None = None) -> bytes | None:
    return metadata.extract_cover_art_bytes(path, input_format=input_format)


def _with_art() -> FakeProbe:
    meta = detected()
    meta["has_album_art"] = True
    return FakeProbe(meta)


def _commit(db: OwnedTestDatabase, music: Path) -> dict:
    return accept(db, ready_item(db, music / ".uploads"))


# --- the commit worker's art step ----------------------------------------------------------------


def _commit_run(
    db: OwnedTestDatabase, music: Path, *, shutdown: bool
) -> tuple[object, FakeCoverArt, FfmpegProcessRegistry]:
    registry = FfmpegProcessRegistry()
    covers = FakeCoverArt()
    worker = None

    def extract(path: Path, input_format: str | None = None) -> bytes | None:
        if shutdown:  # the shutdown arrives while the art is being read
            must(worker).request_stop()
            registry.close()
        return _extract(path, input_format=input_format)

    worker = make_commit_worker(
        db, music, registry=registry, probe=_with_art(), art=extract, cover_art=covers
    )
    return worker.process_one(), covers, registry


def test_without_a_shutdown_the_commit_reads_the_cover(
    db: OwnedTestDatabase, music: Path, tool: _ToolRecorder
) -> None:
    commit = _commit(db, music)

    outcome, covers, registry = _commit_run(db, music, shutdown=False)

    assert outcome == "prepared"
    assert len(covers.calls) == 1  # the rig's file really has a cover
    assert journal(db, commit)["cover_art_id"] is not None
    _assert_one_request(tool, commit["work"], registry)


def test_a_shutdown_ends_the_commits_cover_extraction(
    db: OwnedTestDatabase, music: Path, tool: _ToolRecorder
) -> None:
    commit = _commit(db, music)

    outcome, covers, registry = _commit_run(db, music, shutdown=True)

    assert outcome == "interrupted"
    assert covers.calls == []  # the extraction was killed: no picture came back
    assert journal(db, commit)["state"] == "committing"  # given back, not prepared without its art
    _assert_one_request(tool, commit["work"], registry)


# --- the publisher's re-registration of art that vanished ----------------------------------------


def _publish_run(
    db: OwnedTestDatabase, music: Path, tmp_path: Path, *, shutdown: bool
) -> tuple[object, dict, dict, FfmpegProcessRegistry]:
    manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
    commit = _commit(db, music)
    registry = FfmpegProcessRegistry()
    worker = None
    publisher = make_publisher(db, music, cover_art=manager, extract_art=_extract)

    def after_prepared(prepared: dict) -> str:
        sql(db, "DELETE FROM cover_arts WHERE id = ?", (journal(db, commit)["cover_art_id"],))
        if shutdown:  # the shutdown arrives before the publisher reads the art again
            must(worker).request_stop()
            registry.close()
        return publisher(prepared)

    worker = make_commit_worker(
        db,
        music,
        registry=registry,
        probe=_with_art(),
        art=FakeArt(png(color="red")),
        cover_art=manager,
        after_prepared=after_prepared,
    )
    outcome = worker.process_one()
    [row] = sql(
        db,
        "SELECT has_album_art, cover_art_id FROM trackmetadata WHERE uuid_id = ?",
        (commit["track"],),
    )
    return outcome, commit, row, registry


def test_without_a_shutdown_the_publisher_reads_the_cover_again(
    db: OwnedTestDatabase, music: Path, tmp_path: Path, tool: _ToolRecorder
) -> None:
    outcome, commit, row, registry = _publish_run(db, music, tmp_path, shutdown=False)

    assert outcome == "imported"
    assert row["cover_art_id"] is not None  # the rig's file really has a cover
    _assert_one_request(tool, journal(db, commit)["final_path"], registry)


def test_a_shutdown_ends_the_publishers_cover_extraction(
    db: OwnedTestDatabase, music: Path, tmp_path: Path, tool: _ToolRecorder
) -> None:
    outcome, commit, row, registry = _publish_run(db, music, tmp_path, shutdown=True)

    assert outcome == "imported"
    # Killed: published without its cover, still marked as having one, so the
    # next start's cover backfill reads it again.
    assert (row["has_album_art"], row["cover_art_id"]) == (1, None)
    missing = db.get_tracks_missing_cover_art(owner_id=ANY_OWNER)
    assert commit["track"] in {t.uuid_id for t in missing}
    assert json.loads(journal(db, commit)["final_metadata"])["has_album_art"] is True
    _assert_one_request(tool, journal(db, commit)["final_path"], registry)

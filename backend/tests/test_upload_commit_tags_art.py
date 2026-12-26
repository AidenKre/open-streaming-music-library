"""The prepare step's tag write and the digest check after it. A commit may
write tags using the shared metadata writer, and extracts and registers
embedded artwork through the existing CoverArtManager
(`add_album_art_with_status` reports `was_created`), persists the resulting
cover_art_id plus newly-created/shared ownership in the journal, and references
it in the final metadata. It re-verifies the exact audio digest of the
prepared work file against the staged identity: a tag write must not change
audio. On a mismatch it keeps the new digest, sets the fingerprint to
recompute and logs an anomaly; this is not a commit failure. Writing tags
works on a copy of the staged source: the user's original selected file is
never modified. A staged row with a malformed print never reaches the
insert."""

import json
from pathlib import Path

import pytest

from app.services import audio_identity, metadata
from app.services.audio_identity import AudioIdentity, ExactAudioHash, ExactUnavailable
from app.services.cover_art_manager import CoverArtAddResult
from app.services.ffmpeg_runner import ToolOptions
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.tool_call_capture import bound_to
from tests.upload_commit_fixtures import (
    FakeArt,
    FakeCoverArt,
    FakeExact,
    FakeProbe,
    FakeTagWriter,
    accept,
    journal,
    make_commit_worker,
    ready_item,
    sha,
)
from tests.upload_publish_fixtures import art_meta as _art_meta
from tests.upload_validation_fixtures import DEAD_BOOT, detected


def _ready(db: OwnedTestDatabase, music: Path, **kwargs: object) -> dict:
    return ready_item(db, music / ".uploads", **kwargs)


# ── tag write on the work copy ──────────────────────────────────────────────


def test_write_tags_writes_the_reviewed_fields_into_the_work_copy(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(
        db,
        _ready(db, music, content=b"audio-A"),
        write_tags=True,
        edits={"title": "New", "album": None, "year": 1997},
    )
    writer = FakeTagWriter()
    before = sha(commit["source"])

    assert make_commit_worker(db, music, tag_writer=writer).process_one() == "prepared"

    [call] = writer.calls
    assert (call["source"], call["dest"]) == (commit["source"], commit["work"])
    assert call["tags"] == {"title": "New", "album": None, "date": "1997"}
    assert sha(commit["source"]) == before
    assert json.loads(journal(db, commit)["final_metadata"])["title"] == "New"


def test_without_write_tags_the_tag_writer_never_runs(db: OwnedTestDatabase, music: Path) -> None:
    commit = accept(db, _ready(db, music), edits={"title": "New"}, write_tags=False)
    writer = FakeTagWriter()

    make_commit_worker(db, music, tag_writer=writer).process_one()

    assert writer.calls == []
    assert commit["work"].read_bytes() == commit["content"]


def test_write_tags_with_nothing_to_write_is_a_plain_copy(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, _ready(db, music), edits={}, write_tags=True)
    writer = FakeTagWriter()

    assert make_commit_worker(db, music, tag_writer=writer).process_one() == "prepared"

    assert writer.calls == []
    assert commit["work"].read_bytes() == commit["content"]


def test_a_tag_write_reserves_room_for_its_output(db: OwnedTestDatabase, music: Path) -> None:
    commit = accept(
        db, _ready(db, music, content=b"x" * 1000), write_tags=True, edits={"title": "New"}
    )

    make_commit_worker(db, music).process_one()

    [row] = sql(
        db,
        "SELECT bytes, lease_boot_id FROM storage_reservations WHERE purpose = 'upload_work'"
        " AND subject_ref = ?",
        (commit["op"],),
    )
    assert row["bytes"] > 1000 and row["lease_boot_id"] is None


def test_a_real_tag_write_changes_only_the_work_copy_and_keeps_the_audio(
    db: OwnedTestDatabase, music: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    original = tmp_path / "user" / "song.flac"  # the user's selected file, as the client read it
    original.parent.mkdir()
    content = b'{"audio": "tone", "tags": {"title": "Orig", "album": "Orig album"}}'
    original.write_bytes(content)
    exact_by_audio = {"tone": ExactAudioHash("pcm_sha256", "a" * 64, 44100, 2, 16)}
    meta = detected(codec="flac", duration_s=1.0, title="Orig")
    identity = AudioIdentity(exact=exact_by_audio["tone"], tool_versions="ffmpeg", computed_at=1)
    staged = _ready(db, music, content=content, meta=meta, identity=identity)
    commit = accept(db, staged, write_tags=True, edits={"title": "Tagged", "album": None})

    def read_master(path: Path) -> dict:
        return json.loads(path.read_bytes())

    commands, readbacks, exact_calls = [], [], []

    @bound_to(metadata.run_ffmpeg)
    def run_ffmpeg(
        cmd: list[str], output_path: Path, timeout: float, *, options: ToolOptions
    ) -> None:
        commands.append(cmd)
        source = Path(cmd[cmd.index("-i") + 1])
        assert source == commit["source"]
        assert Path(cmd[-1]) == output_path == commit["work"]
        master = read_master(source)
        for index, arg in enumerate(cmd):
            if arg == "-metadata":
                key, value = cmd[index + 1].split("=", 1)
                if value:
                    master["tags"][key] = value
                else:
                    master["tags"].pop(key, None)
        output_path.write_text(json.dumps(master), encoding="utf-8")

    def ffprobe_readback(path: Path, input_format: str | None = None) -> dict:
        readbacks.append(path)
        return {
            "streams": [{"codec_type": "audio", "codec_name": "flac"}],
            "format": {"format_name": "flac", "duration": "1.0", "tags": read_master(path)["tags"]},
        }

    @bound_to(audio_identity.compute_exact)
    def compute_exact(
        path: Path, codec_hint: str | None, *, options: ToolOptions
    ) -> ExactAudioHash:
        exact_calls.append(path)
        return exact_by_audio[read_master(path)["audio"]]

    monkeypatch.setattr(metadata, "run_ffmpeg", run_ffmpeg)
    monkeypatch.setattr(metadata, "ffprobe_for_metadata", ffprobe_readback)
    monkeypatch.setattr(
        audio_identity, "hash_audio", lambda path, *_, **__: read_master(path)["audio"]
    )
    worker = make_commit_worker(
        db,
        music,
        probe=FakeProbe(meta),
        exact=compute_exact,
        tag_writer=metadata.write_metadata_tags,
    )
    assert worker.process_one() == "prepared"

    [cmd] = commands
    assert cmd[cmd.index("-map") + 1] == "0"
    assert cmd[cmd.index("-c") + 1] == "copy"
    assert cmd[cmd.index("-map_metadata") + 1] == "0"
    assert [cmd[i + 1] for i, arg in enumerate(cmd) if arg == "-metadata"] == [
        "title=Tagged",
        "album=",
    ]
    assert readbacks == [commit["work"]]
    assert exact_calls == [commit["work"]]
    work_tags = read_master(commit["work"])["tags"]
    assert work_tags.get("title") == "Tagged"
    assert "album" not in work_tags
    assert read_master(commit["source"])["tags"]["title"] == "Orig"
    assert commit["source"].read_bytes() == content
    assert original.read_bytes() == content
    row = journal(db, commit)
    assert row["digest_check"] == "verified"
    final = json.loads(row["final_metadata"])
    assert (final["title"], final["album"], final["codec"]) == ("Tagged", None, "flac")
    assert final["duration"] == pytest.approx(1.0, abs=0.05)


# ── artwork ─────────────────────────────────────────────────────────────────


def test_new_artwork_is_registered_and_journaled_as_created(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, _ready(db, music))
    art, covers = FakeArt(b"img"), FakeCoverArt(first_id=500)

    make_commit_worker(
        db, music, probe=FakeProbe(_art_meta()), art=art, cover_art=covers
    ).process_one()

    row = journal(db, commit)
    assert (row["cover_art_id"], row["cover_art_created"]) == (500, 1)
    final = json.loads(row["final_metadata"])
    assert (final["has_album_art"], final["cover_art_id"]) == (True, 500)
    assert art.calls == [commit["work"]]


def test_the_commit_reads_the_staged_art_through_the_probed_demuxer_only(
    db: OwnedTestDatabase, music: Path
) -> None:
    """The art extraction runs
    on staged upload bytes, so it forces the demuxer the upload probe found."""
    accept(db, _ready(db, music))
    art = FakeArt(b"img")

    make_commit_worker(
        db, music, probe=FakeProbe(_art_meta()), art=art, cover_art=FakeCoverArt()
    ).process_one()

    assert art.kwargs == [{"input_format": "flac"}]


def test_shared_artwork_is_journaled_as_not_created(db: OwnedTestDatabase, music: Path) -> None:
    commit = accept(db, _ready(db, music))
    covers = FakeCoverArt(first_id=500)
    covers.add_album_art_with_status(b"img", owner_id=db.owner_id)  # another track's cover

    make_commit_worker(
        db, music, probe=FakeProbe(_art_meta()), art=FakeArt(b"img"), cover_art=covers
    ).process_one()

    row = journal(db, commit)
    assert (row["cover_art_id"], row["cover_art_created"]) == (500, 0)


def test_no_embedded_art_means_no_extraction(db: OwnedTestDatabase, music: Path) -> None:
    commit = accept(db, _ready(db, music))
    art = FakeArt(b"img")

    make_commit_worker(db, music, art=art).process_one()

    assert art.calls == []
    row = journal(db, commit)
    assert (row["cover_art_id"], row["cover_art_created"]) == (None, None)


@pytest.mark.parametrize("data, raises", [(None, None), (b"img", ValueError("not an image"))])
def test_unreadable_artwork_imports_without_a_cover(
    db: OwnedTestDatabase, music: Path, data: bytes | None, raises: BaseException | None
) -> None:
    commit = accept(db, _ready(db, music))
    covers = FakeCoverArt()
    covers.raises = raises

    assert (
        make_commit_worker(
            db, music, probe=FakeProbe(_art_meta()), art=FakeArt(data), cover_art=covers
        ).process_one()
        == "prepared"
    )

    row = journal(db, commit)
    assert row["cover_art_id"] is None
    assert json.loads(row["final_metadata"])["cover_art_id"] is None


def test_artwork_over_the_size_cap_imports_without_a_cover(
    db: OwnedTestDatabase, music: Path, caplog: pytest.LogCaptureFixture
) -> None:
    commit = accept(db, _ready(db, music))
    covers = FakeCoverArt()
    art = FakeArt()
    art.raises = metadata.CoverArtTooLarge()

    assert (
        make_commit_worker(
            db, music, probe=FakeProbe(_art_meta()), art=art, cover_art=covers
        ).process_one()
        == "prepared"
    )

    row = journal(db, commit)
    assert row["cover_art_id"] is None
    assert json.loads(row["final_metadata"])["cover_art_id"] is None
    assert covers.calls == []
    assert "could not be read" not in caplog.text


class _ReleasingCoverArt(FakeCoverArt):
    """Gives a released image back, as the real manager does for art no track uses."""

    def release_if_unreferenced(self, cover_art_id: int) -> bool:
        super().release_if_unreferenced(cover_art_id)
        self.ids = {image: i for image, i in self.ids.items() if i != cover_art_id}
        return True

    def release_for_commit(self, cover_art_id: int, *, owner_id: int, operation_uuid: str) -> bool:
        super().release_for_commit(cover_art_id, owner_id=owner_id, operation_uuid=operation_uuid)
        self.ids = {image: i for image, i in self.ids.items() if i != cover_art_id}
        return True


def test_a_rerun_gives_back_the_art_its_operation_created_before_registering_its_own(
    db: OwnedTestDatabase, music: Path
) -> None:
    """A crash after the art was journaled: the rerun first gives back the art
    the earlier run created and forgets it, then registers the image again and
    owns what it registered."""
    commit = accept(db, _ready(db, music), lease=DEAD_BOOT)
    sql(db, "UPDATE upload_commit_journal SET cover_art_id = 500, cover_art_created = 1")
    covers = _ReleasingCoverArt(first_id=501)
    covers.ids[b"img"] = 500  # the earlier run's art
    seen = []
    real_add = covers.add_album_art_with_status

    def add(image: bytes, *, owner_id: int) -> CoverArtAddResult:
        seen.append((list(covers.released), journal(db, commit)["cover_art_id"]))
        return real_add(image, owner_id=owner_id)

    covers.add_album_art_with_status = add

    assert (
        make_commit_worker(
            db, music, probe=FakeProbe(_art_meta()), art=FakeArt(b"img"), cover_art=covers
        ).process_one()
        == "prepared"
    )

    assert seen == [([500], None)]  # given back and forgotten before the new registration
    row = journal(db, commit)
    assert (row["cover_art_id"], row["cover_art_created"]) == (501, 1)


def test_a_rerun_onto_different_art_takes_the_new_answer(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, _ready(db, music), lease=DEAD_BOOT)
    sql(db, "UPDATE upload_commit_journal SET cover_art_id = 499, cover_art_created = 1")
    covers = FakeCoverArt(first_id=500)
    covers.ids[b"img"] = 500

    make_commit_worker(
        db, music, probe=FakeProbe(_art_meta()), art=FakeArt(b"img"), cover_art=covers
    ).process_one()

    row = journal(db, commit)
    assert (row["cover_art_id"], row["cover_art_created"]) == (500, 0)
    assert covers.released == [499]


def test_a_rerun_never_gives_back_art_its_operation_did_not_create(
    db: OwnedTestDatabase, music: Path
) -> None:
    commit = accept(db, _ready(db, music), lease=DEAD_BOOT)
    sql(db, "UPDATE upload_commit_journal SET cover_art_id = 500, cover_art_created = 0")
    covers = FakeCoverArt(first_id=501)
    covers.ids[b"img"] = 500  # another track's cover

    make_commit_worker(
        db, music, probe=FakeProbe(_art_meta()), art=FakeArt(b"img"), cover_art=covers
    ).process_one()

    assert covers.released == []
    row = journal(db, commit)
    assert (row["cover_art_id"], row["cover_art_created"]) == (500, 0)


def test_the_art_is_journaled_before_the_digest_check(db: OwnedTestDatabase, music: Path) -> None:
    """A crash after registration must find the art in the journal."""
    commit = accept(db, _ready(db, music), write_tags=True, edits={"title": "T"})
    seen = []
    exact = FakeExact()

    def spying_exact(
        path: Path, codec_hint: str | None, **kwargs: object
    ) -> ExactAudioHash | ExactUnavailable:
        seen.append(journal(db, commit)["cover_art_id"])
        return exact(path, codec_hint, **kwargs)

    make_commit_worker(
        db, music, probe=FakeProbe(_art_meta()), art=FakeArt(b"img"), exact=spying_exact
    ).process_one()

    assert seen == [500]

"""What else may lie in an import-folder archive when it is deleted: only files
worth nothing without the songs. Any other file keeps it in ``.imported/``."""

import logging
import zipfile
from collections.abc import Callable, Mapping
from pathlib import Path
from unittest.mock import MagicMock

import pytest

from app.services import import_archive
from app.services.import_archive import ArchiveUnpacker, default_limits
from app.services.import_outcome import ImportOutcome
from app.services.ingestion import Ingestor, IngestorContext
from app.services.upload_validation import ValidationFailed
from app.services.upload_zip import inspect_archive
from tests.archive_builders import write_rar, write_tar

# Reason: an autouse fixture applies by being imported.
from tests.tool_stand_ins import quick_check_passes  # noqa: F401  (autouse fixture)

OPERATOR = "uvicorn.error"
OWNER = 7
TEN_SONGS = {f"Album/{i:02}.mp3": b"song %d" % i for i in range(1, 11)}


def _zip(path: Path, members: Mapping[str, bytes]) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as z:
        for name, data in members.items():
            z.writestr(name, data)
    return path


def _tar(path: Path, members: Mapping[str, bytes]) -> Path:
    return write_tar(path, members.items())


def _rar(path: Path, members: Mapping[str, bytes]) -> Path:
    return write_rar(path, members.items())


def _ingest(tmp_path: Path, archive: Path, refused: str = "") -> list[str]:
    """Imports ``archive``, every song but ``refused``; the names offered to the library."""
    organize = MagicMock(
        side_effect=lambda song: (
            ImportOutcome.DUPLICATE if Path(song).name == refused else ImportOutcome.IMPORTED
        )
    )
    ingestor = Ingestor(
        IngestorContext(
            workspace_dir=tmp_path / "workspace",
            organize_function=organize,
            archives=ArchiveUnpacker(owner_id=OWNER, ledger=None, limits=default_limits),
        )
    )
    outcome = ingestor.ingest(archive, imported_dir=archive.parent / ".imported")
    assert outcome is ImportOutcome.IMPORTED
    return [Path(call.args[0]).name for call in organize.call_args_list]


@pytest.mark.parametrize(
    "other",
    [
        "Album/11.tak",
        "Album/live.mkv",
        "Album/booklet.pdf",
        "Album/bonus.zip",
        "Album/bonus.tar.gz",
        "Album/bonus.7z",
        "Album/Artwork",
        "Album/library.db",
        "Album/settings.ini",
    ],
)
def test_an_archive_with_a_file_that_would_be_lost_is_kept_once_its_songs_are_in(
    tmp_path: Path, other: str
) -> None:
    archive = _zip(tmp_path / "import" / "album.zip", {**TEN_SONGS, other: b"only copy"})
    before = archive.read_bytes()

    assert _ingest(tmp_path, archive) == [f"{i:02}.mp3" for i in range(1, 11)]

    assert not archive.exists()
    assert (archive.parent / ".imported" / "album.zip").read_bytes() == before


@pytest.mark.parametrize(
    "name,make",
    [("album.zip", _zip), ("album.tar", _tar), ("album.rar", _rar)],
    ids=["zip", "tar", "rar"],
)
def test_an_archive_inside_an_archive_is_refused_in_an_upload_and_kept_in_an_import_folder(
    tmp_path: Path, name: str, make: Callable[[Path, Mapping[str, bytes]], Path]
) -> None:
    members = {"a.mp3": b"song", "extras/INNER.RAR": b"only copy", "cover.jpg": b"jpeg"}
    uploaded = _zip(tmp_path / "upload.zip", members)
    with pytest.raises(ValidationFailed) as refused:
        inspect_archive(uploaded, default_limits())
    assert refused.value.error.code == "upload_archive_nested"

    dropped = make(tmp_path / "import" / name, members)
    plan = import_archive.inspect(dropped, default_limits())

    assert [m.name for m in plan.members] == ["a.mp3"]
    assert (plan.skipped, plan.other_files) == (2, 1)


def test_only_files_worth_nothing_without_the_songs_are_deleted_with_the_archive(
    tmp_path: Path,
) -> None:
    expendable = dict.fromkeys(
        [
            "Album/cover.JPG",
            "Album/back.jpeg",
            "Album/front.png",
            "Album/scan.tif",
            "Album/scan.tiff",
            "Album/photo.heic",
            "Album/photo.avif",
            "Album/disc.webp",
            "Album/logo.gif",
            "Album/inlay.bmp",
            "Album/album.cue",
            "Album/read me.txt",
            "Album/release.nfo",
            "Album/rip.log",
            "Album/01.lrc",
            "Album/album.m3u",
            "Album/album.m3u8",
            "Album/album.pls",
            "Album/album.sfv",
            "Album/album.md5",
            "Album/album.ffp",
            "Album/album.sha1",
            "Album/album.sha256",
            "Album/Thumbs.db",
            "Album/desktop.ini",
            "Album/.DS_Store",
            "Album/._11.tak",
            "__MACOSX/Album/._booklet.pdf",
        ],
        b"x",
    )
    folder = tmp_path / "import"

    _ingest(tmp_path, _zip(folder / "plain.zip", {**TEN_SONGS, **expendable}))
    assert list(folder.iterdir()) == []

    with_booklet = {**TEN_SONGS, **expendable, "Album/booklet.pdf": b"only copy"}
    _ingest(tmp_path, _zip(folder / "booklet.zip", with_booklet))
    assert [p.name for p in (folder / ".imported").iterdir()] == ["booklet.zip"]


@pytest.mark.parametrize(
    "members,counts",
    [
        (
            ["1.mp3", "2.mp3", "twice.mp3", "a.pdf", "b.mkv", "c.ogg", "d.zip", "cover.jpg"],
            "2 songs imported, 1 refused for their own content,"
            " 4 other files that would be lost with it.",
        ),
        (
            ["1.mp3", "a.pdf", "notes.txt"],
            "1 song imported, 0 refused for their own content,"
            " 1 other file that would be lost with it.",
        ),
    ],
    ids=["a refused song and four other files", "one other file"],
)
def test_the_line_of_a_kept_archive_counts_the_files_that_would_be_lost(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, members: list[str], counts: str
) -> None:
    archive = _zip(tmp_path / "import" / "album.zip", dict.fromkeys(members, b"x"))

    with caplog.at_level(logging.INFO, logger=OPERATOR):
        _ingest(tmp_path, archive, refused="twice.mp3")

    assert [(r.levelname, r.getMessage()) for r in caplog.records if r.name == OPERATOR] == [
        (
            "WARNING",
            f"An archive in an import folder of user {OWNER} was kept as .imported/album.zip"
            f" (it was album.zip): {counts}",
        )
    ]

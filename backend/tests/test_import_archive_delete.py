"""An import-folder archive whose every audio file was imported is deleted; if
one track fails, the archive stays. Non-audio entries (covers, text, macOS
helper files) are ignored. A track refused for its own content sends the
archive to ``.imported/``; an outside failure keeps it in place for a retry.
Every guard of the deletion has a test here that fails when the guard is
removed."""

import errno
import logging
import os
import zipfile
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import TYPE_CHECKING, NoReturn
from unittest.mock import MagicMock

import pytest

from app.core.disk_blocks import block_size, disk_cost
from app.database.database import Database
from app.database.usage_types import StorageTotals
from app.services import file_watcher, ingestion
from app.services.file_watcher import FileWatcher
from app.services.import_archive import ArchiveUnpacker
from app.services.import_outcome import AttemptNote, ImportOutcome, attempt_note, file_identity
from app.services.ingestion import Ingestor, IngestorContext
from app.services.storage_ledger import StorageLedger
from tests.archive_builders import write_tar
from tests.tool_stand_ins import quick_check_passes  # noqa: F401  (autouse fixture)
from tests.upload_zip_fixtures import tiny_limits

if TYPE_CHECKING:
    from _typeshed import StrOrBytesPath, StrPath

OPERATOR = "uvicorn.error"
OWNER = 7
DELETED = (
    f"An archive in an import folder of user {OWNER} was imported in full (2 audio "
    "files) and deleted."
)


def _ingestor(tmp_path: Path, organize: Callable[[Path], ImportOutcome] | None = None) -> Ingestor:
    return Ingestor(
        IngestorContext(
            workspace_dir=tmp_path / "workspace" / f"u{OWNER}",
            organize_function=organize or MagicMock(return_value=ImportOutcome.IMPORTED),
            archives=ArchiveUnpacker(owner_id=OWNER, ledger=None, limits=tiny_limits),
        )
    )


def _by_name(outcomes: Mapping[str, ImportOutcome]) -> MagicMock:
    return MagicMock(side_effect=lambda p: outcomes.get(Path(p).name, ImportOutcome.IMPORTED))


def _folder(tmp_path: Path) -> Path:
    folder = tmp_path / "import-users" / "sam"
    folder.mkdir(parents=True, exist_ok=True)
    return folder


def _zip(path: Path, members: Mapping[str, bytes]) -> Path:
    with zipfile.ZipFile(path, "w") as z:
        for name, data in members.items():
            z.writestr(name, data)
    return path


ALBUM = {
    "Album/a.mp3": b"a" * 50,
    "Album/b.flac": b"b" * 50,
    "Album/cover.jpg": b"jpeg",
    "Album/notes.txt": b"notes",
    "__MACOSX/Album/._a.mp3": b"mac",
    "Album/._b.flac": b"mac",
}


def _album_zip(folder: Path, name: str = "album.zip") -> Path:
    return _zip(folder / name, ALBUM)


def _album_tar(folder: Path) -> Path:
    return write_tar(folder / "album.tar", list(ALBUM.items()))


def _lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [r.getMessage() for r in caplog.records if r.name == OPERATOR]


def _ingest(
    tmp_path: Path,
    archive: Path,
    caplog: pytest.LogCaptureFixture,
    organize: Callable[[Path], ImportOutcome] | None = None,
) -> ImportOutcome:
    with caplog.at_level(logging.INFO):
        return _ingestor(tmp_path, organize).ingest(
            archive, imported_dir=archive.parent / ".imported"
        )


# --- the rule ---------------------------------------------------------------------


@pytest.mark.parametrize("make", [_album_zip, _album_tar], ids=["zip", "tar"])
def test_an_archive_whose_every_audio_file_was_imported_is_deleted(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, make: Callable[[Path], Path]
) -> None:
    folder = _folder(tmp_path)
    archive = make(folder)
    organize = MagicMock(return_value=ImportOutcome.IMPORTED)

    outcome = _ingest(tmp_path, archive, caplog, organize)

    assert outcome is ImportOutcome.IMPORTED
    assert sorted(Path(c.args[0]).name for c in organize.call_args_list) == ["a.mp3", "b.flac"]
    assert not archive.exists()
    assert not (folder / ".imported").exists()
    assert list(folder.iterdir()) == []
    assert _lines(caplog) == [DELETED]
    assert list((tmp_path / "workspace" / f"u{OWNER}").iterdir()) == []


@pytest.mark.parametrize(
    "refusal", [ImportOutcome.DUPLICATE, ImportOutcome.FAILS_CHECK, ImportOutcome.NOT_AUDIO]
)
def test_g1_a_track_refused_for_its_own_content_sends_the_archive_to_imported(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, refusal: ImportOutcome
) -> None:
    """Also the accepted crash case: a retry after a crash before the delete
    finds the tracks already in the library (``duplicate``)."""
    folder = _folder(tmp_path)
    archive = _album_zip(folder)
    before = archive.read_bytes()

    assert (
        _ingest(tmp_path, archive, caplog, _by_name({"b.flac": refusal})) is ImportOutcome.IMPORTED
    )

    assert not archive.exists()
    assert (folder / ".imported" / "album.zip").read_bytes() == before
    assert DELETED not in _lines(caplog)


def test_g2_an_archive_without_audio_is_set_aside_not_deleted(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    folder = _folder(tmp_path)
    archive = _zip(folder / "readme.zip", {"readme.txt": b"no songs", "cover.jpg": b"jpeg"})

    assert _ingest(tmp_path, archive, caplog) is ImportOutcome.IMPORTED

    assert [p.name for p in (folder / ".imported").iterdir()] == ["readme.zip"]
    assert _lines(caplog) == [
        "An archive in an import folder of user 7 held no audio and was moved to .imported as"
        " .imported/readme.zip (it was readme.zip)."
    ]


def test_an_outside_failure_keeps_the_archive_in_place(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    folder = _folder(tmp_path)
    archive = _album_zip(folder)

    outcome = _ingest(tmp_path, archive, caplog, _by_name({"b.flac": ImportOutcome.DATABASE_ERROR}))

    assert outcome is ImportOutcome.DATABASE_ERROR
    assert archive.exists() and not (folder / ".imported").exists()


def test_g3_an_archive_replaced_during_the_import_is_not_deleted(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    """The replacement has the same size and modification time (so the
    signature check cannot see it) but is another file."""
    folder = _folder(tmp_path)
    archive = _album_zip(folder)
    st = os.stat(archive)
    replacement = b"R" * st.st_size

    def organize(path: Path) -> ImportOutcome:
        if Path(path).name == "b.flac":
            spare = folder / "spare"
            spare.write_bytes(replacement)
            os.utime(spare, ns=(st.st_atime_ns, st.st_mtime_ns))
            os.replace(spare, archive)
        return ImportOutcome.IMPORTED

    outcome = _ingest(tmp_path, archive, caplog, MagicMock(side_effect=organize))

    assert outcome is ImportOutcome.CHANGED
    assert archive.read_bytes() == replacement
    assert not (folder / ".imported").exists()
    assert DELETED not in _lines(caplog)


def test_g3_the_identity_is_checked_again_right_before_the_unlink(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    folder = _folder(tmp_path)
    archive = _album_zip(folder)
    events = []
    real_identity, real_unlink = ingestion.file_identity, os.unlink

    def unlink(
        path: "StrOrBytesPath", *args: int, **kwargs: int | None
    ) -> None:  # os.unlink is global: rmtree uses it too
        if os.path.basename(os.fspath(path)) == archive.name:
            events.append(("unlink", archive.name))
        return real_unlink(path, *args, **kwargs)

    # By name: the removal names the file relative to its opened folder. The
    # check before the unpack is made by path, the one before the unlink
    # inside the opened folder, which tells the two apart.
    monkeypatch.setattr(
        ingestion,
        "file_identity",
        lambda p, **kw: (
            events.append(("identity", Path(p).name, "dir_fd" in kw)) or real_identity(p, **kw)
        ),
    )
    monkeypatch.setattr(ingestion.os, "unlink", unlink)

    assert _ingest(tmp_path, archive, caplog) is ImportOutcome.IMPORTED

    assert events[-2:] == [("identity", archive.name, True), ("unlink", archive.name)]
    assert [e for e in events if e[0] == "unlink"] == [("unlink", archive.name)]


def test_g5_a_planned_audio_file_missing_from_the_unpack_keeps_the_archive(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    folder = _folder(tmp_path)
    archive = _album_zip(folder)

    def organize(path: Path) -> ImportOutcome:
        # The other unpacked files (each member has a folder of its own).
        for sibling in Path(path).parent.parent.rglob("*"):
            if sibling.is_file() and sibling != Path(path):
                sibling.unlink()
        return ImportOutcome.IMPORTED

    outcome = _ingest(tmp_path, archive, caplog, MagicMock(side_effect=organize))

    assert outcome is ImportOutcome.CHANGED
    assert archive.exists() and not (folder / ".imported").exists()


def test_a_symlinked_archive_is_never_deleted(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    """A link is not read through either: it
    is not unpacked and not set aside, it stays where it is."""
    folder = _folder(tmp_path)
    target = _album_zip(tmp_path, "elsewhere.zip")
    before = target.read_bytes()
    link = folder / "album.zip"
    link.symlink_to(target)
    organize = MagicMock(return_value=ImportOutcome.IMPORTED)

    assert _ingest(tmp_path, link, caplog, organize) is ImportOutcome.NOT_AUDIO

    organize.assert_not_called()
    assert target.read_bytes() == before
    assert link.is_symlink() and not (folder / ".imported").exists()
    assert DELETED not in _lines(caplog)


def test_exactly_the_archive_is_removed(tmp_path: Path, caplog: pytest.LogCaptureFixture) -> None:
    folder = _folder(tmp_path)
    (folder / ".imported").mkdir()
    keep = {
        folder / ".imported" / "album.zip": b"an older album",
        folder / ".imported" / "other.zip": b"another",
        folder / "other.zip": b"not this one",
        folder / "album.zip.part": b"a partial copy",
    }
    for path, data in keep.items():
        path.write_bytes(data)
    archive = _album_zip(folder)

    assert _ingest(tmp_path, archive, caplog) is ImportOutcome.IMPORTED

    assert not archive.exists()
    assert {p: p.read_bytes() for p in keep} == keep
    assert sorted(p.name for p in folder.iterdir()) == [".imported", "album.zip.part", "other.zip"]


# --- a deletion that fails ----------------------------------------------------------


def _refuse_unlink(monkeypatch: pytest.MonkeyPatch, archive: Path) -> None:
    real_unlink = os.unlink

    def refuse(
        path: "StrOrBytesPath", *args: int, **kwargs: int | None
    ) -> None:  # os.unlink is global: rmtree uses it too
        if (
            os.path.basename(os.fspath(path)) == archive.name
        ):  # by name: maybe relative to its folder
            raise PermissionError(errno.EACCES, "Permission denied", str(path))
        return real_unlink(path, *args, **kwargs)

    monkeypatch.setattr(ingestion.os, "unlink", refuse)


def test_a_failed_deletion_leaves_the_archive_with_one_line(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    folder = _folder(tmp_path)
    archive = _album_zip(folder)
    before = archive.read_bytes()
    _refuse_unlink(monkeypatch, archive)

    assert _ingest(tmp_path, archive, caplog) is ImportOutcome.IMPORTED

    assert archive.read_bytes() == before
    assert not (folder / ".imported").exists()
    assert _lines(caplog) == [
        f"An archive in an import folder of user {OWNER} was imported in full but could not be"
        " deleted (EACCES); it stays in the folder."
    ]
    assert str(tmp_path) not in _lines(caplog)[0]


def test_a_failed_deletion_is_not_retried_in_the_same_run(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    folder = _folder(tmp_path)
    archive = _album_zip(folder)
    _refuse_unlink(monkeypatch, archive)
    monkeypatch.setattr(file_watcher, "wait_until_ready", lambda path, **kw: True)
    ingestor = _ingestor(tmp_path)
    calls = []
    watcher = FileWatcher(
        folder,
        on_file=lambda p: calls.append(p) or ingestor.ingest(p, imported_dir=folder / ".imported"),
        pool=None,
        threads=8,
        quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
        poll_s=0.2,
    )
    try:
        assert watcher.process_file_after_stable(archive) is True
        watcher._queue = MagicMock()
        watcher._on_event(archive)  # a modify event for the unchanged archive

        assert calls == [archive]
        watcher._queue.assert_not_called()
        assert file_identity(archive) is not None
    finally:
        watcher.executor.shutdown(wait=True)


def test_a_folder_swapped_between_the_check_and_the_removal_never_costs_another_archive(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """After the last identity check and before the removal, the archive's
    folder is swapped for a link to another user's folder, which holds an
    archive of the same name. The removal goes to the folder that was checked
    (wherever it is now), never through the name: the other archive stays."""
    folder = _folder(tmp_path)
    albums = folder / "albums"
    albums.mkdir()
    archive = _album_zip(albums)
    alices = tmp_path / "import-users" / "alice"
    alices.mkdir(parents=True)
    theirs = _album_zip(alices)
    theirs_bytes = theirs.read_bytes()
    real_unlink = os.unlink
    swapped = []

    def swap_then_unlink(
        path: "StrOrBytesPath", *args: int, **kwargs: int | None
    ) -> None:  # os.unlink is global: rmtree uses it too
        if not swapped and os.path.basename(os.fspath(path)) == archive.name:
            swapped.append(path)
            os.rename(albums, folder / "albums-moved-away")
            os.symlink(alices, albums, target_is_directory=True)
        return real_unlink(path, *args, **kwargs)

    monkeypatch.setattr(ingestion.os, "unlink", swap_then_unlink)

    with caplog.at_level(logging.INFO):
        outcome = _ingestor(tmp_path).ingest(archive, imported_dir=folder / ".imported")

    assert swapped, "the archive was never removed"
    assert theirs.read_bytes() == theirs_bytes
    assert not (folder / "albums-moved-away" / archive.name).exists()
    assert outcome is ImportOutcome.IMPORTED and _lines(caplog) == [DELETED]


def _alices_archive(tmp_path: Path) -> tuple[Path, Path]:
    """Another user's folder with an archive of the same name, other bytes."""
    alices = tmp_path / "import-users" / "alice"
    alices.mkdir(parents=True)
    return alices, _zip(alices / "album.zip", {"x.txt": b"alice's"})


def test_a_folder_swapped_right_before_the_set_aside_never_moves_another_archive(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The archive is set aside (one track is already in the library). Its
    folder is swapped for a link to another user's folder, holding an archive
    of the same name, at the very move. The move takes the file from the
    folder that was checked, never through the name."""
    folder = _folder(tmp_path)
    albums = folder / "albums"
    albums.mkdir()
    archive = _album_zip(albums)
    ours = archive.read_bytes()
    alices, theirs = _alices_archive(tmp_path)
    theirs_bytes = theirs.read_bytes()
    real_rename = os.rename
    swapped = []

    def swap_then_rename(
        src: "StrOrBytesPath", dst: "StrOrBytesPath", *args: int, **kwargs: int | None
    ) -> None:
        if not swapped and os.path.basename(os.fspath(src)) == archive.name:
            swapped.append(src)
            real_rename(albums, folder / "albums-moved-away")
            os.symlink(alices, albums, target_is_directory=True)
        return real_rename(src, dst, *args, **kwargs)

    monkeypatch.setattr(ingestion.os, "rename", swap_then_rename)

    outcome = _ingestor(tmp_path, _by_name({"b.flac": ImportOutcome.DUPLICATE})).ingest(
        archive, imported_dir=folder / ".imported"
    )

    assert swapped, "the archive was never moved"
    assert theirs.read_bytes() == theirs_bytes
    assert (folder / ".imported" / "album.zip").read_bytes() == ours
    assert outcome is ImportOutcome.IMPORTED


def test_a_folder_swapped_before_the_set_aside_opens_it_is_a_changed_file(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The swap comes after the last look by name and before the move opens
    the archive's folder: the folder it opens is the other user's, the file of
    that name there is not the one that was imported, and nothing is moved."""
    folder = _folder(tmp_path)
    albums = folder / "albums"
    albums.mkdir()
    archive = _album_zip(albums)
    alices, theirs = _alices_archive(tmp_path)
    theirs_bytes = theirs.read_bytes()
    real_open = os.open
    swapped = []

    def swap_then_open(path: "StrPath", flags: int, *args: int, **kwargs: int | None) -> int:
        if not swapped and Path(os.fspath(path)) == albums:
            swapped.append(path)
            os.rename(albums, folder / "albums-moved-away")
            os.symlink(alices, albums, target_is_directory=True)
        return real_open(path, flags, *args, **kwargs)

    monkeypatch.setattr(ingestion.os, "open", swap_then_open)

    with caplog.at_level(logging.INFO):
        outcome = _ingestor(tmp_path, _by_name({"b.flac": ImportOutcome.DUPLICATE})).ingest(
            archive, imported_dir=folder / ".imported"
        )

    assert swapped, "the archive's folder was never opened"
    assert outcome is ImportOutcome.CHANGED
    assert theirs.read_bytes() == theirs_bytes
    assert (folder / "albums-moved-away" / "album.zip").exists()
    assert not (folder / ".imported").exists() or list((folder / ".imported").iterdir()) == []
    assert _lines(caplog) == []


def test_an_archive_gone_at_its_set_aside_is_a_changed_file_not_a_kept_one(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Removed by someone between the last look and the move: nothing is kept,
    so no line says it stays, and nothing is remembered."""
    folder = _folder(tmp_path)
    archive = _album_zip(folder)
    real_rename = os.rename

    def removed_then_rename(
        src: "StrOrBytesPath", dst: "StrOrBytesPath", *args: int, **kwargs: int | None
    ) -> None:
        if os.path.basename(os.fspath(src)) == archive.name and archive.exists():
            archive.unlink()
        return real_rename(src, dst, *args, **kwargs)

    monkeypatch.setattr(ingestion.os, "rename", removed_then_rename)
    ingestor = _ingestor(tmp_path, _by_name({"b.flac": ImportOutcome.DUPLICATE}))

    with caplog.at_level(logging.INFO):
        outcome = ingestor.ingest(archive, imported_dir=folder / ".imported")

    assert outcome is ImportOutcome.CHANGED
    assert _lines(caplog) == []
    assert not ingestor._archives.remembered(archive)


# --- a set-aside that fails ---------------------------------------------------------


def _kept_line(reason: str) -> str:
    return (
        f"An archive in an import folder of user {OWNER} could not be set aside in .imported"
        f" ({reason}); it stays in the folder and is tried again when it changes or when the"
        " server restarts."
    )


def _retried_line(reason: str) -> str:
    return (
        f"An archive in an import folder of user {OWNER} could not be set aside in .imported"
        f" ({reason}); moving it aside is tried again later."
    )


def _set_aside_twice(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> tuple[Path, Path, Ingestor, MagicMock, tuple[ImportOutcome, ImportOutcome], AttemptNote]:
    """An archive the server sets aside (one track is already in the library), offered
    twice as the watcher does; the note is the first attempt's."""
    folder = _folder(tmp_path)
    archive = _album_zip(folder)
    organize = _by_name({"b.flac": ImportOutcome.DUPLICATE})
    ingestor = _ingestor(tmp_path, organize)
    with caplog.at_level(logging.INFO):
        first, note = _under_the_watcher(ingestor, archive, folder)
        again, _ = _under_the_watcher(ingestor, archive, folder)
    return folder, archive, ingestor, organize, (first, again), note


@pytest.mark.parametrize(
    "err",
    [errno.EACCES, errno.EROFS, errno.ENOSPC, errno.EXDEV],
    ids=["EACCES", "EROFS", "ENOSPC", "EXDEV"],
)
def test_a_refused_set_aside_keeps_the_archive_with_one_line_and_is_not_unpacked_again(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch, err: int
) -> None:
    def refuse(src: "StrOrBytesPath", dst: "StrOrBytesPath", **kwargs: int | None) -> NoReturn:
        raise OSError(err, os.strerror(err))

    monkeypatch.setattr(ingestion.os, "rename", refuse)

    folder, archive, _, organize, outcomes, note = _set_aside_twice(tmp_path, caplog)

    # Only the operator can clear another filesystem; the rest is tried again by itself.
    operator, code = err == errno.EXDEV, errno.errorcode[err]
    again = ImportOutcome.REFUSED if operator else ImportOutcome.MOVE_FAILED
    assert outcomes == (ImportOutcome.MOVE_FAILED, again)
    assert organize.call_count == 2  # the two audio files of one unpack, not of a second
    assert archive.exists() and list((folder / ".imported").iterdir()) == []
    assert (note.retry, note.lines) == (not operator, [] if operator else [_retried_line(code)])
    assert _lines(caplog) == ([_kept_line(code)] if operator else [])
    assert all(str(tmp_path) not in line for line in [*note.lines, *_lines(caplog)])


def test_an_imported_folder_that_cannot_be_made_keeps_the_archive_the_same_way(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    real_mkdir: Callable[..., None] = Path.mkdir

    def no_permission(self: Path, *args: int, **kwargs: int) -> None:
        if self.name == ".imported":
            raise PermissionError(errno.EACCES, "Permission denied", str(self))
        return real_mkdir(self, *args, **kwargs)

    monkeypatch.setattr(Path, "mkdir", no_permission)

    folder, archive, _, organize, outcomes, note = _set_aside_twice(tmp_path, caplog)

    assert outcomes == (ImportOutcome.MOVE_FAILED, ImportOutcome.MOVE_FAILED)
    assert organize.call_count == 2
    assert archive.exists() and not (folder / ".imported").exists()
    assert note.lines == [_retried_line("EACCES")]


def test_an_archive_kept_after_a_refused_set_aside_is_tried_again_once_it_changes(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    def refuse(src: "StrOrBytesPath", dst: "StrOrBytesPath", **kwargs: int | None) -> NoReturn:
        raise OSError(errno.EACCES, os.strerror(errno.EACCES))

    monkeypatch.setattr(ingestion.os, "rename", refuse)
    folder, archive, ingestor, organize, _, _ = _set_aside_twice(tmp_path, caplog)
    st = archive.stat()
    os.utime(archive, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000_000))

    assert ingestor.ingest(archive, imported_dir=folder / ".imported") is ImportOutcome.MOVE_FAILED
    assert organize.call_count == 4


def _under_the_watcher(
    ingestor: Ingestor, archive: Path, folder: Path
) -> tuple[ImportOutcome, AttemptNote]:
    """One attempt as the watcher makes it, with a note of its own."""
    note = AttemptNote()
    token = attempt_note.set(note)
    try:
        return ingestor.ingest(archive, imported_dir=folder / ".imported"), note
    finally:
        attempt_note.reset(token)


def test_the_watchers_retry_of_a_failed_set_aside_repeats_only_the_set_aside(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    real_rename = os.rename
    refused = []

    def refuse_once(src: "StrOrBytesPath", dst: "StrOrBytesPath", **kwargs: int | None) -> None:
        if not refused:
            refused.append(src)
            raise OSError(errno.EACCES, os.strerror(errno.EACCES))
        return real_rename(src, dst, **kwargs)

    monkeypatch.setattr(ingestion.os, "rename", refuse_once)
    folder = _folder(tmp_path)
    archive = _album_zip(folder)
    organize = _by_name({"b.flac": ImportOutcome.DUPLICATE})
    ingestor = _ingestor(tmp_path, organize)
    unpacks = []
    real_unpack = ingestor._archives.unpack
    monkeypatch.setattr(
        ingestor._archives, "unpack", lambda *a, **k: unpacks.append(1) or real_unpack(*a, **k)
    )

    with caplog.at_level(logging.INFO):
        first, note = _under_the_watcher(ingestor, archive, folder)
        assert (first, note.lines, note.retry) == (
            ImportOutcome.MOVE_FAILED,
            [_retried_line("EACCES")],
            True,
        )
        assert _lines(caplog) == []  # the watcher's list writes it, once
        again, _ = _under_the_watcher(ingestor, archive, folder)

    assert again is ImportOutcome.IMPORTED
    assert (len(unpacks), organize.call_count) == (1, 2)  # never unpacked again
    assert not archive.exists()
    assert [p.name for p in (folder / ".imported").iterdir()] == ["album.zip"]


def test_a_cross_device_set_aside_under_the_watcher_keeps_its_line_and_its_memory(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    def refuse(src: "StrOrBytesPath", dst: "StrOrBytesPath", **kwargs: int | None) -> NoReturn:
        raise OSError(errno.EXDEV, os.strerror(errno.EXDEV))

    monkeypatch.setattr(ingestion.os, "rename", refuse)
    folder = _folder(tmp_path)
    archive = _album_zip(folder)
    ingestor = _ingestor(tmp_path, _by_name({"b.flac": ImportOutcome.DUPLICATE}))

    with caplog.at_level(logging.INFO):
        first, note = _under_the_watcher(ingestor, archive, folder)
        again, _ = _under_the_watcher(ingestor, archive, folder)

    assert (first, note.lines, note.retry) == (ImportOutcome.MOVE_FAILED, [], False)
    assert again is ImportOutcome.REFUSED
    assert _lines(caplog) == [_kept_line("EXDEV")]


class _NoReservations(Database):
    """The ledger's database with nothing reserved: the admission alone decides."""

    def __init__(self) -> None:
        pass

    def reserve_storage(
        self, *, admit: Callable[[StorageTotals], None], **kwargs: object
    ) -> NoReturn:
        admit(StorageTotals(reserved=0, owner=None))
        raise AssertionError("admitted")


def test_an_archive_without_room_tells_the_watcher_its_workspace_estimate_and_floor(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    folder = _folder(tmp_path)
    archive = _album_zip(folder)
    workspace = tmp_path / "workspace" / f"u{OWNER}"
    ledger = StorageLedger(
        _NoReservations(),
        path=tmp_path,
        floor_bytes=4096,
        boot_id="boot",
        default_limit_bytes=None,
        disk_usage=lambda path: type("Usage", (), {"free": 100})(),
    )
    ingestor = Ingestor(
        IngestorContext(
            workspace_dir=workspace,
            organize_function=MagicMock(return_value=ImportOutcome.IMPORTED),
            archives=ArchiveUnpacker(owner_id=OWNER, ledger=ledger, limits=tiny_limits),
        )
    )

    with caplog.at_level(logging.INFO):
        outcome, note = _under_the_watcher(ingestor, archive, folder)

    assert outcome is ImportOutcome.NO_SPACE
    block = block_size(workspace)
    assert note.room == (workspace, 2 * disk_cost(50, block), 4096)  # the two audio entries
    assert note.lines == [
        f"An archive in an import folder of user {OWNER} was not unpacked now"
        " (insufficient_storage); it is tried again later."
    ]
    assert _lines(caplog) == []


# --- songs in formats the server does not import ------------------------


@pytest.mark.parametrize(
    "other", ["bonus.ogg", "Bonus/live.OPUS", "x.aiff", "y.wma", "z.aac", "w.alac"]
)
def test_r1_2_an_archive_with_audio_the_server_cannot_import_is_set_aside_not_deleted(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, other: str
) -> None:
    """ "Every song" includes songs in formats the server does not import:
    deleting the archive would lose them, so it is set aside instead."""
    folder = _folder(tmp_path)
    archive = _zip(
        folder / "album.zip", {"a.mp3": b"a" * 50, "b.flac": b"b" * 50, other: b"o" * 50}
    )

    assert _ingest(tmp_path, archive, caplog) is ImportOutcome.IMPORTED

    assert not archive.exists()
    assert [p.name for p in (folder / ".imported").iterdir()] == ["album.zip"]
    assert DELETED not in _lines(caplog)


def test_r1_2_a_macos_helper_named_like_audio_does_not_count(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    folder = _folder(tmp_path)
    archive = _zip(
        folder / "album.zip",
        {
            "a.mp3": b"a" * 50,
            "b.flac": b"b" * 50,
            "._bonus.ogg": b"mac",
            "__MACOSX/._x.ogg": b"mac",
        },
    )

    assert _ingest(tmp_path, archive, caplog) is ImportOutcome.IMPORTED

    assert not archive.exists() and not (folder / ".imported").exists()
    assert _lines(caplog) == [DELETED]


def test_an_archive_whose_member_clashes_with_a_different_track_is_deleted_after_a_full_import(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A member landing on a library name a different track already uses is
    imported under a numbered name (IMPORTED), so the archive is deleted after a
    full import instead of being set aside."""
    from unittest.mock import patch

    from tests.name_clash_rig import META, Rig

    rig = Rig(tmp_path, monkeypatch)
    rig.seed_track("b.flac", b"library|t")
    folder = _folder(tmp_path)
    archive = _zip(folder / "album.zip", {"Album/a.flac": b"a|t", "Album/b.flac": b"member b|t"})

    with (
        patch("app.services.organizer.get_track_metadata", return_value=META),
        patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
        caplog.at_level(logging.INFO),
    ):
        outcome = rig.ingestor.ingest(archive, imported_dir=folder / ".imported")

    assert outcome is ImportOutcome.IMPORTED
    assert not archive.exists()
    assert not (folder / ".imported").exists()
    assert rig.names() == ["a.flac", "b (2).flac", "b.flac"]
    assert (rig.folder / "b.flac").read_bytes() == b"library|t"


def test_an_archive_whose_member_meets_a_library_file_that_cannot_be_read_now_stays(
    tmp_path: Path, caplog: pytest.LogCaptureFixture, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The member's import is environmental (the library file it meets cannot be
    read now), so the archive stays where it is, neither set aside nor deleted,
    for a later try."""
    from unittest.mock import patch

    from tests.name_clash_rig import META, Rig

    rig = Rig(tmp_path, monkeypatch)
    rig.folder.mkdir(parents=True)
    existing = rig.folder / "b.flac"
    existing.write_bytes(b"library|untracked")
    rig.failures[existing] = "tool_missing"
    folder = _folder(tmp_path)
    archive = _zip(folder / "album.zip", {"Album/a.flac": b"a|t", "Album/b.flac": b"member b|t"})
    before = archive.read_bytes()

    with (
        patch("app.services.organizer.get_track_metadata", return_value=META),
        patch("app.services.organizer.extract_cover_art_bytes", return_value=None),
        caplog.at_level(logging.INFO),
    ):
        outcome = rig.ingestor.ingest(archive, imported_dir=folder / ".imported")

    assert outcome is ImportOutcome.TOOL_UNAVAILABLE
    assert archive.read_bytes() == before
    assert not (folder / ".imported").exists()
    assert sorted(p.name for p in rig.folder.iterdir()) == ["a.flac", "b.flac"]
    assert existing.read_bytes() == b"library|untracked"
    deferred = [r.getMessage() for r in caplog.records if r.name == "app.services.organizer"]
    assert "import deferred: the file under this name cannot be checked now" in deferred
    assert not any(str(tmp_path) in line for line in deferred)


def test_an_archive_set_aside_next_to_a_file_of_its_name_takes_the_next_free_name(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    folder = _folder(tmp_path)
    archive = _album_zip(folder)
    before = archive.read_bytes()
    (folder / ".imported").mkdir()
    other = folder / ".imported" / "album.zip"
    other.write_bytes(b"another file")

    outcome = _ingest(tmp_path, archive, caplog, _by_name({"b.flac": ImportOutcome.DUPLICATE}))

    assert outcome is ImportOutcome.IMPORTED
    assert not archive.exists()
    assert other.read_bytes() == b"another file"
    assert (folder / ".imported" / "album-2.zip").read_bytes() == before
    assert sorted(p.name for p in (folder / ".imported").iterdir()) == ["album-2.zip", "album.zip"]

"""A deletion whose master the system refuses by permission ends the item
``failed:permission_refused`` (its own code, so the app shows the one permission
sentence), with the operator's line naming the path and what was tried. Nothing
is journaled, moved or changed; any other rejection stays ``path_rejected``.
"""

import contextlib
import logging
import os
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import TYPE_CHECKING, NoReturn

import pytest

from app.core import permission_refusal
from app.services.file_ops import MoveResult
from tests.deletion_world import (
    World,
    accept_job,
    add_master,
    files_under,
    item,
    journal,
    live,
    make_executor,
    revision,
    tombstone,
)

if TYPE_CHECKING:
    from app.models.deletions import DeletionPreviewTarget

REL = "Radiohead/OK Computer/01 Lucky.flac"


@pytest.fixture
def fresh_names(monkeypatch: pytest.MonkeyPatch) -> None:
    """A fresh record of the paths already named, so a test counts its own lines."""
    monkeypatch.setattr(permission_refusal, "_named", permission_refusal.NamedPaths(limit=1000))


@contextlib.contextmanager
def _mode_000(path: Path) -> Iterator[None]:
    """``path`` at mode 000, its mode given back before the test ends."""
    if os.geteuid() == 0:
        pytest.skip("root is not stopped by a folder's mode")
    original = path.stat().st_mode & 0o7777
    path.chmod(0)
    try:
        yield
    finally:
        path.chmod(original)


def _lines(caplog: pytest.LogCaptureFixture) -> list[str]:
    return [
        r.getMessage()
        for r in caplog.records
        if r.name == "uvicorn.error" and "Permission refused" in r.getMessage()
    ]


def _disk(world: World) -> dict[str, bytes]:
    return {k: v for k, v in files_under(world.tmp).items() if not k.startswith("db.sqlite")}


def _delete_under(
    world: World, uuid_id: str, folder: Path, caplog: pytest.LogCaptureFixture
) -> tuple[str, int | None, dict[str, bytes]]:
    rev = revision(world, uuid_id)
    op = accept_job(world, (uuid_id, rev))
    before = _disk(world)
    with _mode_000(folder), caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        make_executor(world).run_one()
    return op, rev, before


def _assert_nothing_changed(world: World, uuid_id: str, op: str, rev: int | None) -> None:
    assert (item(world, op, uuid_id)["status"], item(world, op, uuid_id)["error"]) == (
        "failed",
        "permission_refused",
    )
    assert journal(world, uuid_id) is None
    assert revision(world, uuid_id) == rev and tombstone(world, uuid_id) is None
    assert live(world, uuid_id)
    assert (world.root(world.owner) / REL).read_bytes() == f"master {REL}".encode()


def test_a_library_folder_the_system_refuses_ends_permission_refused(
    world: World, caplog: pytest.LogCaptureFixture, fresh_names: None
) -> None:
    uuid_id = add_master(world, REL)

    op, rev, before = _delete_under(world, uuid_id, world.root(world.owner), caplog)

    _assert_nothing_changed(world, uuid_id, op, rev)
    assert _disk(world) == before
    assert _lines(caplog) == [
        f'Permission refused for user {world.owner} on "owner" in the music folder: the'
        ' server tried to enter the folder, and the system answered "Permission denied".'
    ]


def test_an_album_folder_the_system_refuses_names_the_file_it_could_not_read(
    world: World, caplog: pytest.LogCaptureFixture, fresh_names: None
) -> None:
    uuid_id = add_master(world, REL)

    op, rev, before = _delete_under(world, uuid_id, world.root(world.owner) / "Radiohead", caplog)

    _assert_nothing_changed(world, uuid_id, op, rev)
    assert _disk(world) == before
    assert _lines(caplog) == [
        f'Permission refused for user {world.owner} on "owner/Radiohead/OK Computer" in the music'
        " folder: the server tried to read the file's details, and the system answered"
        ' "Permission denied".'
    ]


def test_a_symlinked_folder_on_the_way_stays_path_rejected(
    world: World, tmp_path: Path, caplog: pytest.LogCaptureFixture, fresh_names: None
) -> None:
    outside = tmp_path / "outside"
    outside.mkdir()
    (outside / "01 Lucky.flac").write_bytes(b"not the library's file")
    uuid_id = add_master(world, "Radiohead/linked/01 Lucky.flac", create_file=False)
    (world.root(world.owner) / "Radiohead").mkdir()
    (world.root(world.owner) / "Radiohead" / "linked").symlink_to(outside, target_is_directory=True)
    op = accept_job(world, (uuid_id, revision(world, uuid_id)))

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        make_executor(world).run_one()

    assert (item(world, op, uuid_id)["status"], item(world, op, uuid_id)["error"]) == (
        "failed",
        "path_rejected",
    )
    assert _lines(caplog) == []


def test_a_master_outside_the_library_stays_path_rejected(
    world: World, tmp_path: Path, caplog: pytest.LogCaptureFixture, fresh_names: None
) -> None:
    from tests.track_paths import set_track_path

    elsewhere = tmp_path / "outside" / "secret.flac"
    elsewhere.parent.mkdir()
    elsewhere.write_bytes(b"not the library's file")
    uuid_id = add_master(world, REL)
    set_track_path(world.db, uuid_id, elsewhere)
    op = accept_job(world, (uuid_id, revision(world, uuid_id)))

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        make_executor(world).run_one()

    assert item(world, op, uuid_id)["error"] == "path_rejected"
    assert _lines(caplog) == []


def _move_answers(monkeypatch: pytest.MonkeyPatch, answer: Callable[[Path, Path], object]) -> None:
    """``file_ops.move_file`` as the deletion worker calls it, answering ``answer``
    (called with the source and the destination) in place of the real move."""
    from app.services import deletion_worker

    monkeypatch.setattr(deletion_worker.file_ops, "move_file", answer)


def _delete_with_move(
    world: World, uuid_id: str, caplog: pytest.LogCaptureFixture
) -> tuple[str, int | None]:
    rev = revision(world, uuid_id)
    op = accept_job(world, (uuid_id, rev))
    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        make_executor(world).run_one()
    return op, rev


def test_a_move_into_the_holding_folder_the_system_refuses_ends_permission_refused(
    world: World,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    from app.services.file_ops import MoveResult

    uuid_id = add_master(world, REL)
    _move_answers(
        monkeypatch,
        lambda src, dst: MoveResult(
            moved=False, refusal=PermissionError(13, "Permission denied", str(dst.parent))
        ),
    )
    before = _disk(world)

    op, rev = _delete_with_move(world, uuid_id, caplog)

    _assert_nothing_changed(world, uuid_id, op, rev)
    assert _disk(world) == before
    assert _lines(caplog) == [
        f'Permission refused for user {world.owner} on ".deleting/{world.owner}/{op}" in the music'
        " folder: the server tried to open the file for writing, and the system answered"
        ' "Permission denied".'
    ]


def test_a_refusal_that_names_no_path_is_told_with_the_masters_own_path(
    world: World,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    from app.services.file_ops import MoveResult

    uuid_id = add_master(world, REL)
    _move_answers(
        monkeypatch,
        lambda src, dst: MoveResult(moved=False, refusal=PermissionError(13, "Permission denied")),
    )

    op, rev = _delete_with_move(world, uuid_id, caplog)

    _assert_nothing_changed(world, uuid_id, op, rev)
    assert _lines(caplog) == [
        f'Permission refused for user {world.owner} on "owner/Radiohead/OK Computer/01 Lucky.flac"'
        " in the music folder: the server tried to open the file for writing, and the system"
        ' answered "Permission denied".'
    ]


def test_a_move_that_fails_for_another_reason_stays_rename(
    world: World,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    from app.services.file_ops import MoveResult

    uuid_id = add_master(world, REL)
    _move_answers(monkeypatch, lambda src, dst: MoveResult(moved=False))

    op, rev = _delete_with_move(world, uuid_id, caplog)

    assert (item(world, op, uuid_id)["status"], item(world, op, uuid_id)["error"]) == (
        "failed",
        "rename",
    )
    assert journal(world, uuid_id) is None
    assert live(world, uuid_id) and revision(world, uuid_id) == rev
    assert _lines(caplog) == []


def test_a_move_that_raises_a_permission_error_stays_rename(
    world: World,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    def raises(src: Path, dst: Path) -> NoReturn:
        raise PermissionError(13, "Permission denied", str(dst.parent))

    uuid_id = add_master(world, REL)
    _move_answers(monkeypatch, raises)

    op, _rev = _delete_with_move(world, uuid_id, caplog)

    assert item(world, op, uuid_id)["error"] == "rename"
    assert _lines(caplog) == []


# The verdict comes from the look that refused, not from a second walk.

_ALBUM = REL.rsplit("/", 1)[0]


def _script_lstat(
    monkeypatch: pytest.MonkeyPatch, world: World, answers: list[OSError | None]
) -> list[OSError | None]:
    """The first looks at the album folder of ``REL`` answer from ``answers`` in turn
    (an exception is raised, ``None`` lets the real look through); later looks are
    real. Nothing else is touched."""
    target = str(world.root(world.owner) / _ALBUM)
    real = os.lstat
    remaining = list(answers)

    def lstat(
        path: str | os.PathLike[str], *args: int | None, **kwargs: int | None
    ) -> os.stat_result:
        if str(path) == target and remaining:
            answer = remaining.pop(0)
            if answer is not None:
                raise answer
        return real(path, *args, **kwargs)

    monkeypatch.setattr(os, "lstat", lstat)
    return remaining


def _preview_row(world: World, uuid_id: str) -> "DeletionPreviewTarget":
    from app.library import Library
    from app.models.deletions import DeletionPreviewRequest
    from app.services import deletions

    library = Library(world.db, world.owner, root=world.root(world.owner))
    request = DeletionPreviewRequest(
        targets=[{"uuid_id": uuid_id, "base_revision": revision(world, uuid_id)}]
    )
    [row] = deletions.preview(library, request).targets
    return row


def _eacces() -> PermissionError:
    return PermissionError(13, "Permission denied")


def _eio() -> OSError:
    return OSError(5, "Input/output error")


def test_a_refusal_that_is_gone_at_the_second_look_still_ends_permission_refused(
    world: World,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    uuid_id = add_master(world, REL)
    op = accept_job(world, (uuid_id, revision(world, uuid_id)))
    _script_lstat(monkeypatch, world, [_eacces()])

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        make_executor(world).run_one()

    assert (item(world, op, uuid_id)["status"], item(world, op, uuid_id)["error"]) == (
        "failed",
        "permission_refused",
    )
    assert _lines(caplog) == [
        f'Permission refused for user {world.owner} on "owner/Radiohead/OK Computer" in the music'
        " folder: the server tried to read the file's details, and the system answered"
        ' "Permission denied".'
    ]


def test_an_io_fault_then_a_refusal_ends_path_rejected_and_names_nothing(
    world: World,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    uuid_id = add_master(world, REL)
    op = accept_job(world, (uuid_id, revision(world, uuid_id)))
    remaining = _script_lstat(monkeypatch, world, [_eio(), _eacces()])

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        make_executor(world).run_one()

    assert item(world, op, uuid_id)["error"] == "path_rejected"
    assert remaining, "a second look at the folder was made after the first refused"
    assert _lines(caplog) == []


def test_a_preview_names_the_refusal_of_its_one_look_even_when_it_is_gone_after(
    world: World,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    uuid_id = add_master(world, REL)
    _script_lstat(monkeypatch, world, [_eacces()])

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        row = _preview_row(world, uuid_id)

    assert (row.master_error, row.master_exists) == ("permission_refused", None)
    assert _lines(caplog) == [
        f'Permission refused for user {world.owner} on "owner/Radiohead/OK Computer" in the music'
        " folder: the server tried to read the file's details, and the system answered"
        ' "Permission denied".'
    ]


def test_a_preview_whose_look_met_an_io_fault_names_no_permission(
    world: World,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    uuid_id = add_master(world, REL)
    remaining = _script_lstat(monkeypatch, world, [_eio(), _eacces()])

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        row = _preview_row(world, uuid_id)

    assert (row.master_error, row.master_exists) == (None, None)
    assert remaining, "a second look at the folder was made after the first refused"
    assert _lines(caplog) == []


def _refuse_the_moves_own_look(
    monkeypatch: pytest.MonkeyPatch, master: str, error: OSError
) -> None:
    """The look ``file_ops.move_file`` itself makes at the master meets ``error``;
    every other look, the worker's own before it included, is real."""
    from app.services import deletion_worker

    real_lstat = os.lstat
    real_move = deletion_worker.file_ops.move_file
    inside: list[bool] = []

    def lstat(
        path: str | os.PathLike[str], *args: int | None, **kwargs: int | None
    ) -> os.stat_result:
        if inside and str(path) == master:
            raise error
        return real_lstat(path, *args, **kwargs)

    def move_file(source: Path, destination: Path) -> MoveResult:
        inside.append(True)
        try:
            return real_move(source, destination)
        finally:
            inside.pop()

    monkeypatch.setattr(os, "lstat", lstat)
    monkeypatch.setattr(deletion_worker.file_ops, "move_file", move_file)


def test_a_master_the_move_is_refused_a_look_at_ends_permission_refused_untouched(
    world: World,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    # The worker's own look at the master succeeds; the move's look, a moment
    # later, is refused (access taken away in between).
    uuid_id = add_master(world, REL)
    master = str(world.root(world.owner) / REL)
    op = accept_job(world, (uuid_id, revision(world, uuid_id)))
    _refuse_the_moves_own_look(monkeypatch, master, _eacces())

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        make_executor(world).run_one()

    monkeypatch.undo()
    row = item(world, op, uuid_id)
    assert (row["status"], row["error"]) == ("failed", "permission_refused")
    assert journal(world, uuid_id) is None and tombstone(world, uuid_id) is None
    assert live(world, uuid_id)
    assert (world.root(world.owner) / REL).read_bytes() == f"master {REL}".encode()
    assert _lines(caplog) == [
        f'Permission refused for user {world.owner} on "owner/Radiohead/OK Computer/01 Lucky.flac"'
        " in the music folder: the server tried to open the file for writing, and the system"
        ' answered "Permission denied".'
    ]


def test_a_master_the_move_cannot_look_at_for_another_reason_stays_rename(
    world: World,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
    fresh_names: None,
) -> None:
    uuid_id = add_master(world, REL)
    master = str(world.root(world.owner) / REL)
    op = accept_job(world, (uuid_id, revision(world, uuid_id)))
    _refuse_the_moves_own_look(monkeypatch, master, _eio())

    with caplog.at_level(logging.WARNING, logger="uvicorn.error"):
        make_executor(world).run_one()

    monkeypatch.undo()
    row = item(world, op, uuid_id)
    assert (row["status"], row["error"]) == ("failed", "rename")
    assert live(world, uuid_id)
    assert _lines(caplog) == []

"""The reserved, bounded unpack of an import-folder
archive. The inspection rules are tested once (``test_upload_zip_inspect.py``,
``test_archive_inspect_formats.py``) and the byte counters once
(``test_upload_zip_stream.py``); here only what this module adds: only the
audio entries are written, into a fresh ``unpack-<hex>`` folder of the owner's
workspace; the worst case is reserved first (purpose ``import_unpack``) and
released on every exit; refusals are remembered by the file's identity and the
limits in effect; and the startup sweep removes only the server's own unpack
folders."""

import builtins
import errno
import io
import logging
import os
import re
import zipfile
from collections.abc import Callable
from pathlib import Path
from typing import TYPE_CHECKING, BinaryIO, Literal, NoReturn

import pytest

from app.services import import_archive
from app.services.import_archive import (
    REFUSAL_CODES,
    ArchiveNoSpace,
    ArchiveRefused,
    ArchiveStopped,
    ArchiveUnpacker,
    ArchiveWriteFailed,
    sweep_workspace,
)
from app.services.storage_ledger import IMPORT_UNPACK, StorageLedger
from app.services.upload_zip import ArchiveLimits, ArchivePlan, Member
from tests.archive_builders import Members, rar4, rar5, write_rar, write_tar
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.owned_database import add_test_user
from tests.rows import must
from tests.upload_commit_fixtures import make_ledger
from tests.upload_zip_fixtures import (
    Entry,
    build_zip,
    corrupt_member_data,
    tiny_limits,
)

if TYPE_CHECKING:
    from _typeshed import StrPath

A, B = b"A" * 300, b"B" * 200
UNPACK = re.compile(r"^unpack-[0-9a-f]{32}$")


@pytest.fixture
def owner(db: OwnedTestDatabase) -> int:
    return add_test_user(db, "sam")


def _unpacker(
    db: OwnedTestDatabase,
    tmp_path: Path,
    owner: int,
    *,
    free: int = 10**12,
    limits: ArchiveLimits | Callable[[], ArchiveLimits] | None = None,
    ledger: StorageLedger | Literal["real"] | None = "real",
) -> ArchiveUnpacker:
    lim = limits or tiny_limits()
    return ArchiveUnpacker(
        owner_id=owner,
        ledger=make_ledger(db, tmp_path, free=free) if ledger == "real" else ledger,
        limits=(lambda: lim) if not callable(lim) else lim,
        chunk_size=7,
    )


def _rows(db: OwnedTestDatabase) -> list[dict]:
    return sql(db, "SELECT owner_id, purpose, bytes FROM storage_reservations")


def _album_zip(path: Path, **extra: bytes) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    entries = [Entry("Album/a.flac", A), Entry("Album/cover.jpg", b"jpeg"), Entry("Album/b.mp3", B)]
    return build_zip(path, entries + [Entry(n, d) for n, d in extra.items()])


def _never() -> bool:
    return False


def _disk_cost(*sizes: int) -> int:
    """What the reservation must cover for these written files: each file's
    bytes rounded up to a 4 KiB block, plus one block for its inode and one
    for the folder it is unpacked into (every member gets its own
    folder, whatever its path in the archive)."""
    return sum(-(-n // 4096) * 4096 + 2 * 4096 for n in sizes)


# --- what is written ---------------------------------------------------------


def _zip(p: Path) -> Path:
    return _album_zip(p)


def _tar(p: Path) -> Path:
    return write_tar(p, [("Album/a.flac", A), ("Album/cover.jpg", b"jpeg"), ("Album/b.mp3", B)])


def _tgz(p: Path) -> Path:
    return write_tar(
        p, [("Album/a.flac", A), ("Album/cover.jpg", b"jpeg"), ("Album/b.mp3", B)], mode="w:gz"
    )


def _rar(build: Callable[[Members], tuple[bytes, list[int], int]]) -> Callable[[Path], Path]:
    return lambda p: write_rar(
        p, [("Album/a.flac", A), ("Album/cover.jpg", b"jpeg"), ("Album/b.mp3", B)], build=build
    )


@pytest.mark.parametrize(
    "name,make",
    [
        ("a.zip", _zip),
        ("a.tar", _tar),
        ("a.tar.gz", _tgz),
        ("a.rar", _rar(rar5)),
        ("b.rar", _rar(rar4)),
    ],
)
def test_only_the_audio_entries_are_written_into_a_fresh_unpack_folder(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, name: str, make: Callable[[Path], Path]
) -> None:
    archive = make(tmp_path / "import" / name)
    workspace = tmp_path / "workspace" / f"u{owner}"

    with _unpacker(db, tmp_path, owner).unpack(archive, workspace, should_stop=_never) as unpacked:
        assert unpacked.folder.parent == workspace and UNPACK.match(unpacked.folder.name)
        # Each member in a folder of its own, named by its
        # position, whatever its path in the archive (no deep trees).
        assert unpacked.files == (unpacked.folder / "0" / "a.flac", unpacked.folder / "1" / "b.mp3")
        assert [f.read_bytes() for f in unpacked.files] == [A, B]
        assert sorted(str(p.relative_to(unpacked.folder)) for p in unpacked.folder.rglob("*")) == [
            "0",
            "0/a.flac",
            "1",
            "1/b.mp3",
        ]
        folder = unpacked.folder

    assert not folder.exists()
    assert list(workspace.iterdir()) == []


def test_two_unpacks_of_one_archive_use_different_folders(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    archive = _album_zip(tmp_path / "a.zip")
    unpacker = _unpacker(db, tmp_path, owner)
    workspace = tmp_path / "ws"

    with (
        unpacker.unpack(archive, workspace, should_stop=_never) as first,
        unpacker.unpack(archive, workspace, should_stop=_never) as second,
    ):
        assert first.folder != second.folder
        assert first.files[0].read_bytes() == second.files[0].read_bytes() == A


# --- the reservation -----------------------------------------------------------


def test_the_worst_case_is_reserved_while_copying_and_released_once_on_disk(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    """The reservation covers the copy only. Once the bytes
    are on disk the free space shows them, so holding it through the import
    would count them twice and refuse other users' work."""
    archive = _album_zip(tmp_path / "a.zip")
    during_copy = []

    def look() -> bool:
        if not during_copy:
            during_copy.append(_rows(db))
        return False

    with _unpacker(db, tmp_path, owner).unpack(
        archive, tmp_path / "ws", should_stop=look
    ) as unpacked:
        # The audio entries' disk cost; the non-audio entry is never written.
        assert during_copy == [
            [{"owner_id": owner, "purpose": IMPORT_UNPACK, "bytes": _disk_cost(len(A), len(B))}]
        ]
        assert _rows(db) == []
        folder = unpacked.folder

    assert not folder.exists()
    assert _rows(db) == []


def test_the_ledger_is_the_one_the_unpacker_was_given(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    """The free space read is the workspace disk's: whatever ledger the
    pipeline built for it (here a fake disk one byte short)."""
    archive = _album_zip(tmp_path / "a.zip")

    with (
        pytest.raises(ArchiveNoSpace) as ei,
        _unpacker(db, tmp_path, owner, free=_disk_cost(len(A), len(B)) - 1).unpack(
            archive, tmp_path / "ws", should_stop=_never
        ),
    ):
        pytest.fail("unpacked without space")

    assert ei.value.code == "insufficient_storage"
    assert _rows(db) == []
    assert not (tmp_path / "ws").exists() or list((tmp_path / "ws").iterdir()) == []


def test_two_archives_whose_reservations_exceed_the_free_space_do_not_both_unpack(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    first = _album_zip(tmp_path / "first.zip")
    second = _album_zip(tmp_path / "second.zip")
    unpacker = _unpacker(db, tmp_path, owner, free=_disk_cost(len(A), len(B)) * 2 - 1)
    during_copy = []

    def second_while_the_first_copies() -> bool:
        if not during_copy:
            with (
                pytest.raises(ArchiveNoSpace),
                unpacker.unpack(second, tmp_path / "ws", should_stop=_never),
            ):
                pytest.fail("both unpacked")
            during_copy.append(len(_rows(db)))
        return False

    with unpacker.unpack(first, tmp_path / "ws", should_stop=second_while_the_first_copies):
        assert during_copy == [1]

    # Not remembered: once the first is done, the second unpacks.
    with unpacker.unpack(second, tmp_path / "ws", should_stop=_never) as unpacked:
        assert [f.read_bytes() for f in unpacked.files] == [A, B]
    assert _rows(db) == []


class Boom(Exception):
    pass


def test_the_reservation_is_released_when_the_body_raises(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    archive = _album_zip(tmp_path / "a.zip")

    with (
        pytest.raises(Boom),
        _unpacker(db, tmp_path, owner).unpack(
            archive, tmp_path / "ws", should_stop=_never
        ) as unpacked,
    ):
        folder = unpacked.folder
        raise Boom

    assert not folder.exists()
    assert _rows(db) == []


def test_a_stop_request_while_copying_stops_and_releases(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    archive = _album_zip(tmp_path / "a.zip")
    calls = []

    def stop_after_a_few() -> bool:
        calls.append(1)
        return len(calls) > 3

    with (
        pytest.raises(ArchiveStopped),
        _unpacker(db, tmp_path, owner).unpack(
            archive, tmp_path / "ws", should_stop=stop_after_a_few
        ),
    ):
        pytest.fail("unpacked despite the stop")

    assert _rows(db) == []
    assert list((tmp_path / "ws").iterdir()) == []


def test_a_copy_never_writes_more_than_was_reserved(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    """An entry whose real size exceeds its declared size is stopped at its
    declared size (each member's cap is its own declared size, so a
    copy can never pass the reservation); the archive is refused as corrupt."""
    archive = build_zip(tmp_path / "a.zip", [Entry("a.flac", A)])
    monkeypatch.setattr(
        import_archive,
        "inspect",
        lambda path, limits, **kw: ArchivePlan((Member(0, "a.flac", 10, len(A)),), 0),
    )
    with (
        pytest.raises(ArchiveRefused) as ei,
        _unpacker(db, tmp_path, owner).unpack(archive, tmp_path / "ws", should_stop=_never),
    ):
        pytest.fail("unpacked beyond the reservation")

    assert ei.value.code == "corrupt"
    assert _rows(db) == []
    assert list((tmp_path / "ws").iterdir()) == []


# --- refusals ------------------------------------------------------------------


def test_an_inspection_refusal_creates_nothing_and_reserves_nothing(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    archive = tmp_path / "a.zip"
    archive.write_bytes(b"not a zip")

    with (
        pytest.raises(ArchiveRefused) as ei,
        _unpacker(db, tmp_path, owner).unpack(archive, tmp_path / "ws", should_stop=_never),
    ):
        pytest.fail("unpacked a refused archive")

    assert ei.value.code == "invalid" and ei.value.code in REFUSAL_CODES
    assert not ei.value.remembered
    assert _rows(db) == []
    assert not (tmp_path / "ws").exists() or list((tmp_path / "ws").iterdir()) == []


def _ordered_unpacker(
    db: OwnedTestDatabase,
    tmp_path: Path,
    owner: int,
    monkeypatch: pytest.MonkeyPatch,
    order: list[object],
) -> ArchiveUnpacker:
    """An unpacker whose inspection and reservation note themselves in ``order``."""
    ledger = make_ledger(db, tmp_path)
    real_inspect, real_reserve = import_archive.inspect, ledger.reserve
    monkeypatch.setattr(
        import_archive, "inspect", lambda *a, **k: order.append("inspect") or real_inspect(*a, **k)
    )
    monkeypatch.setattr(
        ledger, "reserve", lambda **kw: order.append("reserve") or real_reserve(**kw)
    )
    return _unpacker(db, tmp_path, owner, ledger=ledger)


def test_after_the_inspection_is_called_once_between_the_inspection_and_the_reservation(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = _album_zip(tmp_path / "a.zip")
    order = []

    def after(plan: ArchivePlan) -> None:
        order.append(("after", sorted(m.name for m in plan.members)))

    with _ordered_unpacker(db, tmp_path, owner, monkeypatch, order).unpack(
        archive, tmp_path / "ws", should_stop=_never, after_inspection=after
    ) as unpacked:
        assert len(unpacked.files) == 2

    assert order == ["inspect", ("after", ["Album/a.flac", "Album/b.mp3"]), "reserve"]


def test_after_the_inspection_is_not_called_when_the_inspection_refuses(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = tmp_path / "a.zip"
    archive.write_bytes(b"not a zip")
    order = []

    with (
        pytest.raises(ArchiveRefused),
        _ordered_unpacker(db, tmp_path, owner, monkeypatch, order).unpack(
            archive,
            tmp_path / "ws",
            should_stop=_never,
            after_inspection=lambda plan: order.append("after"),
        ),
    ):
        pytest.fail("unpacked a refused archive")

    assert order == ["inspect"]


def test_a_raise_after_the_inspection_reserves_nothing_and_unpacks_nothing(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = _album_zip(tmp_path / "a.zip")
    order = []

    def after(plan: ArchivePlan) -> NoReturn:
        raise ArchiveStopped()

    with (
        pytest.raises(ArchiveStopped),
        _ordered_unpacker(db, tmp_path, owner, monkeypatch, order).unpack(
            archive, tmp_path / "ws", should_stop=_never, after_inspection=after
        ),
    ):
        pytest.fail("unpacked after the caller ended it")

    assert order == ["inspect"]
    assert _rows(db) == []
    assert not (tmp_path / "ws").exists() or list((tmp_path / "ws").iterdir()) == []


def test_a_copy_time_refusal_removes_the_folder_and_releases(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    archive = build_zip(tmp_path / "a.zip", [Entry("a.flac", A), Entry("b.flac", B)])
    corrupt_member_data(archive, "b.flac")

    with (
        pytest.raises(ArchiveRefused) as ei,
        _unpacker(db, tmp_path, owner).unpack(archive, tmp_path / "ws", should_stop=_never),
    ):
        pytest.fail("unpacked a corrupt archive")

    assert ei.value.code == "corrupt"
    assert _rows(db) == []
    assert list((tmp_path / "ws").iterdir()) == []


def test_two_entries_whose_archive_paths_clash_are_both_written(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    """Each member has its own folder, so ``a.flac`` and
    ``a.flac/b.mp3`` do not clash."""
    archive = build_zip(tmp_path / "a.zip", [Entry("a.flac", A), Entry("a.flac/b.mp3", B)])

    with _unpacker(db, tmp_path, owner).unpack(
        archive, tmp_path / "ws", should_stop=_never
    ) as unpacked:
        assert [(f.name, f.read_bytes()) for f in unpacked.files] == [("a.flac", A), ("b.mp3", B)]


def test_the_refusal_codes_are_the_ten_upload_codes() -> None:
    assert (
        frozenset(
            {
                "invalid",
                "corrupt",
                "unsafe_path",
                "unsafe_member",
                "encrypted",
                "unsupported_compression",
                "duplicate_names",
                "nested",
                "too_many_members",
                "ratio_exceeded",
            }
        )
        == REFUSAL_CODES
    )


# --- the refusal memory ---------------------------------------------------------


def _spy_inspect(monkeypatch: pytest.MonkeyPatch) -> list[Path]:
    calls = []
    real = import_archive.inspect
    # The unpack may hand the inspection its open file rather than the path.
    monkeypatch.setattr(
        import_archive,
        "inspect",
        lambda path, limits, **kw: (
            calls.append(Path(path if isinstance(path, os.PathLike) else path.name))
            or real(path, limits, **kw)
        ),
    )
    return calls


def _refused(unpacker: ArchiveUnpacker, archive: Path, tmp_path: Path) -> ArchiveRefused:
    with (
        pytest.raises(ArchiveRefused) as ei,
        unpacker.unpack(archive, tmp_path / "ws", should_stop=_never),
    ):
        pytest.fail("unpacked")
    return ei.value


def test_a_refused_archive_is_not_inspected_again_while_it_is_unchanged(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = build_zip(
        tmp_path / "a.zip", [Entry(f"{i}.flac", b"x") for i in range(9)]
    )  # 9 > 8 entries
    calls = _spy_inspect(monkeypatch)
    unpacker = _unpacker(db, tmp_path, owner)

    first = _refused(unpacker, archive, tmp_path)
    second = _refused(unpacker, archive, tmp_path)

    assert (first.code, first.remembered) == ("too_many_members", False)
    assert (second.code, second.remembered) == ("too_many_members", True)
    assert calls == [archive]


def test_a_changed_archive_is_inspected_again(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = build_zip(tmp_path / "a.zip", [Entry(f"{i}.flac", b"x") for i in range(9)])
    calls = _spy_inspect(monkeypatch)
    unpacker = _unpacker(db, tmp_path, owner)
    _refused(unpacker, archive, tmp_path)

    build_zip(tmp_path / "a.zip", [Entry("0.flac", b"x")])
    with unpacker.unpack(archive, tmp_path / "ws", should_stop=_never) as unpacked:
        assert len(unpacked.files) == 1

    assert calls == [archive, archive]


def test_a_raised_limit_applies_to_the_next_attempt(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The limits are read for each archive; the memory is keyed by them too,
    so raising a setting admits an archive refused before."""
    archive = build_zip(tmp_path / "a.zip", [Entry(f"{i}.flac", b"x") for i in range(9)])
    current = {"limits": tiny_limits()}
    unpacker = _unpacker(db, tmp_path, owner, limits=lambda: current["limits"])
    assert _refused(unpacker, archive, tmp_path).code == "too_many_members"

    current["limits"] = tiny_limits(max_archive_entries=9)
    with unpacker.unpack(archive, tmp_path / "ws", should_stop=_never) as unpacked:
        assert len(unpacked.files) == 9


def test_no_space_is_not_remembered(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = _album_zip(tmp_path / "a.zip")
    calls = _spy_inspect(monkeypatch)
    unpacker = _unpacker(db, tmp_path, owner, free=10)
    for _ in range(2):
        with (
            pytest.raises(ArchiveNoSpace),
            unpacker.unpack(archive, tmp_path / "ws", should_stop=_never),
        ):
            pass

    assert calls == [archive, archive]


def test_too_many_links_for_a_folder_is_a_remembered_refusal_and_removes_the_unpack(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = build_zip(tmp_path / "a.zip", [Entry(f"{i}.mp3", A) for i in range(3)])
    real_mkdir: Callable[..., None] = Path.mkdir

    def mkdir(self: Path, *args: int, **kwargs: int) -> None:
        if self.name == "1" and UNPACK.match(self.parent.name):  # the second member's folder
            raise OSError(errno.EMLINK, "Too many links")
        return real_mkdir(self, *args, **kwargs)

    monkeypatch.setattr(Path, "mkdir", mkdir)
    calls = _spy_inspect(monkeypatch)
    unpacker = _unpacker(db, tmp_path, owner)

    first = _refused(unpacker, archive, tmp_path)
    second = _refused(unpacker, archive, tmp_path)

    assert (first.code, first.remembered) == ("too_many_members", False)
    assert (second.code, second.remembered) == ("too_many_members", True)
    assert calls == [archive]
    assert not [p for p in (tmp_path / "ws").iterdir() if UNPACK.match(p.name)]
    assert _rows(db) == []


# --- the startup sweep ---------------------------------------------------------


def test_the_sweep_removes_only_the_servers_own_unpack_folders(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    root = tmp_path / "data" / "workspace"
    outside = tmp_path / "outside"
    (outside / ("unpack-" + "c" * 32)).mkdir(parents=True)
    (outside / ("unpack-" + "c" * 32) / "keep.flac").write_bytes(b"keep")
    ours = root / "u1" / ("unpack-" + "a" * 32)
    (ours / "Album").mkdir(parents=True)
    (ours / "Album" / "a.flac").write_bytes(b"x")
    (root / "u1" / "foreign.txt").write_text("not ours")
    (root / "u1" / "old-album").mkdir()
    (root / "u2").mkdir()
    os.symlink(outside / ("unpack-" + "c" * 32), root / "u2" / ("unpack-" + "b" * 32))
    os.symlink(outside, root / "u3")
    (root / "stray.zip").write_bytes(b"x")

    with caplog.at_level(logging.INFO):
        sweep_workspace(root)

    assert not ours.exists()
    assert (root / "u1" / "foreign.txt").exists() and (root / "u1" / "old-album").is_dir()
    assert (root / "u2" / ("unpack-" + "b" * 32)).is_symlink()
    assert (root / "u3").is_symlink() and (root / "stray.zip").exists()
    assert (outside / ("unpack-" + "c" * 32) / "keep.flac").read_bytes() == b"keep"
    lines = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
    assert len(lines) == 1, lines
    assert "holds 5 entries" in lines[0]  # foreign.txt, old-album, the two symlinks, stray.zip
    assert str(tmp_path) not in lines[0] and "foreign" not in lines[0] and "stray" not in lines[0]


def test_the_sweep_of_a_clean_or_missing_workspace_says_nothing(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    (tmp_path / "workspace" / "u1").mkdir(parents=True)
    with caplog.at_level(logging.INFO):
        sweep_workspace(tmp_path / "workspace")
        sweep_workspace(tmp_path / "missing")

    assert [r for r in caplog.records if r.name == "uvicorn.error"] == []
    assert (tmp_path / "workspace" / "u1").is_dir()


def test_a_member_with_a_very_long_name_is_written_under_a_short_name(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    """One member whose base name the disk cannot hold does not decide the
    fate of the whole archive: it is written under a name that fits."""
    long_name = "t" * (300 - len(".flac")) + ".flac"
    assert len(long_name.encode("utf-8")) == 300
    archive = build_zip(tmp_path / "a.zip", [Entry("a.flac", A), Entry(long_name, B)])

    with _unpacker(db, tmp_path, owner).unpack(
        archive, tmp_path / "ws", should_stop=_never
    ) as unpacked:
        assert next(f.name for f in unpacked.files) == "a.flac"
        assert len(unpacked.files) == 2
        second = unpacked.files[1]
        assert len(second.name.encode("utf-8")) <= 255 and second.name.endswith(".flac")
        assert second.read_bytes() == B


# --- the copy and its refusals ----------------------------------------------------


def test_r1_5_a_name_the_disk_cannot_hold_is_a_remembered_refusal(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = build_zip(tmp_path / "a.zip", [Entry("a.mp3", A)])
    real_open = builtins.open

    def refusing_open(
        file: "StrPath", mode: str = "r", *args: object, **kwargs: object
    ) -> object:  # the disk itself refuses the name
        if mode == "xb" and UNPACK.match(Path(file).parent.parent.name):
            raise OSError(errno.ENAMETOOLONG, "File name too long")
        # Reason: the stand-in forwards whatever arguments open was given.
        return real_open(file, mode, *args, **kwargs)  # pyright: ignore[reportArgumentType, reportCallIssue]

    monkeypatch.setattr(builtins, "open", refusing_open)
    calls = _spy_inspect(monkeypatch)
    unpacker = _unpacker(db, tmp_path, owner)

    first = _refused(unpacker, archive, tmp_path)
    second = _refused(unpacker, archive, tmp_path)

    assert (first.code, second.code, second.remembered) == ("invalid", "invalid", True)
    assert calls == [archive]
    assert _rows(db) == []


@pytest.mark.parametrize("name,make", [("a.zip", _zip), ("a.tar", _tar), ("a.tar.gz", _tgz)])
def test_r1_7_the_copy_reads_the_file_that_was_inspected(
    db: OwnedTestDatabase,
    tmp_path: Path,
    owner: int,
    monkeypatch: pytest.MonkeyPatch,
    name: str,
    make: Callable[[Path], Path],
) -> None:
    """The archive is opened once: a file swapped in at the path between the
    inspection and the copy is never read (the ingestor then sees the change)."""
    archive = make(tmp_path / "import" / name)
    real: Callable[..., ArchivePlan] = import_archive.inspect

    def inspect_then_swap(
        source: str | os.PathLike[str] | BinaryIO, limits: ArchiveLimits, **kw: object
    ) -> ArchivePlan:
        plan = real(source, limits, **kw)
        swapped = archive.with_name("swap" + name)
        build_zip(swapped, [Entry("z.mp3", b"Z" * 50)])
        os.replace(swapped, archive)
        return plan

    monkeypatch.setattr(import_archive, "inspect", inspect_then_swap)

    with _unpacker(db, tmp_path, owner).unpack(
        archive, tmp_path / "ws", should_stop=_never
    ) as unpacked:
        assert [f.read_bytes() for f in unpacked.files] == [A, B]


def test_r1_8_a_planned_entry_the_copy_never_reaches_is_a_refusal(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = _tar(tmp_path / "a.tar")
    real = import_archive.inspect
    monkeypatch.setattr(
        import_archive,
        "inspect",
        lambda path, limits, **kw: ArchivePlan(
            (*real(path, limits, **kw).members, Member(99, "ghost.mp3", 10, 10)), 0
        ),
    )

    with (
        pytest.raises(ArchiveRefused) as ei,
        _unpacker(db, tmp_path, owner).unpack(archive, tmp_path / "ws", should_stop=_never),
    ):
        pytest.fail("a planned entry was never written")

    assert ei.value.code == "corrupt"
    assert _rows(db) == []


def test_r1_10_a_failed_release_does_not_replace_the_outcome(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, caplog: pytest.LogCaptureFixture
) -> None:
    archive = _album_zip(tmp_path / "a.zip")
    unpacker = _unpacker(db, tmp_path, owner)

    def release(reservation_id: int) -> NoReturn:
        raise RuntimeError("database is locked")

    must(unpacker._ledger).release = release
    with (
        caplog.at_level(logging.INFO),
        unpacker.unpack(archive, tmp_path / "ws", should_stop=_never) as unpacked,
    ):
        files = unpacked.files

    assert len(files) == 2
    lines = [r.getMessage() for r in caplog.records if r.name == "uvicorn.error"]
    assert lines == ["storage reservation not released (RuntimeError)"]


# --- a read error that can pass is not a remembered refusal ------------


def _fails_once(
    monkeypatch: pytest.MonkeyPatch, owner_obj: object, name: str, err: int
) -> list[bool]:
    real = getattr(owner_obj, name, None) or getattr(builtins, name)
    failed: list[bool] = []

    def wrapper(*args: object, **kwargs: object) -> object:
        if not failed:
            failed.append(True)
            raise OSError(err, os.strerror(err))
        return real(*args, **kwargs)

    monkeypatch.setattr(owner_obj, name, wrapper, raising=False)
    return failed


@pytest.mark.parametrize("kind", ["zip", "tar"])
def test_a_passing_read_error_while_inspecting_is_tried_again(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch, kind: str
) -> None:
    if kind == "zip":
        archive = _album_zip(tmp_path / "a.zip")
        failed = _fails_once(monkeypatch, zipfile, "_EndRecData", errno.EIO)
    else:
        archive = _tar(tmp_path / "a.tar")
        failed = _fails_once(monkeypatch, import_archive, "_list", errno.EIO)
    unpacker = _unpacker(db, tmp_path, owner)

    with (
        pytest.raises(ArchiveWriteFailed),
        unpacker.unpack(archive, tmp_path / "ws", should_stop=_never),
    ):
        pytest.fail("unpacked")

    assert failed
    assert not unpacker.remembered(archive)
    assert _rows(db) == []
    with unpacker.unpack(archive, tmp_path / "ws", should_stop=_never) as unpacked:
        assert len(unpacked.files) == 2


@pytest.mark.parametrize("err", [errno.EMFILE, errno.EIO])
def test_a_passing_error_opening_the_archive_is_tried_again(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch, err: int
) -> None:
    archive = _album_zip(tmp_path / "a.zip")
    failed = _fails_once(monkeypatch, import_archive, "open", err)
    unpacker = _unpacker(db, tmp_path, owner)

    with (
        pytest.raises(ArchiveWriteFailed),
        unpacker.unpack(archive, tmp_path / "ws", should_stop=_never),
    ):
        pytest.fail("unpacked")

    assert failed
    assert not unpacker.remembered(archive)
    with unpacker.unpack(archive, tmp_path / "ws", should_stop=_never) as unpacked:
        assert len(unpacked.files) == 2


@pytest.mark.parametrize(
    "err",
    [
        errno.EIO,
        errno.EMFILE,
        errno.ENFILE,
        errno.ENOMEM,
        errno.EAGAIN,
        errno.EACCES,
        errno.ENXIO,
        errno.ENODEV,
        errno.ESTALE,
        errno.ETIMEDOUT,
        errno.ECONNRESET,
        errno.EHOSTDOWN,
        errno.EHOSTUNREACH,
        errno.ENETDOWN,
        errno.ENETUNREACH,
    ],
    ids=errno.errorcode.get,
)
def test_a_passing_read_error_reported_by_libarchive_is_tried_again(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch, err: int
) -> None:
    """libarchive reports a failed read as ArchiveError carrying the errno (a RAR,
    or a tar it lists): environmental, like the same OSError."""
    from libarchive.exception import ArchiveError

    archive = _tar(tmp_path / "a.tar")
    real: Callable[..., ArchivePlan] = import_archive._list
    failed = []

    def fails_once(*args: object, **kwargs: object) -> ArchivePlan:
        if not failed:
            failed.append(True)
            raise ArchiveError("read failed", errno=err)
        return real(*args, **kwargs)

    monkeypatch.setattr(import_archive, "_list", fails_once)
    unpacker = _unpacker(db, tmp_path, owner)

    with (
        pytest.raises(ArchiveWriteFailed),
        unpacker.unpack(archive, tmp_path / "ws", should_stop=_never),
    ):
        pytest.fail("unpacked")

    assert failed
    assert not unpacker.remembered(archive)
    with unpacker.unpack(archive, tmp_path / "ws", should_stop=_never) as unpacked:
        assert len(unpacked.files) == 2


# -1 is libarchive's ARCHIVE_ERRNO_MISC; EILSEQ and EINVAL are its numbers for a bad file format
# and a programmer's error.
@pytest.mark.parametrize("err", [-1, errno.EILSEQ, errno.EINVAL], ids=["misc", "format", "use"])
def test_libarchives_own_errnos_for_a_broken_archive_are_a_refusal(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch, err: int
) -> None:
    from libarchive.exception import ArchiveError

    def fails(*args: object, **kwargs: object) -> NoReturn:
        raise ArchiveError("broken", errno=err)

    monkeypatch.setattr(import_archive, "_list", fails)
    unpacker = _unpacker(db, tmp_path, owner)
    archive = _tar(tmp_path / "a.tar")

    with (
        pytest.raises(ArchiveRefused),
        unpacker.unpack(archive, tmp_path / "ws", should_stop=_never),
    ):
        pytest.fail("unpacked")

    assert unpacker.remembered(archive)


@pytest.mark.parametrize("kind", ["zip", "tar"])
def test_a_passing_read_error_while_copying_is_tried_again(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch, kind: str
) -> None:
    from libarchive.exception import ArchiveError

    archive = _album_zip(tmp_path / "a.zip") if kind == "zip" else _tar(tmp_path / "a.tar")
    failed: list[bool] = []
    if kind == "zip":
        real_end = vars(zipfile)["_EndRecData"]
        real_copy = vars(ArchiveUnpacker)["_copy"]
        copying: list[bool] = []

        def copy(*args: object) -> object:
            copying.append(True)
            return real_copy(*args)

        def fails_in_the_copy(*args: object) -> object:
            if copying and not failed:
                failed.append(True)
                raise OSError(errno.EIO, os.strerror(errno.EIO))
            return real_end(*args)

        monkeypatch.setattr(ArchiveUnpacker, "_copy", copy)
        monkeypatch.setattr(zipfile, "_EndRecData", fails_in_the_copy)
    else:
        real_reads = vars(ArchiveUnpacker)["_listed_reads"]

        def fails_once(*args: object) -> object:
            if not failed:
                failed.append(True)
                raise ArchiveError("read failed", errno=errno.EIO)
            return real_reads(*args)

        monkeypatch.setattr(ArchiveUnpacker, "_listed_reads", fails_once)
    unpacker = _unpacker(db, tmp_path, owner)

    with (
        pytest.raises(ArchiveWriteFailed),
        unpacker.unpack(archive, tmp_path / "ws", should_stop=_never),
    ):
        pytest.fail("unpacked")

    assert failed
    assert not unpacker.remembered(archive)
    assert _rows(db) == []
    with unpacker.unpack(archive, tmp_path / "ws", should_stop=_never) as unpacked:
        assert len(unpacked.files) == 2


# --- the completeness check reads a tar once ---------------------------------


class _CountingFile(io.BytesIO):
    """A file object that counts the bytes read from it and the bytes skipped."""

    def __init__(self, data: bytes) -> None:
        super().__init__(data)
        self.read_bytes = 0
        self.skipped = 0

    def read(self, n: int | None = -1) -> bytes:
        block = super().read(n)
        self.read_bytes += len(block)
        return block

    def seek(self, offset: int, whence: int = io.SEEK_SET) -> int:
        if whence == io.SEEK_CUR:
            self.skipped += offset
        return super().seek(offset, whence)


def test_a_plain_tars_member_data_is_skipped_by_the_completeness_check(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    from app.services import ingestion

    archive = write_tar(
        tmp_path / "import" / "big.tar", [("a.flac", b"A" * 2_000_000), ("b.flac", b"B" * 700)]
    )
    counting = _CountingFile(archive.read_bytes())
    monkeypatch.setattr(ingestion, "open_regular_file", lambda path: counting)

    assert ingestion.archive_is_complete(archive) is True

    assert counting.skipped >= 2_000_000
    assert counting.read_bytes <= 6 * 512  # two headers and the end marker


def test_a_gzipped_tar_is_decompressed_once_by_the_completeness_check(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import gzip

    from app.services import ingestion

    data = b"A" * 300_000
    archive = write_tar(tmp_path / "import" / "big.tar.gz", [("a.flac", data)], mode="w:gz")
    whole = len(gzip.decompress(archive.read_bytes()))
    decompressed = []

    class CountingGzip(gzip.GzipFile):
        def read(self, size: int | None = -1) -> bytes:
            block = super().read(size)
            decompressed.append(len(block))
            return block

    monkeypatch.setattr(ingestion.gzip, "GzipFile", CountingGzip)
    unpacker = ArchiveUnpacker(owner_id=1, ledger=None, limits=import_archive.default_limits)

    # As _ingest_archive calls it: the unpacker answers for a .tar.gz.
    assert ingestion.archive_is_complete(archive, tar_gz=unpacker.tar_gz_is_complete) is True

    assert sum(decompressed) <= whole


def test_a_gzipped_tars_completeness_check_and_header_walk_share_one_gzip_pass(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Counts the reads of ``gzip.GzipFile`` in this process over a whole
    attempt: the completeness check and the walk share one pass over the gzip
    stream. It does not say the stream is decompressed once in all: the
    unpacker's own listing and copy (libarchive) decompress it again."""
    import gzip
    from unittest.mock import MagicMock

    from app.services import ingestion
    from app.services.import_outcome import ImportOutcome

    archive = write_tar(
        tmp_path / "import" / "big.tar.gz", [("a.mp3", os.urandom(300_000))], mode="w:gz"
    )
    whole = len(gzip.decompress(archive.read_bytes()))
    decompressed = []

    class CountingGzip(gzip.GzipFile):
        def read(self, size: int | None = -1) -> bytes:
            block = super().read(size)
            decompressed.append(len(block))
            return block

    monkeypatch.setattr(gzip, "GzipFile", CountingGzip)
    monkeypatch.setattr(ingestion, "does_music_pass_quick_check", lambda path: True)
    organize = MagicMock(return_value=ImportOutcome.IMPORTED)
    ingestor = ingestion.Ingestor(
        ingestion.IngestorContext(
            workspace_dir=tmp_path / "ws",
            organize_function=organize,
            archives=ArchiveUnpacker(owner_id=1, ledger=None, limits=import_archive.default_limits),
        )
    )

    assert (
        ingestor.ingest(archive, imported_dir=archive.parent / ".imported")
        is ImportOutcome.IMPORTED
    )

    organize.assert_called_once()
    assert sum(decompressed) <= whole


def _noise(seed: int) -> bytes:
    """Bytes that do not compress, so two of them give archives of one size."""
    import random

    return random.Random(seed).randbytes(800)


def _count_tar_walks(monkeypatch: pytest.MonkeyPatch) -> list[int]:
    walks = []
    real: Callable[..., bool] = import_archive._walk_tar

    def counting(*args: object, **kwargs: object) -> bool:
        walks.append(1)
        return real(*args, **kwargs)

    monkeypatch.setattr(import_archive, "_walk_tar", counting)
    return walks


def test_an_archive_rewritten_in_place_with_the_same_size_and_mtime_is_walked_again(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = write_tar(tmp_path / "import" / "a.tar.gz", [("a.flac", _noise(1))], mode="w:gz")
    original = archive.stat()
    for seed in range(2, 200):  # other content that packs to the very same size
        other = write_tar(tmp_path / "other" / "a.tar.gz", [("a.flac", _noise(seed))], mode="w:gz")
        if other.stat().st_size == original.st_size:
            break
    assert other.stat().st_size == original.st_size
    walks = _count_tar_walks(monkeypatch)
    unpacker = _unpacker(db, tmp_path, owner)
    assert unpacker.tar_gz_is_complete(archive) is True
    assert len(walks) == 1

    with archive.open("r+b") as f:  # in place: same device and inode
        f.write(other.read_bytes())
    os.utime(archive, ns=(original.st_atime_ns, original.st_mtime_ns))
    while os.stat(archive).st_ctime_ns == original.st_ctime_ns:  # a coarse clock
        os.utime(archive, ns=(original.st_atime_ns, original.st_mtime_ns))
    now = os.stat(archive)
    assert (now.st_ino, now.st_size, now.st_mtime_ns) == (
        original.st_ino,
        original.st_size,
        original.st_mtime_ns,
    )

    with unpacker.unpack(archive, tmp_path / "ws", should_stop=_never):
        pass

    assert len(walks) == 2


def test_an_archive_nobody_touched_is_walked_once(
    db: OwnedTestDatabase, tmp_path: Path, owner: int, monkeypatch: pytest.MonkeyPatch
) -> None:
    archive = write_tar(tmp_path / "import" / "a.tar.gz", [("a.flac", _noise(1))], mode="w:gz")
    walks = _count_tar_walks(monkeypatch)
    unpacker = _unpacker(db, tmp_path, owner)
    assert unpacker.tar_gz_is_complete(archive) is True

    with unpacker.unpack(archive, tmp_path / "ws", should_stop=_never):
        pass

    assert len(walks) == 1


def test_a_walk_is_dropped_when_the_unpack_is_not_reached(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    archive = write_tar(tmp_path / "import" / "a.tar.gz", [("a.flac", _noise(1))], mode="w:gz")
    unpacker = _unpacker(db, tmp_path, owner)
    assert unpacker.tar_gz_is_complete(archive) is True
    assert unpacker._walks != {}

    unpacker.discard_walk(archive)

    assert unpacker._walks == {}
    unpacker.discard_walk(archive)  # nothing kept: nothing to say


def test_an_ingest_that_stops_before_its_unpack_keeps_no_walk(
    db: OwnedTestDatabase, tmp_path: Path, owner: int
) -> None:
    from unittest.mock import MagicMock

    from app.services.import_outcome import ImportOutcome
    from app.services.ingestion import Ingestor, IngestorContext

    archive = write_tar(tmp_path / "import" / "a.tar.gz", [("a.flac", _noise(1))], mode="w:gz")
    unpacker = _unpacker(db, tmp_path, owner)
    pool = MagicMock()
    pool.acquire.return_value = (
        None  # stopped while waiting for the pool slot: the unpack is never reached
    )
    ingestor = Ingestor(
        IngestorContext(
            workspace_dir=tmp_path / "ws",
            organize_function=MagicMock(return_value=ImportOutcome.IMPORTED),
            archives=unpacker,
            pool=pool,
        )
    )

    outcome = ingestor.ingest(archive, imported_dir=archive.parent / ".imported")

    assert outcome is ImportOutcome.STOPPED
    assert unpacker._walks == {}

"""Members are inspected before extraction: absolute paths, drive paths, `..`,
symlinks/special files, encrypted entries, unsupported compression, duplicate
normalized names and oversized counts/declared sizes are rejected. Non-audio
regular files are ignored with a visible skipped count; nested archives are
rejected explicitly. Defaults: archive member limit 2000 including ignored
entries, audio-child limit 1000 per batch, 250 MiB per member, 2 GiB per batch,
ratio 100:1. Adversarial archives are tiny and scratch-owned; lowered quotas
test the boundaries."""

import errno
import io
import os
import stat
import struct
import unicodedata
import zipfile
import zlib
from pathlib import Path
from typing import IO, BinaryIO

import pytest

from app.core import disk_blocks
from app.services.upload_errors import UploadError
from app.services.upload_receipt import ReceiptFiles
from app.services.upload_validation import ValidationFailed
from app.services.upload_zip import ArchiveLimits, ArchivePlan, Member, inspect_archive
from tests.database_fixtures import OwnedTestDatabase
from tests.upload_validation_fixtures import FakeProbe, item_row
from tests.upload_zip_fixtures import (
    Entry,
    LedgerSpy,
    build_zip,
    children_of,
    files_under,
    make_expander,
    make_ledger,
    patch_eocd_count,
    stage_item,
    tiny_limits,
    zip_worker,
)

AUDIO = b"A" * 50


def _fail(
    path: "Path | _ReadFailsOnce",
    code: str,
    tmp_path: Path,
    *names: str,
    limits: ArchiveLimits | None = None,
) -> UploadError:
    with pytest.raises(ValidationFailed) as ei:
        inspect_archive(path, limits or tiny_limits())
    err = ei.value.error
    assert err.code == code
    assert err.retryable is False
    assert "/" not in err.message and "\\" not in err.message
    assert str(tmp_path) not in err.message
    for n in names:
        assert n not in err.message
    return err


def _zip(tmp_path: Path, entries: list[Entry]) -> Path:
    return build_zip(tmp_path / "a.zip", entries)


# --- 1. invalid archives -------------------------------------------------


@pytest.mark.parametrize("data", [b"", b"not a zip at all", b"PK\x03\x04" + b"\x00" * 10])
def test_garbage_is_invalid(tmp_path: Path, data: bytes) -> None:
    p = tmp_path / "g.zip"
    p.write_bytes(data)
    _fail(p, "upload_archive_invalid", tmp_path, "g.zip")


def test_truncated_is_invalid(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry("a.flac", AUDIO), Entry("b.flac", AUDIO)])
    p.write_bytes(p.read_bytes()[:-30])
    _fail(p, "upload_archive_invalid", tmp_path)


# --- 2. member counts ----------------------------------------------------


def test_real_member_count_over_cap(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry(f"n{i}.txt", b"x") for i in range(3)])
    _fail(p, "upload_archive_too_many_members", tmp_path, limits=tiny_limits(max_archive_entries=2))


def test_the_central_directory_is_read_with_1024_bytes_per_allowed_entry(tmp_path: Path) -> None:
    """The bound is the same as for an import folder: 1 KiB per allowed entry,
    not 4 KiB (which would be 400 MiB of central directory at 100,000 entries)."""
    p = _zip(tmp_path, [Entry("d" * 1500 + f"/{i}.mp3", b"") for i in range(3)])
    assert tiny_limits().central_directory_bytes_per_member == 1024

    _fail(p, "upload_archive_too_many_members", tmp_path, limits=tiny_limits(max_archive_entries=3))
    assert (
        len(
            inspect_archive(
                p, tiny_limits(max_archive_entries=3, central_directory_bytes_per_member=4096)
            ).members
        )
        == 3
    )


def test_eocd_declared_count_over_cap(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry("a.flac", AUDIO)])
    patch_eocd_count(p, 5000)
    assert len(zipfile.ZipFile(p).infolist()) == 1
    _fail(p, "upload_archive_too_many_members", tmp_path)


def test_exactly_cap_members_passes(tmp_path: Path) -> None:
    entries = [Entry("d", is_dir=True)]
    entries += [Entry(f"s{i}.flac", AUDIO) for i in range(2)]
    entries += [Entry(f"n{i}.txt", b"x") for i in range(5)]
    assert len(entries) == 8
    plan = inspect_archive(_zip(tmp_path, entries), tiny_limits())
    assert len(plan.members) == 2 and plan.skipped == 5


def test_central_directory_size_over_cap(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry("a" * 5000 + ".txt", b"x"), Entry("b" * 5000 + ".txt", b"x")])
    _fail(p, "upload_archive_too_many_members", tmp_path, limits=tiny_limits(max_archive_entries=2))


# --- 3. unsafe paths -----------------------------------------------------


@pytest.mark.parametrize(
    "name",
    [
        "/etc/x.flac",
        "\\evil.flac",
        "C:/x.flac",
        "c:x.flac",
        "C:\\x.flac",
        "../x.flac",
        "a/../../x.flac",
        "a\\..\\x.flac",
        "a/..",
    ],
)
def test_unsafe_paths(tmp_path: Path, name: str) -> None:
    _fail(
        _zip(tmp_path, [Entry(name, AUDIO)]),
        "upload_archive_unsafe_path",
        tmp_path,
        "x.flac",
        "evil",
    )


def test_unsafe_path_on_non_audio_member(tmp_path: Path) -> None:
    _fail(
        _zip(tmp_path, [Entry("../notes.txt", b"x")]),
        "upload_archive_unsafe_path",
        tmp_path,
        "notes",
    )


# --- 4. normalization and duplicates -------------------------------------


def test_normalization_drops_empty_and_dot_and_nfc(tmp_path: Path) -> None:
    nfd = unicodedata.normalize("NFD", "é.flac")
    p = _zip(tmp_path, [Entry("./a//b.flac", AUDIO), Entry(nfd, AUDIO)])
    plan = inspect_archive(p, tiny_limits())
    assert [m.name for m in plan.members] == ["a/b.flac", unicodedata.normalize("NFC", "é.flac")]


@pytest.mark.parametrize(
    "entries",
    [
        [Entry("a.flac", AUDIO), Entry("a.flac", AUDIO)],
        [Entry("A.flac", AUDIO), Entry("a.flac", AUDIO)],
        [Entry("a/./b.flac", AUDIO), Entry("a/b.flac", AUDIO)],
        [
            Entry(unicodedata.normalize("NFD", "é.flac"), AUDIO),
            Entry(unicodedata.normalize("NFC", "é.flac"), AUDIO),
        ],
        [Entry("x", b"data"), Entry("x", is_dir=True)],
    ],
    ids=["exact", "case", "dot", "nfd-nfc", "file-vs-dir"],
)
def test_duplicates(tmp_path: Path, entries: list[Entry]) -> None:
    _fail(_zip(tmp_path, entries), "upload_archive_duplicate_names", tmp_path, "flac")


# --- 5. unix modes -------------------------------------------------------


@pytest.mark.parametrize(
    "mode",
    [
        stat.S_IFLNK | 0o777,
        stat.S_IFIFO | 0o644,
        stat.S_IFCHR | 0o644,
        stat.S_IFBLK | 0o644,
        stat.S_IFSOCK | 0o644,
    ],
)
def test_special_modes_rejected(tmp_path: Path, mode: int) -> None:
    p = _zip(tmp_path, [Entry("link.flac", b"target", external_attr=mode << 16)])
    assert zipfile.ZipFile(p).infolist()[0].external_attr >> 16 == mode
    _fail(p, "upload_archive_unsafe_member", tmp_path, "link")


def test_regular_and_directory_modes_pass(tmp_path: Path) -> None:
    p = _zip(
        tmp_path,
        [
            Entry("d", is_dir=True, external_attr=(stat.S_IFDIR | 0o755) << 16),
            Entry("d/a.flac", AUDIO, external_attr=(stat.S_IFREG | 0o644) << 16),
        ],
    )
    assert len(inspect_archive(p, tiny_limits()).members) == 1


# --- 6/7. encryption and compression -------------------------------------


def test_an_entry_only_its_mode_marks_as_a_folder_is_a_folder(tmp_path: Path) -> None:
    folder = Entry("disc1", external_attr=(stat.S_IFDIR | 0o755) << 16)
    p = _zip(tmp_path, [folder, Entry("disc1/a.flac", AUDIO)])

    plan = inspect_archive(p, tiny_limits())

    assert [m.name for m in plan.members] == ["disc1/a.flac"]
    assert plan.skipped == 0


def test_encrypted_rejected(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry("s.flac", AUDIO, flag_bits=0x1)])
    assert zipfile.ZipFile(p).infolist()[0].flag_bits & 0x1
    _fail(p, "upload_archive_encrypted", tmp_path, "s.flac")


@pytest.mark.parametrize("ctype", [zipfile.ZIP_BZIP2, zipfile.ZIP_LZMA])
def test_unsupported_compression(tmp_path: Path, ctype: int) -> None:
    p = _zip(tmp_path, [Entry("s.flac", AUDIO, compress_type=ctype)])
    assert zipfile.ZipFile(p).infolist()[0].compress_type == ctype
    _fail(p, "upload_archive_unsupported_compression", tmp_path, "s.flac")


@pytest.mark.parametrize("ctype", [zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED])
def test_supported_compression_passes(tmp_path: Path, ctype: int) -> None:
    p = _zip(tmp_path, [Entry("s.flac", bytes(range(50)), compress_type=ctype)])
    assert len(inspect_archive(p, tiny_limits(max_compression_ratio=100)).members) == 1


# --- 8. nested archives --------------------------------------------------


@pytest.mark.parametrize("name", ["in.zip", "in.rar", "in.tar", "in.tar.gz", "dir/IN.ZIP"])
def test_nested_archives(tmp_path: Path, name: str) -> None:
    _fail(_zip(tmp_path, [Entry(name, b"x")]), "upload_archive_nested", tmp_path, "in.")


# --- 9. classification ---------------------------------------------------


def test_classification_and_plan(tmp_path: Path) -> None:
    p = _zip(
        tmp_path,
        [
            Entry("zeta/02.flac", b"B" * 30),
            Entry("dir", is_dir=True),
            Entry("cover.jpg", b"j"),
            Entry("__MACOSX/zeta/02.flac", b"m"),
            Entry("zeta/._song.flac", b"m"),
            Entry("alpha/SONG.FLAC", b"C" * 40),
            Entry("notes.txt", b"n"),
            Entry("song.ogg", b"o"),
            Entry("a.mp3", b"1" * 5),
            Entry("b.wav", b"2" * 6),
            Entry("c.m4a", b"3" * 7),
        ],
    )
    infos = zipfile.ZipFile(p).infolist()
    idx = {i.filename: n for n, i in enumerate(infos)}
    plan = inspect_archive(p, tiny_limits(max_archive_entries=20))
    assert isinstance(plan, ArchivePlan)
    assert plan.skipped == 5
    assert plan.members == (
        Member(idx["zeta/02.flac"], "zeta/02.flac", 30, 30),
        Member(idx["alpha/SONG.FLAC"], "alpha/SONG.FLAC", 40, 40),
        Member(idx["a.mp3"], "a.mp3", 5, 5),
        Member(idx["b.wav"], "b.wav", 6, 6),
        Member(idx["c.m4a"], "c.m4a", 7, 7),
    )


def test_normalized_name_in_plan(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry("./d//x.flac", AUDIO)])
    (m,) = inspect_archive(p, tiny_limits()).members
    assert m.name == "d/x.flac" and m.index == 0


def test_compressed_size_recorded(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry("z.flac", b"\0" * 200, compress_type=zipfile.ZIP_DEFLATED)])
    comp = zipfile.ZipFile(p).infolist()[0].compress_size
    assert 0 < comp < 200
    (m,) = inspect_archive(p, tiny_limits(max_compression_ratio=1000)).members
    assert (m.declared_bytes, m.compressed_bytes) == (200, comp)


def test_empty_archive(tmp_path: Path) -> None:
    plan = inspect_archive(_zip(tmp_path, []), tiny_limits())
    assert plan.members == () and plan.skipped == 0


# --- 10. declared limits -------------------------------------------------


def test_a_member_is_not_capped_by_its_size(tmp_path: Path) -> None:
    """A member's size is bounded only by the ratio, never by a size of its own."""
    p = _zip(tmp_path, [Entry("a.flac", b"x" * 5000)])
    assert [m.declared_bytes for m in inspect_archive(p, tiny_limits()).members] == [5000]


def test_ratio_exceeded(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry("z.flac", b"\0" * 900, compress_type=zipfile.ZIP_DEFLATED)])
    info = zipfile.ZipFile(p).infolist()[0]
    assert info.file_size > 10 * max(info.compress_size, 1)
    _fail(p, "upload_archive_ratio_exceeded", tmp_path, "z.flac")


def test_ratio_boundary_stored_passes(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry("a.flac", b"x" * 100)])
    assert inspect_archive(p, tiny_limits(max_compression_ratio=1)).members


def _overlapped_upload_zip(
    path: Path, *, entries: int, data: bytes, declared: int | None = None
) -> Path:
    """A ZIP whose central directory lists ``entries`` audio entries that all
    point at one stored copy of ``data``: each passes its own ratio (stored,
    1:1), while together they declare ``entries x len(data)`` bytes from a
    file of little more than ``len(data)`` bytes. ``declared`` is the size
    each entry declares, ``len(data)`` when not given."""
    declared = len(data) if declared is None else declared
    crc = zlib.crc32(data)
    local = struct.pack("<IHHHHHIIIHH", 0x04034B50, 20, 0, 0, 0, 0, crc, len(data), len(data), 5, 0)
    local += b"0.mp3" + data
    central = b""
    for i in range(entries):
        name = f"{i:04}.mp3".encode()
        central += (
            struct.pack(
                "<IHHHHHHIIIHHHHHII",
                0x02014B50,
                20,
                20,
                0,
                0,
                0,
                0,
                crc,
                len(data),
                declared,
                len(name),
                0,
                0,
                0,
                0,
                0,
                0,
            )
            + name
        )
    end = struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, entries, entries, len(central), len(local), 0)
    path.write_bytes(local + central + end)
    return path


def test_an_uploaded_zip_that_declares_more_than_its_size_allows_is_refused_as_a_whole(
    tmp_path: Path,
) -> None:
    """Each member passes its own ratio; together they may not declare more
    than the ratio times the archive's size (the rule of a tar or RAR)."""
    data = b"x" * 400
    p = _overlapped_upload_zip(tmp_path / "overlap.zip", entries=4, data=data)
    declared, size = 4 * len(data), p.stat().st_size
    at = -(-declared // size)  # the smallest ratio that admits the archive
    assert at > 1

    assert len(inspect_archive(p, tiny_limits(max_compression_ratio=at)).members) == 4
    _fail(
        p,
        "upload_archive_ratio_exceeded",
        tmp_path,
        limits=tiny_limits(max_compression_ratio=at - 1),
    )


def test_more_audio_files_than_the_old_cap_are_listed(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry(f"{i}.flac", AUDIO) for i in range(5)])
    assert len(inspect_archive(p, tiny_limits()).members) == 5


def test_audio_entries_count_only_toward_the_entry_cap(tmp_path: Path) -> None:
    eight = [Entry(f"{i}.flac", AUDIO) for i in range(8)]
    assert len(inspect_archive(_zip(tmp_path, eight), tiny_limits()).members) == 8
    p = build_zip(tmp_path / "b.zip", [*eight, Entry("8.flac", AUDIO)])
    _fail(p, "upload_archive_too_many_members", tmp_path)


def test_an_unpacked_total_is_not_capped(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry(f"{i}.flac", b"x" * 1500) for i in range(6)])
    assert sum(m.declared_bytes for m in inspect_archive(p, tiny_limits()).members) == 9000


def test_a_member_over_250_mib_and_a_total_over_2_gib_are_accepted(tmp_path: Path) -> None:
    """Declared sizes only: the archive is a few hundred bytes, so the ratio
    is lifted, as it would be by a large real archive."""
    size = 300 * 1024**2
    p = _overlapped_upload_zip(tmp_path / "big.zip", entries=8, data=b"x" * 40, declared=size)
    plan = inspect_archive(p, tiny_limits(max_compression_ratio=10**9))
    assert [m.declared_bytes for m in plan.members] == [size] * 8
    assert sum(m.declared_bytes for m in plan.members) > 2 * 1024**3


def test_huge_non_audio_member_is_not_rejected(tmp_path: Path) -> None:
    p = _zip(tmp_path, [Entry("big.txt", b"x" * 3000), Entry("a.flac", AUDIO)])
    plan = inspect_archive(p, tiny_limits())
    assert plan.skipped == 1 and len(plan.members) == 1


# --- a read error that can pass is not a refusal --------------------------


class _ReadFailsOnce(io.BufferedReader):
    """An open archive whose first read fails with ``err``."""

    def __init__(self, path: Path, err: int) -> None:
        super().__init__(io.FileIO(path, "rb"))
        self._err = err

    def read(self, size: int | None = -1, /) -> bytes:
        if self._err is not None:
            err, self._err = self._err, None
            raise OSError(err, os.strerror(err))
        return super().read(size)


@pytest.mark.parametrize(
    "err",
    [
        errno.EIO,
        errno.EMFILE,
        errno.ENFILE,
        errno.ENOMEM,
        errno.EAGAIN,
        errno.ESTALE,
        errno.ETIMEDOUT,
        errno.ENXIO,
        errno.EACCES,
    ],
    ids=errno.errorcode.get,
)
def test_a_passing_read_error_is_a_retryable_failure(tmp_path: Path, err: int) -> None:
    p = _zip(tmp_path, [Entry("a.flac", AUDIO)])
    fp = _ReadFailsOnce(p, err)
    try:
        with pytest.raises(ValidationFailed) as ei:
            inspect_archive(fp, tiny_limits())
        assert (ei.value.error.code, ei.value.error.retryable) == ("upload_validation_failed", True)
        # The archive itself is fine: the next read inspects it.
        assert [m.name for m in inspect_archive(fp, tiny_limits()).members] == ["a.flac"]
    finally:
        fp.close()


def test_another_read_error_is_still_an_invalid_archive(tmp_path: Path) -> None:
    """EINVAL is zipfile's own seek to a place a broken archive names."""
    p = _zip(tmp_path, [Entry("a.flac", AUDIO)])
    fp = _ReadFailsOnce(p, errno.EINVAL)
    try:
        _fail(fp, "upload_archive_invalid", tmp_path)
    finally:
        fp.close()


def test_a_passing_read_error_inside_zipfiles_own_read_is_a_retryable_failure(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """zipfile re-reads the end record and reports an OSError there as BadZipFile
    (the OSError is its context): still a passing read error, not an invalid archive."""
    p = _zip(tmp_path, [Entry("a.flac", AUDIO)])
    real = zipfile._EndRecData
    calls = []

    def second_read_fails(fp: IO[bytes]) -> object:
        calls.append(True)
        if len(calls) == 2:
            raise OSError(errno.EIO, "io")
        return real(fp)

    monkeypatch.setattr(zipfile, "_EndRecData", second_read_fails)
    with pytest.raises(ValidationFailed) as ei:
        inspect_archive(p, tiny_limits())

    assert len(calls) == 2
    assert (ei.value.error.code, ei.value.error.retryable) == ("upload_validation_failed", True)


# --- disagreeing headers -------------------------------------------------

FIXTURES = Path(__file__).parent / "fixtures"
FIXTURE_MEMBER = "album/01.flac"
FIXTURE_CONTENT = bytes(range(40)) * 2  # what both fixtures' member really holds (80 bytes)


class _CountingFiles(ReceiptFiles):
    """Counts the bytes written to every staged part."""

    def __init__(self) -> None:
        self.written = 0

    def write_block(self, handle: BinaryIO, block: bytes) -> None:
        self.written += len(block)
        super().write_block(handle, block)


def _unpack_fixture(
    db: OwnedTestDatabase, tmp_path: Path, name: str
) -> tuple[dict, Path, LedgerSpy, _CountingFiles, object]:
    root = tmp_path / "music" / ".uploads"
    root.mkdir(parents=True)
    staged = stage_item(db, root, content=(FIXTURES / name).read_bytes(), filename="album.zip")
    spy = LedgerSpy(make_ledger(db, tmp_path))
    files = _CountingFiles()
    worker = zip_worker(
        db,
        root,
        tmp_path,
        expander=make_expander(db, root, tmp_path, ledger=spy, files=files),
        probe=FakeProbe(),
    )
    return staged, root, spy, files, worker.process_one()


def test_a_member_whose_local_header_size_is_wrong_is_unpacked_by_the_central_directory_size(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    # The local header says 8 bytes, the central directory 80 and the content is 80.
    # zipfile reads sizes from the central directory only, which is the size the
    # reservation and the storage limit count, so accepting the archive is safe:
    # the member is copied intact (CRC checked), never past what was declared.
    name = "zip_local_header_size_mismatch.zip"
    with zipfile.ZipFile(FIXTURES / name) as zf:
        [info] = zf.infolist()
        assert (info.file_size, info.compress_size) == (80, 80)
        assert struct.unpack_from(
            "<II", (FIXTURES / name).read_bytes(), info.header_offset + 18
        ) == (8, 8)
    plan = inspect_archive(FIXTURES / name, tiny_limits())
    assert plan.members == (Member(0, FIXTURE_MEMBER, 80, 80),)

    staged, root, spy, files, result = _unpack_fixture(db, tmp_path, name)

    assert result == "expanded"
    [child] = children_of(db, staged)
    assert child["received_bytes"] == 80
    assert Path(child["source_path"]).read_bytes() == FIXTURE_CONTENT
    assert files.written == 80
    [reserve] = [r for r in spy.reserves if r["purpose"] == "upload_expand"]
    [overhead] = [r for r in spy.reserves if r["purpose"] == "import_unpack"]
    assert reserve["nbytes"] + overhead["nbytes"] == disk_blocks.disk_cost(
        80, disk_blocks.block_size(root)
    )
    assert reserve.get("counts") == 80


def test_a_member_whose_central_directory_size_is_wrong_is_refused_as_corrupt(
    db: OwnedTestDatabase, tmp_path: Path
) -> None:
    # The central directory declares 20 bytes for a member whose content is 80:
    # the declared size is what is reserved, so the unpack never writes more than
    # that and the archive fails (zipfile stops at the declared size and the CRC
    # of the whole content then does not match).
    name = "zip_central_directory_size_mismatch.zip"
    plan = inspect_archive(FIXTURES / name, tiny_limits())
    assert plan.members == (Member(0, FIXTURE_MEMBER, 20, 80),)

    staged, root, _spy, files, _result = _unpack_fixture(db, tmp_path, name)

    row = item_row(db, staged)
    assert (row["state"], row["error_code"], row["error_retryable"]) == (
        "failed",
        "upload_archive_corrupt",
        0,
    )
    assert files.written <= 20
    assert children_of(db, staged) == []
    assert files_under(root) == set()


def test_the_private_zipfile_names_the_archive_check_reads_exist() -> None:
    # inspect_archive bounds the central directory with these before zipfile parses it.
    assert callable(zipfile._EndRecData)
    assert isinstance(zipfile._ECD_ENTRIES_TOTAL, int)
    assert isinstance(zipfile._ECD_SIZE, int)

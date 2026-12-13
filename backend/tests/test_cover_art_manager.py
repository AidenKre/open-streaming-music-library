from __future__ import annotations

import hashlib
import sqlite3
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
from pathlib import Path
from threading import Barrier
from typing import IO, TYPE_CHECKING, NoReturn, Self
from unittest.mock import patch

import pytest
from PIL import Image, ImageFile

from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from app.services.import_outcome import ImportOutcome
from tests.cover_art_manager_fixtures import OwnedManager
from tests.cover_art_manager_fixtures import create_database as _create_database
from tests.cover_art_manager_fixtures import create_manager as _create_manager
from tests.owned_database import OwnedTestDatabase
from tests.rows import must

if TYPE_CHECKING:
    from app.library import Library
    from app.models.cover_art import CoverArt
    from app.models.track import Track
    from app.services.organizer import Organizer, OrganizerContext


def _use_art(database: OwnedTestDatabase, cover_art_id: int) -> None:
    """A track of the test owner that uses this art: a near-identical image is
    matched only against art its owner already uses."""
    from app.models.track import Track
    from app.models.track_meta_data import TrackMetaData

    assert database.add_track(
        Track(
            file_path=f"/music/using-{cover_art_id}.mp3",
            metadata=TrackMetaData(
                title="T",
                artist="A",
                codec="mp3",
                duration=1.0,
                has_album_art=True,
                cover_art_id=cover_art_id,
            ),
        )
    )


def _make_png_bytes(width: int = 100, height: int = 100, color: tuple = (255, 0, 0)) -> bytes:
    """Create a PNG with a gradient pattern to produce a unique phash per color."""
    img = Image.new("RGB", (width, height))
    for x in range(width):
        for y in range(height):
            r = (color[0] * x) // max(width - 1, 1)
            g = (color[1] * y) // max(height - 1, 1)
            b = (color[2] * (x + y)) // max(width + height - 2, 1)
            img.putpixel((x, y), (r, g, b))
    buf = BytesIO()
    img.save(buf, format="PNG")
    return buf.getvalue()


def _make_jpeg_bytes(width: int = 100, height: int = 100, color: tuple = (0, 255, 0)) -> bytes:
    """Create a JPEG with a gradient pattern."""
    img = Image.new("RGB", (width, height))
    for x in range(width):
        for y in range(height):
            r = (color[0] * x) // max(width - 1, 1)
            g = (color[1] * y) // max(height - 1, 1)
            b = (color[2] * (x + y)) // max(width + height - 2, 1)
            img.putpixel((x, y), (r, g, b))
    buf = BytesIO()
    img.save(buf, format="JPEG")
    return buf.getvalue()


class TestCoverArtManagerInit:
    def test_creates_cover_art_directory(self, tmp_path: Path) -> None:
        cover_art_dir = tmp_path / "cover_art"
        assert not cover_art_dir.exists()

        db = _create_database(tmp_path)
        ctx = CoverArtContext(cover_art_dir=cover_art_dir, database=db)
        CoverArtManager(ctx=ctx)

        assert cover_art_dir.is_dir()

    def test_does_not_fail_if_directory_already_exists(self, tmp_path: Path) -> None:
        cover_art_dir = tmp_path / "cover_art"
        cover_art_dir.mkdir()

        db = _create_database(tmp_path)
        ctx = CoverArtContext(cover_art_dir=cover_art_dir, database=db)
        manager = CoverArtManager(ctx=ctx)

        assert manager is not None


class TestAddAlbumArt:
    def test_valid_png_returns_an_id(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()

        cover_art_id = manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        assert isinstance(cover_art_id, int)
        assert cover_art_id > 0

    def test_valid_jpeg_returns_an_id(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        jpeg_bytes = _make_jpeg_bytes()

        cover_art_id = manager.add_album_art(jpeg_bytes, owner_id=manager.ctx.database.owner_id)

        assert isinstance(cover_art_id, int)
        assert cover_art_id > 0

    def test_saves_image_file_to_disk(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()

        manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        files = list(manager.ctx.cover_art_dir.iterdir())
        assert len(files) == 1
        assert files[0].read_bytes() == png_bytes

    def test_saved_file_is_named_with_sha256(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()

        manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        sha256 = hashlib.sha256(png_bytes).hexdigest()
        files = list(manager.ctx.cover_art_dir.iterdir())
        assert files[0].stem == sha256

    def test_invalid_bytes_raises_value_error(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)

        with pytest.raises(ValueError):
            manager.add_album_art(b"not an image at all", owner_id=manager.ctx.database.owner_id)

    def test_empty_bytes_raises_value_error(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)

        with pytest.raises(ValueError):
            manager.add_album_art(b"", owner_id=manager.ctx.database.owner_id)

    def test_an_eps_picture_is_refused_without_starting_ghostscript(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        import PIL.EpsImagePlugin

        calls: list[tuple[object, ...]] = []

        def recorder(*args: object, **kwargs: object) -> NoReturn:
            calls.append(args)
            raise OSError("Ghostscript must not run on an uploaded picture")

        monkeypatch.setattr(PIL.EpsImagePlugin, "Ghostscript", recorder)
        eps = (
            b"%!PS-Adobe-3.0 EPSF-3.0\n"
            b"%%BoundingBox: 0 0 4 4\n"
            b"0 0 moveto 4 4 lineto stroke\n"
            b"showpage\n"
        )
        manager = _create_manager(tmp_path)

        with pytest.raises(ValueError):
            manager.add_album_art(eps, owner_id=manager.ctx.database.owner_id)

        assert calls == []

    def test_a_picture_over_the_pixel_limit_is_refused_and_not_stored(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        import app.services.cover_art_manager as cover_art_manager

        monkeypatch.setattr(cover_art_manager, "COVER_ART_MAX_PIXELS", 10_000, raising=False)
        big = _make_png_bytes(200, 200)
        small = _make_png_bytes(50, 50)
        manager = _create_manager(tmp_path)
        owner_id = manager.ctx.database.owner_id
        real_load = ImageFile.ImageFile.load
        loads = []

        def recording_load(
            self: ImageFile.ImageFile, *args: object, **kwargs: object
        ) -> Image.core.PixelAccess | None:
            loads.append(self)
            return real_load(self, *args, **kwargs)

        monkeypatch.setattr(ImageFile.ImageFile, "load", recording_load)

        with pytest.raises(cover_art_manager.CoverArtTooManyPixels):
            manager.add_album_art(big, owner_id=owner_id)

        assert loads == []
        assert manager.ctx.database.get_cover_art_by_sha256(hashlib.sha256(big).hexdigest()) is None
        cover_dir = manager.ctx.cover_art_dir
        assert not cover_dir.exists() or list(cover_dir.iterdir()) == []
        assert isinstance(manager.add_album_art(small, owner_id=owner_id), int)

    def test_a_multi_picture_jpeg_is_kept_as_jpeg(self, tmp_path: Path) -> None:
        buf = BytesIO()
        Image.new("RGB", (4, 4)).save(
            buf, "MPO", save_all=True, append_images=[Image.new("RGB", (4, 4), (0, 0, 255))]
        )
        data = buf.getvalue()
        assert Image.open(BytesIO(data)).format == "MPO"
        manager = _create_manager(tmp_path)

        cover_art_id = manager.add_album_art(data, owner_id=manager.ctx.database.owner_id)

        assert isinstance(cover_art_id, int)
        assert must(manager.get_album_art(cover_art_id)).suffix == ".jpg"

    def test_a_picture_in_a_format_the_app_cannot_show_is_refused_and_not_stored(
        self, tmp_path: Path
    ) -> None:
        buf = BytesIO()
        Image.new("RGB", (4, 4), (200, 10, 10)).save(buf, "TGA")
        tga = buf.getvalue()
        manager = _create_manager(tmp_path)

        with pytest.raises(ValueError):
            manager.add_album_art(tga, owner_id=manager.ctx.database.owner_id)

        sha256 = hashlib.sha256(tga).hexdigest()
        assert manager.ctx.database.get_cover_art_by_sha256(sha256) is None
        cover_dir = manager.ctx.cover_art_dir
        assert not cover_dir.exists() or list(cover_dir.iterdir()) == []

    def test_same_image_twice_returns_same_id(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()

        id_first = manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)
        id_second = manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        assert id_first == id_second

    def test_same_image_twice_does_not_create_duplicate_file(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()

        manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)
        manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        files = list(manager.ctx.cover_art_dir.iterdir())
        assert len(files) == 1

    def test_add_album_art_with_status_reports_created_then_reused(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()

        created = manager.add_album_art_with_status(
            png_bytes, owner_id=manager.ctx.database.owner_id
        )
        reused = manager.add_album_art_with_status(
            png_bytes, owner_id=manager.ctx.database.owner_id
        )

        assert created.was_created is True
        assert reused.was_created is False
        assert created.cover_art_id == reused.cover_art_id

    def test_different_images_get_different_ids(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        red = _make_png_bytes(color=(255, 0, 0))
        blue = _make_png_bytes(color=(0, 0, 255))

        id_red = manager.add_album_art(red, owner_id=manager.ctx.database.owner_id)
        id_blue = manager.add_album_art(blue, owner_id=manager.ctx.database.owner_id)

        assert id_red != id_blue

    def test_different_images_each_saved_to_disk(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        red = _make_png_bytes(color=(255, 0, 0))
        blue = _make_png_bytes(color=(0, 0, 255))

        manager.add_album_art(red, owner_id=manager.ctx.database.owner_id)
        manager.add_album_art(blue, owner_id=manager.ctx.database.owner_id)

        files = list(manager.ctx.cover_art_dir.iterdir())
        assert len(files) == 2

    def test_a_resized_copy_of_a_cover_is_stored_as_its_own(self, tmp_path: Path) -> None:
        """A slightly resized version of the same image is a different file: only
        identical bytes are reused."""
        manager = _create_manager(tmp_path)

        img = Image.new("RGB", (200, 200), (0, 0, 0))
        for x in range(200):
            for y in range(100):
                img.putpixel((x, y), (255, 255, 255))

        buf1 = BytesIO()
        img.save(buf1, format="PNG")
        bytes1 = buf1.getvalue()

        # Same pattern, slightly resized — different SHA256, similar phash
        resized = img.resize((180, 180))
        buf2 = BytesIO()
        resized.save(buf2, format="PNG")
        bytes2 = buf2.getvalue()

        assert hashlib.sha256(bytes1).hexdigest() != hashlib.sha256(bytes2).hexdigest()

        id1 = manager.add_album_art(bytes1, owner_id=manager.ctx.database.owner_id)
        _use_art(manager.ctx.database, id1)
        id2 = manager.add_album_art(bytes2, owner_id=manager.ctx.database.owner_id)

        assert id1 != id2
        assert must(manager.get_album_art(id1)).read_bytes() == bytes1
        assert must(manager.get_album_art(id2)).read_bytes() == bytes2

    def test_visually_different_images_get_different_ids(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)

        black = Image.new("RGB", (200, 200), (0, 0, 0))
        buf1 = BytesIO()
        black.save(buf1, format="PNG")

        # Checkerboard pattern
        checker = Image.new("RGB", (200, 200))
        for x in range(200):
            for y in range(200):
                checker.putpixel(
                    (x, y), (255, 255, 255) if (x // 25 + y // 25) % 2 == 0 else (0, 0, 0)
                )
        buf2 = BytesIO()
        checker.save(buf2, format="PNG")

        id1 = manager.add_album_art(buf1.getvalue(), owner_id=manager.ctx.database.owner_id)
        id2 = manager.add_album_art(buf2.getvalue(), owner_id=manager.ctx.database.owner_id)

        assert id1 != id2

    def test_a_png_and_a_jpeg_of_one_picture_are_stored_apart(self, tmp_path: Path) -> None:
        """A PNG and JPEG of the same image are different bytes: each is stored as its own."""
        manager = _create_manager(tmp_path)

        img = Image.new("RGB", (200, 200), (0, 0, 0))
        for x in range(200):
            for y in range(100):
                img.putpixel((x, y), (255, 255, 255))

        buf_png = BytesIO()
        img.save(buf_png, format="PNG")
        buf_jpeg = BytesIO()
        img.save(buf_jpeg, format="JPEG", quality=95)

        id_png = manager.add_album_art(buf_png.getvalue(), owner_id=manager.ctx.database.owner_id)
        _use_art(manager.ctx.database, id_png)
        id_jpeg = manager.add_album_art(buf_jpeg.getvalue(), owner_id=manager.ctx.database.owner_id)

        assert id_png != id_jpeg

    def test_concurrent_same_image_returns_single_id_and_keeps_file(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()
        worker_count = 8
        barrier = Barrier(worker_count)

        def add_art(_: int) -> int:
            barrier.wait()
            return manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        with ThreadPoolExecutor(max_workers=worker_count) as executor:
            ids = list(executor.map(add_art, range(worker_count)))

        assert len(set(ids)) == 1

        files = list(manager.ctx.cover_art_dir.iterdir())
        assert len(files) == 1
        assert files[0].read_bytes() == png_bytes

        sha256 = hashlib.sha256(png_bytes).hexdigest()
        row = manager.ctx.database.get_cover_art_by_sha256(sha256)
        assert row is not None
        assert row.file_path.exists()

    def test_cleans_up_file_when_db_insert_fails(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()

        with (
            patch.object(
                manager.ctx.database,
                "insert_cover_art",
                side_effect=sqlite3.IntegrityError("UNIQUE constraint failed"),
            ),
            pytest.raises(sqlite3.IntegrityError),
        ):
            manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        cover_art_files = list(manager.ctx.cover_art_dir.iterdir())
        assert len(cover_art_files) == 0

    def test_a_failed_read_in_the_clean_up_keeps_the_file_and_the_first_error_leaves(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()
        insert_error = sqlite3.OperationalError("disk I/O error")
        real_read = manager.ctx.database.get_cover_art_by_sha256
        reads = []

        def read(sha256: str) -> CoverArt | None:
            reads.append(sha256)
            if len(reads) == 1:
                return real_read(sha256)
            raise sqlite3.OperationalError("database is locked")

        def insert(**kwargs: object) -> NoReturn:
            raise insert_error

        monkeypatch.setattr(manager.ctx.database, "get_cover_art_by_sha256", read)
        monkeypatch.setattr(manager.ctx.database, "insert_cover_art", insert)

        with pytest.raises(sqlite3.OperationalError) as raised:
            manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        assert raised.value is insert_error
        assert len(reads) == 2
        assert [p.name for p in manager.ctx.cover_art_dir.iterdir()] == [
            f"{hashlib.sha256(png_bytes).hexdigest()}.png"
        ]

    def test_a_failed_sync_of_the_folder_after_the_rename_leaves_no_image_and_no_row(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        import errno

        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()

        def failing_fsync_dir(path: Path) -> NoReturn:
            raise OSError(errno.EIO, "x")

        monkeypatch.setattr("app.services.cover_art_manager.fsync_dir", failing_fsync_dir)

        with pytest.raises(OSError):
            manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        assert list(manager.ctx.cover_art_dir.iterdir()) == []
        assert (
            manager.ctx.database.get_cover_art_by_sha256(hashlib.sha256(png_bytes).hexdigest())
            is None
        )


class TestRestoringAMissingImageFile:
    """A row found by the hash whose file is gone gets its file written again;
    a write or close that fails removes what it made, so no row references a
    partial image."""

    @staticmethod
    def _row_without_file(tmp_path: Path, image_bytes: bytes) -> tuple[OwnedManager, Path]:
        manager = _create_manager(tmp_path)
        art_id = manager.add_album_art(image_bytes, owner_id=manager.ctx.database.owner_id)
        path = must(manager.get_album_art(art_id))
        path.unlink()
        return manager, path

    @staticmethod
    def _failing_open(monkeypatch: pytest.MonkeyPatch, *, on: str) -> None:
        import errno

        real_open = Path.open

        class _Failing:
            def __init__(self, f: IO[bytes]) -> None:
                self._f = f

            def write(self, data: bytes) -> None:
                self._f.write(data[: len(data) // 2])
                if on == "write":
                    raise OSError(errno.ENOSPC, "No space left on device")

            def __enter__(self) -> Self:
                return self

            def __exit__(self, *exc: object) -> bool:
                self._f.close()
                if on == "close" and exc[0] is None:
                    raise OSError(errno.ENOSPC, "No space left on device")
                return False

        def fake_open(
            self: Path,
            mode: str = "r",
            # Reason: no one type fits every positional argument of open
            *args,  # noqa: ANN002
            **kwargs: object,
        ) -> IO[bytes] | IO[str] | _Failing:
            f = real_open(self, mode, *args, **kwargs)
            return _Failing(f) if mode == "xb" else f

        monkeypatch.setattr(Path, "open", fake_open)

    @pytest.mark.parametrize("on", ["write", "close"])
    def test_a_failed_restore_leaves_no_partial_file(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, on: str
    ) -> None:
        png_bytes = _make_png_bytes()
        manager, path = self._row_without_file(tmp_path, png_bytes)
        self._failing_open(monkeypatch, on=on)

        with pytest.raises(OSError):
            manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        assert not must(path).exists()

        monkeypatch.undo()
        manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)
        assert must(path).read_bytes() == png_bytes

    def test_a_file_another_writer_made_is_never_removed(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        png_bytes = _make_png_bytes()
        manager, path = self._row_without_file(tmp_path, png_bytes)
        real_exists = Path.exists

        def exists_then_other_writer(self: Path) -> bool:
            answer = real_exists(self)
            if self == path and not answer:
                must(path).write_bytes(b"another writer's complete file")
            return answer

        monkeypatch.setattr(Path, "exists", exists_then_other_writer)

        manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        assert must(path).read_bytes() == b"another writer's complete file"


class TestGetAlbumArt:
    def test_returns_path_for_existing_art(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()

        cover_art_id = manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)
        result = manager.get_album_art(cover_art_id)

        assert result is not None
        assert result.exists()
        assert result.read_bytes() == png_bytes

    def test_returns_none_for_nonexistent_id(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)

        result = manager.get_album_art(999)

        assert result is None

    def test_returns_correct_path_after_multiple_inserts(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        red = _make_png_bytes(color=(255, 0, 0))
        blue = _make_png_bytes(color=(0, 0, 255))

        id_red = manager.add_album_art(red, owner_id=manager.ctx.database.owner_id)
        id_blue = manager.add_album_art(blue, owner_id=manager.ctx.database.owner_id)

        path_red = manager.get_album_art(id_red)
        path_blue = manager.get_album_art(id_blue)

        assert path_red is not None
        assert path_blue is not None
        assert path_red != path_blue
        assert path_red.read_bytes() == red
        assert path_blue.read_bytes() == blue


class TestReleaseIfUnreferenced:
    """Release removes the row and file only when no trackmetadata of any owner
    references them, and runs under CoverArtManager._lock."""

    def test_unreferenced_art_is_removed_with_its_file(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        cover_art_id = manager.add_album_art(
            _make_png_bytes(), owner_id=manager.ctx.database.owner_id
        )
        path = manager.get_album_art(cover_art_id)
        assert path is not None and path.exists()

        assert manager.release_if_unreferenced(cover_art_id) is True

        assert not path.exists()
        assert manager.get_album_art(cover_art_id) is None

    def test_an_unknown_id_is_a_no_op(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)

        assert manager.release_if_unreferenced(999) is False

    def test_the_same_image_can_be_added_again_after_release(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        png_bytes = _make_png_bytes()
        first_id = manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)
        manager.release_if_unreferenced(first_id)

        second_id = manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        assert must(manager.get_album_art(second_id)).read_bytes() == png_bytes

    def test_releasing_one_does_not_affect_another(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        id_red = manager.add_album_art(
            _make_png_bytes(color=(255, 0, 0)), owner_id=manager.ctx.database.owner_id
        )
        id_blue = manager.add_album_art(
            _make_png_bytes(color=(0, 0, 255)), owner_id=manager.ctx.database.owner_id
        )

        manager.release_if_unreferenced(id_red)

        assert manager.get_album_art(id_red) is None
        assert must(manager.get_album_art(id_blue)).exists()

    def test_art_another_users_track_references_is_never_stripped(self, tmp_path: Path) -> None:
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData
        from tests.owned_database import add_test_user

        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)
        cover_art_id = manager.add_album_art(
            _make_png_bytes(), owner_id=manager.ctx.database.owner_id
        )
        path = must(manager.get_album_art(cover_art_id))
        alex = add_test_user(db, "alex")
        track = Track(
            file_path=tmp_path / "music" / "alex" / "song.mp3",
            metadata=TrackMetaData(
                title="Song",
                artist="Artist",
                codec="mp3",
                duration=200.0,
                has_album_art=True,
                cover_art_id=cover_art_id,
            ),
        )
        assert db.add_track(track, owner_id=alex)
        revision = must(db.get_track_by_uuid(track.uuid_id, owner_id=alex)).revision

        assert manager.release_if_unreferenced(cover_art_id) is False

        assert path.exists()
        assert manager.get_album_art(cover_art_id) == path
        after = must(db.get_track_by_uuid(track.uuid_id, owner_id=alex))
        assert after.metadata.cover_art_id == cover_art_id
        assert after.revision == revision

    def test_a_failed_file_removal_keeps_the_row_so_a_later_call_finishes(
        self, tmp_path: Path
    ) -> None:
        # The row must not go first: a retry would find nothing to do and the
        # image would stay on disk for good.
        manager = _create_manager(tmp_path)
        cover_art_id = manager.add_album_art(
            _make_png_bytes(), owner_id=manager.ctx.database.owner_id
        )
        path = must(manager.get_album_art(cover_art_id))
        real_unlink = Path.unlink

        def refusing_unlink(self: Path, *args: bool, **kwargs: bool) -> None:
            if self == path:
                raise PermissionError(13, "Permission denied")
            return real_unlink(self, *args, **kwargs)

        with patch.object(Path, "unlink", refusing_unlink), pytest.raises(PermissionError):
            manager.release_if_unreferenced(cover_art_id)

        assert path.exists()
        assert manager.get_album_art(cover_art_id) == path  # the row is still there

        assert manager.release_if_unreferenced(cover_art_id) is True
        assert not path.exists()
        assert manager.get_album_art(cover_art_id) is None

    @pytest.mark.requires_chmod_denial
    def test_a_read_only_cover_folder_keeps_the_row_until_it_is_writable(
        self, tmp_path: Path
    ) -> None:
        manager = _create_manager(tmp_path)
        cover_art_id = manager.add_album_art(
            _make_png_bytes(), owner_id=manager.ctx.database.owner_id
        )
        path = must(manager.get_album_art(cover_art_id))
        folder = path.parent
        folder.chmod(0o555)
        try:
            with pytest.raises(OSError):
                manager.release_if_unreferenced(cover_art_id)
            assert path.exists()
            assert manager.get_album_art(cover_art_id) == path
        finally:
            folder.chmod(0o755)

        assert manager.release_if_unreferenced(cover_art_id) is True
        assert not path.exists()
        assert manager.get_album_art(cover_art_id) is None

    def test_a_referenced_row_is_never_touched_and_its_file_never_removed(
        self, tmp_path: Path
    ) -> None:
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)
        cover_art_id = manager.add_album_art(
            _make_png_bytes(), owner_id=manager.ctx.database.owner_id
        )
        path = must(manager.get_album_art(cover_art_id))
        track = Track(
            file_path=tmp_path / "music" / "song.mp3",
            metadata=TrackMetaData(
                title="Song",
                artist="Artist",
                codec="mp3",
                duration=200.0,
                has_album_art=True,
                cover_art_id=cover_art_id,
            ),
        )
        assert db.add_track(track)
        unlinked = []
        real_unlink = Path.unlink

        def spy_unlink(self: Path, *args: bool, **kwargs: bool) -> None:
            unlinked.append(self)
            return real_unlink(self, *args, **kwargs)

        with patch.object(Path, "unlink", spy_unlink):
            assert manager.release_if_unreferenced(cover_art_id) is False

        assert unlinked == []
        assert path.exists()
        assert manager.get_album_art(cover_art_id) == path

    def test_a_missing_file_still_releases_the_row(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        cover_art_id = manager.add_album_art(
            _make_png_bytes(), owner_id=manager.ctx.database.owner_id
        )
        must(manager.get_album_art(cover_art_id)).unlink()

        assert manager.release_if_unreferenced(cover_art_id) is True
        assert manager.get_album_art(cover_art_id) is None

    def test_the_reference_check_and_removal_run_under_the_manager_lock(
        self, tmp_path: Path
    ) -> None:
        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)
        cover_art_id = manager.add_album_art(
            _make_png_bytes(), owner_id=manager.ctx.database.owner_id
        )
        path = manager.get_album_art(cover_art_id)

        class _SpyLock:
            held = False

            def __enter__(self) -> Self:
                _SpyLock.held = True
                return self

            def __exit__(self, *exc: object) -> bool:
                _SpyLock.held = False
                return False

        manager._lock = _SpyLock()
        seen = []
        real_delete = db.delete_cover_art
        real_unlink = Path.unlink

        def spy_delete(*args: int, **kwargs: object) -> bool:
            seen.append(("delete", _SpyLock.held))
            return real_delete(*args, **kwargs)

        def spy_unlink(self: Path, *args: bool, **kwargs: bool) -> None:
            if self == path:
                seen.append(("unlink", _SpyLock.held))
            return real_unlink(self, *args, **kwargs)

        with (
            patch.object(db, "delete_cover_art", spy_delete),
            patch.object(Path, "unlink", spy_unlink),
        ):
            assert manager.release_if_unreferenced(cover_art_id) is True

        assert seen == [("delete", True), ("unlink", True)]


class TestCoverArtDatabaseIntegration:
    """Tests that cover_art_id flows through the track pipeline correctly."""

    def test_track_with_cover_art_id_is_stored_and_retrieved(self, tmp_path: Path) -> None:
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)

        png_bytes = _make_png_bytes()
        cover_art_id = manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        metadata = TrackMetaData(
            title="Test Song",
            artist="Test Artist",
            codec="mp3",
            duration=200.0,
            bitrate_kbps=320.0,
            sample_rate_hz=44100,
            channels=2,
            cover_art_id=cover_art_id,
        )
        track = Track(file_path=tmp_path / "song.mp3", metadata=metadata)
        db.add_track(track)

        tracks = db.get_tracks()
        assert len(tracks) == 1
        assert tracks[0].metadata.cover_art_id == cover_art_id

    def test_track_without_cover_art_has_none_cover_art_id(self, tmp_path: Path) -> None:
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)

        metadata = TrackMetaData(
            title="No Art Song",
            artist="Artist",
            codec="mp3",
            duration=100.0,
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
        )
        track = Track(file_path=tmp_path / "song.mp3", metadata=metadata)
        db.add_track(track)

        tracks = db.get_tracks()
        assert len(tracks) == 1
        assert tracks[0].metadata.cover_art_id is None

    def test_multiple_tracks_can_share_same_cover_art(self, tmp_path: Path) -> None:
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)

        png_bytes = _make_png_bytes()
        cover_art_id = manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        for i in range(3):
            metadata = TrackMetaData(
                title=f"Track {i}",
                artist="Artist",
                codec="mp3",
                duration=100.0,
                bitrate_kbps=128.0,
                sample_rate_hz=44100,
                channels=2,
                cover_art_id=cover_art_id,
            )
            track = Track(file_path=tmp_path / f"song_{i}.mp3", metadata=metadata)
            db.add_track(track)

        tracks = db.get_tracks()
        assert len(tracks) == 3
        for t in tracks:
            assert t.metadata.cover_art_id == cover_art_id


class TestGetTracksMissingCoverArt:
    def test_returns_tracks_with_has_album_art_and_no_cover_art_id(self, tmp_path: Path) -> None:
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)

        metadata = TrackMetaData(
            title="Has Art",
            artist="Artist",
            codec="mp3",
            duration=100.0,
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
            has_album_art=True,
        )
        track = Track(file_path=tmp_path / "song.mp3", metadata=metadata)
        db.add_track(track)

        missing = db.get_tracks_missing_cover_art()

        assert len(missing) == 1
        assert missing[0].metadata.has_album_art is True
        assert missing[0].metadata.cover_art_id is None
        assert missing[0].revision > 0

    def test_does_not_return_tracks_without_album_art(self, tmp_path: Path) -> None:
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)

        metadata = TrackMetaData(
            title="No Art",
            artist="Artist",
            codec="mp3",
            duration=100.0,
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
            has_album_art=False,
        )
        track = Track(file_path=tmp_path / "song.mp3", metadata=metadata)
        db.add_track(track)

        missing = db.get_tracks_missing_cover_art()

        assert len(missing) == 0

    def test_does_not_return_tracks_with_cover_art_id_already_set(self, tmp_path: Path) -> None:
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)

        png_bytes = _make_png_bytes()
        cover_art_id = manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        metadata = TrackMetaData(
            title="Already Set",
            artist="Artist",
            codec="mp3",
            duration=100.0,
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
            has_album_art=True,
            cover_art_id=cover_art_id,
        )
        track = Track(file_path=tmp_path / "song.mp3", metadata=metadata)
        db.add_track(track)

        missing = db.get_tracks_missing_cover_art()

        assert len(missing) == 0


class TestUpdateTrackCoverArtId:
    def test_updates_cover_art_id_on_existing_track(self, tmp_path: Path) -> None:
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)

        png_bytes = _make_png_bytes()
        cover_art_id = manager.add_album_art(png_bytes, owner_id=manager.ctx.database.owner_id)

        metadata = TrackMetaData(
            title="Song",
            artist="Artist",
            codec="mp3",
            duration=100.0,
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
            has_album_art=True,
        )
        track = Track(file_path=tmp_path / "song.mp3", metadata=metadata)
        db.add_track(track)

        result = db.update_track_cover_art_id(track.uuid_id, cover_art_id)

        assert result is True
        tracks = db.get_tracks()
        assert tracks[0].metadata.cover_art_id == cover_art_id

    def test_returns_false_for_nonexistent_uuid(self, tmp_path: Path) -> None:
        db = _create_database(tmp_path)

        result = db.update_track_cover_art_id("nonexistent-uuid", 1)

        assert result is False

    def test_update_bumps_tracks_last_updated(self, tmp_path: Path) -> None:
        """Cover-art backfill bumps the track's revision so incremental sync
        sees the assignment; it also keeps ``tracks.last_updated`` current for
        display freshness, which this test guards."""
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)
        cover_art_id = db.insert_cover_art(
            sha256="art_sha",
            phash="abc123",
            phash_prefix="abc1",
            file_path=str(tmp_path / "art.jpg"),
        )

        metadata = TrackMetaData(
            title="Song",
            artist="Artist",
            codec="mp3",
            duration=100.0,
            bitrate_kbps=128.0,
            sample_rate_hz=44100,
            channels=2,
            has_album_art=True,
        )
        track = Track(file_path=tmp_path / "song.mp3", metadata=metadata)
        db.add_track(track)
        # add_track stamped the current epoch second, and the product bump uses
        # SQLite unixepoch() (not patchable from Python). Backdate the row
        # instead of sleeping past a second so the bump is visible.
        with db._connection(commit=True) as conn:
            conn.execute(
                "UPDATE tracks SET last_updated = last_updated - 10 WHERE uuid_id = ?",
                (track.uuid_id,),
            )
        original = db.get_tracks()[0].last_updated

        assert db.update_track_cover_art_id(track.uuid_id, cover_art_id) is True

        bumped = db.get_tracks()[0].last_updated
        assert bumped > original


class TestDedupeReuseRace:
    """``add_album_art`` hands out an existing id without holding a reference,
    and the track insert commits later. A release in between (for example another
    ingest's failure) removes the row, so the insert must notice the vanished art
    and the organizer must re-register it."""

    def _ingest_setup(
        self, tmp_path: Path
    ) -> tuple[
        OwnedTestDatabase, OwnedManager, Path, Library, type[Organizer], type[OrganizerContext]
    ]:
        from app.library import Library
        from app.services.organizer import Organizer, OrganizerContext

        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)
        root = tmp_path / "music" / "owner"
        library = Library(db, db.owner_id, root=root)
        return db, manager, root, library, Organizer, OrganizerContext

    def test_add_track_refuses_a_cover_art_id_that_no_longer_exists(self, tmp_path: Path) -> None:
        from app.database.core import CoverArtGone
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)
        cover_art_id = manager.add_album_art(
            _make_png_bytes(), owner_id=manager.ctx.database.owner_id
        )
        assert manager.release_if_unreferenced(cover_art_id)
        track = Track(
            file_path=tmp_path / "music" / "owner" / "a.mp3",
            metadata=TrackMetaData(
                title="T",
                artist="Gone Artist",
                codec="mp3",
                duration=1.0,
                has_album_art=True,
                cover_art_id=cover_art_id,
            ),
        )

        with pytest.raises(CoverArtGone):
            db.add_track(track)

        assert db.get_track_by_uuid(track.uuid_id) is None
        assert db.get_artists() == []

    def test_a_release_between_dedupe_and_insert_is_healed_by_re_registering(
        self, tmp_path: Path
    ) -> None:
        from app.models.track_meta_data import TrackMetaData

        db, manager, root, library, Organizer, OrganizerContext = self._ingest_setup(tmp_path)
        art = _make_png_bytes()
        # Another ingest just created this art and has not inserted its track.
        stale_id = manager.add_album_art(art, owner_id=manager.ctx.database.owner_id)

        def add_after_the_other_ingest_failed(track: Track) -> bool:
            # The other ingest fails now and releases "its" art, after our
            # dedupe returned the same id but before our insert commits.
            manager.release_if_unreferenced(stale_id)
            return library.add_track(track)

        calls = []

        def add_to_database(track: Track) -> bool:
            calls.append(track.metadata.cover_art_id)
            if len(calls) == 1:
                return add_after_the_other_ingest_failed(track)
            return library.add_track(track)

        organizer = Organizer(
            OrganizerContext(
                music_library_dir=root,
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=add_to_database,
                add_cover_art=lambda data, owner: manager.add_album_art_with_status(
                    data, owner_id=owner
                ),
                release_cover_art=manager.release_if_unreferenced,
                owner_id=db.owner_id,
            )
        )
        source = tmp_path / "import" / "song.mp3"
        source.parent.mkdir(parents=True)
        source.write_bytes(b"audio")

        with (
            patch("app.services.organizer.get_track_metadata") as get_track_metadata,
            patch("app.services.organizer.extract_cover_art_bytes", return_value=art),
        ):
            get_track_metadata.return_value = TrackMetaData(
                title="T",
                artist="Artist",
                duration=1.0,
                has_album_art=True,
            )
            assert organizer.organize(file_path=source) is ImportOutcome.IMPORTED

        [track] = db.get_tracks()
        cover_art_id = track.metadata.cover_art_id
        assert cover_art_id is not None
        assert calls[0] == stale_id
        path = manager.get_album_art(cover_art_id)
        assert path is not None and path.read_bytes() == art
        assert (root / "Artist" / "song.mp3").is_file()


class TestAnOversizedImageIsRefusedLikeAnyInvalidImage:
    """An image over Pillow's pixel limit raises DecompressionBombError, which
    must not escape the callers (they catch the ValueError the docstring
    promises): an import would break instead of landing without art, and a
    startup backfill would abort. The limit is lowered for the test so a 100 x 100
    image is over it."""

    @pytest.fixture(autouse=True)
    def _low_pixel_limit(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(Image, "MAX_IMAGE_PIXELS", 1000)  # over 2x -> DecompressionBombError

    def test_an_oversized_image_raises_value_error_and_stores_nothing(self, tmp_path: Path) -> None:
        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)
        image = _make_png_bytes(100, 100)

        with pytest.raises(ValueError):
            manager.add_album_art_with_status(image, owner_id=manager.ctx.database.owner_id)

        assert db.get_cover_art_by_sha256(hashlib.sha256(image).hexdigest()) is None
        assert list((tmp_path / "cover_art").iterdir()) == []

    def test_an_import_with_an_oversized_cover_lands_without_art(self, tmp_path: Path) -> None:
        from app.library import Library
        from app.models.track_meta_data import TrackMetaData
        from app.services.import_outcome import ImportOutcome
        from app.services.organizer import Organizer, OrganizerContext

        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)
        root = tmp_path / "music" / "owner"
        library = Library(db, db.owner_id, root=root)
        organizer = Organizer(
            OrganizerContext(
                music_library_dir=root,
                should_organize_files=True,
                should_copy_files=False,
                add_to_database=library.add_track,
                add_cover_art=lambda data, owner: manager.add_album_art_with_status(
                    data, owner_id=owner
                ),
                release_cover_art=manager.release_if_unreferenced,
            )
        )
        source = tmp_path / "import" / "song.mp3"
        source.parent.mkdir(parents=True)
        source.write_bytes(b"audio")

        with (
            patch(
                "app.services.organizer.get_track_metadata",
                return_value=TrackMetaData(
                    title="T", artist="Artist", duration=1.0, has_album_art=True
                ),
            ),
            patch(
                "app.services.organizer.extract_cover_art_bytes",
                return_value=_make_png_bytes(100, 100),
            ),
        ):
            assert organizer.organize(source) is ImportOutcome.IMPORTED

        [track] = db.get_tracks()
        assert track.metadata.cover_art_id is None
        assert (root / "Artist" / "song.mp3").is_file()

    def test_the_backfill_skips_an_oversized_cover_and_goes_on(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)
        meta = {"artist": "Artist", "codec": "mp3", "duration": 1.0, "has_album_art": True}
        bomb_track = Track(file_path=tmp_path / "a.mp3", metadata=TrackMetaData(title="A", **meta))
        good_track = Track(file_path=tmp_path / "b.mp3", metadata=TrackMetaData(title="B", **meta))
        for t in (bomb_track, good_track):
            t.file_path.write_bytes(b"audio")
            assert db.add_track(t)
        monkeypatch.setattr(Image, "MAX_IMAGE_PIXELS", 3000)  # 100 x 100 over it, 30 x 30 under
        art = {
            bomb_track.file_path: _make_png_bytes(100, 100),
            good_track.file_path: _make_png_bytes(30, 30),
        }
        monkeypatch.setattr(
            "app.services.cover_art_manager.extract_cover_art_bytes", lambda path: art[Path(path)]
        )

        manager.backfill_cover_art()

        by_title = {t.metadata.title: t.metadata.cover_art_id for t in db.get_tracks()}
        assert by_title["A"] is None
        assert by_title["B"] is not None


class TestTheBackfillReleasesArtItCreated:
    """Art the backfill created for a track whose update is then refused (the
    track went away meanwhile) is released again instead of staying as an orphan
    row and file; art that already existed (shared) is never touched."""

    def _setup(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> tuple[OwnedTestDatabase, OwnedManager, bytes]:
        from app.models.track import Track
        from app.models.track_meta_data import TrackMetaData

        db = _create_database(tmp_path)
        manager = _create_manager(tmp_path, database=db)
        track = Track(
            file_path=tmp_path / "a.mp3",
            metadata=TrackMetaData(
                title="A", artist="Artist", codec="mp3", duration=1.0, has_album_art=True
            ),
        )
        track.file_path.write_bytes(b"audio")
        assert db.add_track(track)
        image = _make_png_bytes(64, 64)
        monkeypatch.setattr(
            "app.services.cover_art_manager.extract_cover_art_bytes", lambda path: image
        )
        monkeypatch.setattr(
            db, "update_track_cover_art_id", lambda uuid_id, cover_art_id, *, owner_id: False
        )
        return db, manager, image

    def test_created_art_is_released_when_the_track_update_is_refused(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        db, manager, image = self._setup(tmp_path, monkeypatch)

        manager.backfill_cover_art()

        assert db.get_cover_art_by_sha256(hashlib.sha256(image).hexdigest()) is None
        assert list((tmp_path / "cover_art").iterdir()) == []

    def test_existing_art_is_kept_when_the_track_update_is_refused(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _db, manager, image = self._setup(tmp_path, monkeypatch)
        existing = manager.add_album_art(image, owner_id=manager.ctx.database.owner_id)

        manager.backfill_cover_art()

        assert manager.get_album_art(existing) is not None
        assert must(manager.get_album_art(existing)).is_file()


class TestAStoredRowIsReusedOnlyWithItsFile:
    def test_a_row_whose_file_is_gone_is_written_again(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        owner = manager.ctx.database.owner_id
        image = _make_png_bytes()
        first = manager.add_album_art(image, owner_id=owner)
        stored = must(manager.get_album_art(first))
        stored.unlink()

        second = manager.add_album_art(image, owner_id=owner)

        assert second == first
        assert stored.is_file()
        assert stored.read_bytes() == image

    def test_a_near_match_whose_file_is_gone_is_not_reused(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        owner = manager.ctx.database.owner_id
        original = _make_png_bytes(100, 100)
        first = manager.add_album_art(original, owner_id=owner)
        _use_art(manager.ctx.database, first)
        must(manager.get_album_art(first)).unlink()
        near = _make_png_bytes(90, 90)
        assert hashlib.sha256(near).hexdigest() != hashlib.sha256(original).hexdigest()

        second = manager.add_album_art(near, owner_id=owner)

        assert second != first
        assert must(manager.get_album_art(second)).is_file()


class TestAWriteThatFailsLeavesNoPartialImage:
    """A write or close that fails after the exclusive create removes the file
    it made, so a later exclusive open cannot meet a half-written image and
    take it for one another writer finished."""

    @staticmethod
    def _failing_create(monkeypatch: pytest.MonkeyPatch, *, on: str) -> list[Path]:
        import errno

        real_open = Path.open
        created = []

        class _Failing:
            def __init__(self, f: IO[bytes]) -> None:
                self._f = f

            def write(self, data: bytes) -> None:
                self._f.write(data[: len(data) // 2])
                if on == "write":
                    raise OSError(errno.ENOSPC, "No space left on device")

            def __enter__(self) -> Self:
                return self

            def __exit__(self, *exc: object) -> bool:
                self._f.close()
                if on == "close" and exc[0] is None:
                    raise OSError(errno.ENOSPC, "No space left on device")
                return False

        def fake_open(
            self: Path,
            mode: str = "r",
            # Reason: no one type fits every positional argument of open
            *args,  # noqa: ANN002
            **kwargs: object,
        ) -> IO[bytes] | IO[str] | _Failing:
            f = real_open(self, mode, *args, **kwargs)
            if mode != "xb":
                return f
            created.append(self)
            return _Failing(f)

        monkeypatch.setattr(Path, "open", fake_open)
        return created

    @pytest.mark.parametrize("on", ["write", "close"])
    def test_no_file_is_left_and_no_row_references_it(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, on: str
    ) -> None:
        manager = _create_manager(tmp_path)
        image = _make_png_bytes()
        created = self._failing_create(monkeypatch, on=on)

        with pytest.raises(OSError):
            manager.add_album_art(image, owner_id=manager.ctx.database.owner_id)

        assert len(created) == 1
        assert not created[0].exists()
        assert (
            manager.ctx.database.get_cover_art_by_sha256(hashlib.sha256(image).hexdigest()) is None
        )

        monkeypatch.undo()
        art_id = manager.add_album_art(image, owner_id=manager.ctx.database.owner_id)
        assert must(manager.get_album_art(art_id)).read_bytes() == image


class TestALookAlikeIsNotReused:
    @staticmethod
    def _store(manager: OwnedManager, tmp_path: Path, name: str, phash_int: int) -> int:
        phash = f"{phash_int:016x}"
        path = tmp_path / "cover_art" / f"{name}.png"
        path.write_bytes(b"x")
        art_id = manager.ctx.database.insert_cover_art(
            sha256=name * 8, phash=phash, phash_prefix=phash[:2], file_path=str(path)
        )
        _use_art(manager.ctx.database, art_id)
        return art_id

    @staticmethod
    def _image_and_phash_int(manager: OwnedManager) -> tuple[bytes, int]:
        import imagehash

        image = _make_png_bytes(64, 64, (255, 0, 0))
        return image, int(str(imagehash.phash(Image.open(BytesIO(image)))), 16)

    def test_a_stored_cover_with_a_near_perceptual_hash_is_not_reused(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        image, base = self._image_and_phash_int(manager)
        far = self._store(manager, tmp_path, "aaaa", base ^ 0xFF)
        near = self._store(manager, tmp_path, "bbbb", base ^ 0x07)

        result = manager.add_album_art_with_status(image, owner_id=manager.ctx.database.owner_id)

        assert result.was_created is True
        assert result.cover_art_id not in (far, near)
        assert must(manager.get_album_art(result.cover_art_id)).read_bytes() == image


class TestTheImageIsWrittenWhole:
    """The image is written under a temporary name in its own folder, synced,
    then renamed to its own name: a kill leaves no partial image under that
    name, a partial one an earlier run left there is written again, and a
    temporary file a killed run left is never taken for an image."""

    @staticmethod
    def _own_name(manager: CoverArtManager, image: bytes) -> Path:
        return manager.ctx.cover_art_dir / f"{hashlib.sha256(image).hexdigest()}.png"

    @staticmethod
    def _temporary_name(path: Path) -> Path:
        return path.with_name(f".{path.name}.partial")

    def test_a_partial_file_with_no_row_is_written_again_whole(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        image = _make_png_bytes()
        path = self._own_name(manager, image)
        path.write_bytes(image[: len(image) // 2])

        art_id = manager.add_album_art(image, owner_id=manager.ctx.database.owner_id)

        assert manager.get_album_art(art_id) == path
        assert path.read_bytes() == image

    def test_an_empty_file_of_a_stored_row_is_written_again_whole(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        image = _make_png_bytes()
        art_id = manager.add_album_art(image, owner_id=manager.ctx.database.owner_id)
        path = must(manager.get_album_art(art_id))
        path.write_bytes(b"")

        assert manager.add_album_art(image, owner_id=manager.ctx.database.owner_id) == art_id

        assert path.read_bytes() == image

    def test_a_failed_rename_leaves_no_image_and_no_row(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        import errno
        import os

        manager = _create_manager(tmp_path)
        image = _make_png_bytes()

        def refused(source: Path, target: Path) -> NoReturn:
            raise OSError(errno.EIO, "Input/output error")

        monkeypatch.setattr(os, "replace", refused)
        with pytest.raises(OSError):
            manager.add_album_art(image, owner_id=manager.ctx.database.owner_id)
        monkeypatch.undo()

        assert not self._own_name(manager, image).exists()
        assert (
            manager.ctx.database.get_cover_art_by_sha256(hashlib.sha256(image).hexdigest()) is None
        )
        assert list(manager.ctx.cover_art_dir.iterdir()) == []

    def test_a_temporary_file_a_killed_run_left_is_removed_at_the_start(
        self, tmp_path: Path
    ) -> None:
        manager = _create_manager(tmp_path)
        image = _make_png_bytes()
        left = self._temporary_name(self._own_name(manager, image))
        left.write_bytes(image[:10])

        _create_manager(tmp_path, database=manager.ctx.database)

        assert list(manager.ctx.cover_art_dir.iterdir()) == []

    def test_a_temporary_file_met_at_the_write_is_never_taken_for_the_image(
        self, tmp_path: Path
    ) -> None:
        manager = _create_manager(tmp_path)
        image = _make_png_bytes()
        path = self._own_name(manager, image)
        self._temporary_name(path).write_bytes(image[:10])

        art_id = manager.add_album_art(image, owner_id=manager.ctx.database.owner_id)

        assert manager.get_album_art(art_id) == path
        assert path.read_bytes() == image
        assert list(manager.ctx.cover_art_dir.iterdir()) == [path]

    def test_the_start_sweep_removes_only_the_writers_own_temporaries(self, tmp_path: Path) -> None:
        manager = _create_manager(tmp_path)
        folder = manager.ctx.cover_art_dir
        own = folder / f".{'a' * 64}.png.partial"
        own.write_bytes(b"half")
        backup = folder / ".backup.partial"
        backup.write_bytes(b"kept")
        notes = folder / ".notes.partial"
        notes.write_bytes(b"kept")
        lookalike = folder / f".{'b' * 64}.jpg.partial"
        lookalike.mkdir()

        _create_manager(tmp_path, database=manager.ctx.database)

        assert not own.exists()
        assert backup.read_bytes() == b"kept"
        assert notes.read_bytes() == b"kept"
        assert lookalike.is_dir()

    @staticmethod
    def _record_the_syncs(
        monkeypatch: pytest.MonkeyPatch, *, file_sync_fails: bool = False
    ) -> list[tuple[object, ...]]:
        import errno
        import os

        from app.services import cover_art_manager

        events: list[tuple[object, ...]] = []

        def fsync_file(path: Path) -> None:
            events.append(("fsync_file", path.name, path.read_bytes()))
            if file_sync_fails:
                raise OSError(errno.EIO, "Input/output error")

        def fsync_dir(path: Path) -> None:
            events.append(("fsync_dir", path))

        real_replace = os.replace

        def replace(source: Path, target: Path) -> None:
            events.append(("rename", Path(source).name, Path(target).name))
            real_replace(source, target)

        monkeypatch.setattr(cover_art_manager, "fsync_file", fsync_file)
        monkeypatch.setattr(cover_art_manager, "fsync_dir", fsync_dir)
        monkeypatch.setattr(os, "replace", replace)
        return events

    def test_the_temporary_is_written_then_synced_then_renamed_then_the_folder_is_synced(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        manager = _create_manager(tmp_path)
        image = _make_png_bytes()
        path = self._own_name(manager, image)
        events = self._record_the_syncs(monkeypatch)

        manager.add_album_art(image, owner_id=manager.ctx.database.owner_id)

        assert events == [
            ("fsync_file", self._temporary_name(path).name, image),
            ("rename", self._temporary_name(path).name, path.name),
            ("fsync_dir", manager.ctx.cover_art_dir),
        ]

    def test_a_failed_file_sync_leaves_no_image_no_temporary_and_no_row(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        manager = _create_manager(tmp_path)
        image = _make_png_bytes()
        events = self._record_the_syncs(monkeypatch, file_sync_fails=True)

        with pytest.raises(OSError):
            manager.add_album_art(image, owner_id=manager.ctx.database.owner_id)

        assert [e[0] for e in events] == ["fsync_file"]
        assert list(manager.ctx.cover_art_dir.iterdir()) == []
        assert (
            manager.ctx.database.get_cover_art_by_sha256(hashlib.sha256(image).hexdigest()) is None
        )


class TestAFailedReadIsNotAnAbsentRow:
    """A read that fails (a locked database) is unknown, not "the row is gone":
    a release must not answer False, or its caller clears the journal that
    would retry it and the image is left for good."""

    @staticmethod
    def _locked(*args: object, **kwargs: object) -> NoReturn:
        raise sqlite3.OperationalError("database is locked")

    def _unreferenced(self, tmp_path: Path) -> tuple[OwnedManager, int, Path]:
        manager = _create_manager(tmp_path)
        cover_art_id = manager.add_album_art(
            _make_png_bytes(), owner_id=manager.ctx.database.owner_id
        )
        path = manager.get_album_art(cover_art_id)
        assert path is not None and path.exists()
        return manager, cover_art_id, path

    def test_release_if_unreferenced_raises_and_keeps_the_row_and_the_file(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        manager, cover_art_id, path = self._unreferenced(tmp_path)
        monkeypatch.setattr(manager.ctx.database, "_connection", self._locked)

        with pytest.raises(sqlite3.OperationalError):
            manager.release_if_unreferenced(cover_art_id)

        monkeypatch.undo()
        assert path.exists()
        assert manager.get_album_art(cover_art_id) == path

    def test_release_for_commit_raises_and_keeps_the_row_and_the_file(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        manager, cover_art_id, path = self._unreferenced(tmp_path)
        monkeypatch.setattr(manager.ctx.database, "_connection", self._locked)

        with pytest.raises(sqlite3.OperationalError):
            manager.release_for_commit(
                cover_art_id, owner_id=manager.ctx.database.owner_id, operation_uuid="op-1"
            )

        monkeypatch.undo()
        assert path.exists()
        assert manager.get_album_art(cover_art_id) == path

    def test_get_album_art_raises_instead_of_answering_none(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        manager, cover_art_id, _ = self._unreferenced(tmp_path)
        monkeypatch.setattr(manager.ctx.database, "_connection", self._locked)

        with pytest.raises(sqlite3.OperationalError):
            manager.get_album_art(cover_art_id)

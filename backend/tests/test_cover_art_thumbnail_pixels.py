"""Cover art thumbnails keep what the full picture shows: the EXIF orientation of
a JPEG and the transparent parts of a picture, composited rather than dropped."""

from io import BytesIO
from pathlib import Path

from PIL import Image

from app.services.cover_art_thumbnails import THUMBNAIL_BACKGROUND, thumbnail_bytes


def _thumbnail(path: Path, size: int) -> Image.Image:
    return Image.open(BytesIO(thumbnail_bytes(path, size)))


def _rgb(image: Image.Image, xy: tuple[int, int]) -> tuple[int, int, int]:
    value = image.getpixel(xy)
    assert isinstance(value, tuple)
    return (int(value[0]), int(value[1]), int(value[2]))


def test_a_rotated_jpeg_is_thumbnailed_upright(tmp_path: Path) -> None:
    raw = Image.new("RGB", (400, 200), (0, 0, 255))
    raw.paste((255, 0, 0), (0, 0, 100, 100))
    exif = Image.Exif()
    exif[0x0112] = 6
    source = tmp_path / "rotated.jpg"
    raw.save(source, "JPEG", quality=95, exif=exif.tobytes())

    with _thumbnail(source, 128) as thumb:
        assert thumb.format == "JPEG"
        assert thumb.size == (64, 128)
        top_right = _rgb(thumb, (56, 4))
        top_left = _rgb(thumb, (4, 4))

    assert top_right[0] > 200 and top_right[2] < 80, top_right
    assert top_left[2] > 200 and top_left[0] < 80, top_left


def test_transparent_parts_of_a_picture_show_the_background(tmp_path: Path) -> None:
    raw = Image.new("RGBA", (300, 300), (0, 0, 0, 0))
    raw.paste((200, 30, 30, 255), (0, 0, 150, 300))
    source = tmp_path / "transparent.png"
    raw.save(source, "PNG")

    with _thumbnail(source, 128) as thumb:
        opaque = _rgb(thumb, (20, 64))
        transparent = _rgb(thumb, (110, 64))

    assert opaque[0] > 150 and opaque[1] < 90, opaque
    pairs = zip(transparent, THUMBNAIL_BACKGROUND, strict=True)
    assert all(abs(c - b) <= 6 for c, b in pairs), transparent

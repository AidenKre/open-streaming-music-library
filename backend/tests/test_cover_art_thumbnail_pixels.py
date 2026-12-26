"""Cover art thumbnails keep what the full picture shows: its EXIF orientation where
that can be read, the transparent parts of a picture, composited rather than dropped, and the
colours its own profile gives it."""

import struct
from collections.abc import Callable
from io import BytesIO
from pathlib import Path
from typing import cast

import pytest
from PIL import Image, ImageCms, PngImagePlugin

from app.services.cover_art_thumbnails import THUMBNAIL_BACKGROUND, thumbnail_bytes
from tests.icc_profiles import cyan_is_middle_grey, linear_grey, red_and_blue_swapped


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


@pytest.mark.parametrize("kind", ["JPEG", "PNG"])
@pytest.mark.parametrize(
    "exif", [b"Exif\0\0garbage!", b"Exif\0\0MM\0*"], ids=["no-exif-header", "cut-short"]
)
def test_a_picture_with_unreadable_exif_is_thumbnailed_as_it_is_stored(
    tmp_path: Path, kind: str, exif: bytes
) -> None:
    raw = Image.new("RGB", (400, 200), (0, 0, 255))
    raw.paste((255, 0, 0), (0, 0, 100, 100))
    source = tmp_path / "odd"
    # Without a resolution of its own, opening a JPEG already reads its EXIF.
    raw.save(source, kind, dpi=(72, 72), exif=exif)

    with _thumbnail(source, 128) as thumb:
        assert thumb.size == (128, 64)
        assert _is_near(_rgb(thumb, (4, 4)), (255, 0, 0))
        assert _is_near(_rgb(thumb, (124, 60)), (0, 0, 255))


def test_a_png_whose_exif_text_is_damaged_is_thumbnailed_as_it_is_stored(tmp_path: Path) -> None:
    text = PngImagePlugin.PngInfo()
    text.add_text("Raw profile type exif", "\nexif\n4\nnot hexadecimal")
    source = tmp_path / "odd.png"
    Image.new("RGB", (400, 200), (0, 0, 255)).save(source, pnginfo=text)

    with _thumbnail(source, 128) as thumb:
        assert thumb.size == (128, 64)
        assert _is_near(_rgb(thumb, (64, 32)), (0, 0, 255))


def _exif_with_a_broken_gps_entry(orientation: int) -> bytes:
    """EXIF of two entries: the orientation, and a place of the GPS data before the
    start of the block."""
    entries = struct.pack(">HHLHH", 0x0112, 3, 1, orientation, 0)
    entries += struct.pack(">HHLl", 0x8825, 9, 1, -1)
    return b"Exif\0\0MM\0*" + struct.pack(">LH", 8, 2) + entries + bytes(4)


@pytest.mark.parametrize(
    "orientation, size, red_corner",
    [
        (2, (128, 64), (124, 4)),
        (3, (128, 64), (124, 60)),
        (4, (128, 64), (4, 60)),
        (5, (64, 128), (4, 4)),
        (6, (64, 128), (60, 4)),
        (7, (64, 128), (60, 124)),
        (8, (64, 128), (4, 124)),
    ],
)
def test_a_readable_orientation_is_followed_though_another_exif_entry_is_broken(
    tmp_path: Path, orientation: int, size: tuple[int, int], red_corner: tuple[int, int]
) -> None:
    raw = Image.new("RGB", (400, 200), (0, 0, 255))
    raw.paste((255, 0, 0), (0, 0, 100, 100))
    source = tmp_path / "turned.png"
    raw.save(source, "PNG", exif=_exif_with_a_broken_gps_entry(orientation))

    with _thumbnail(source, 128) as thumb:
        assert thumb.size == size
        assert _is_near(_rgb(thumb, red_corner), (255, 0, 0))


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


def _shown(path: Path, picture: Image.Image, profile: bytes | None) -> tuple[int, int, int]:
    """The middle of the thumbnail of ``picture``, stored at ``path`` with ``profile``."""
    kind = "JPEG" if path.suffix == ".jpg" else "PNG"
    picture.save(path, kind, icc_profile=profile, **({"quality": 95} if kind == "JPEG" else {}))
    with _thumbnail(path, 128) as thumb:
        return _rgb(thumb, (thumb.width // 2, thumb.height // 2))


def _is_near(shown: tuple[int, int, int], expected: tuple[int, int, int]) -> bool:
    # A JPEG gives a flat colour back to within a few steps.
    return all(abs(a - b) <= 4 for a, b in zip(shown, expected, strict=True))


@pytest.mark.parametrize(
    "name, picture, profile, expected",
    [
        (
            "a.jpg",
            Image.new("RGB", (900, 600), (200, 90, 30)),
            red_and_blue_swapped(),
            (30, 90, 200),
        ),
        (
            "a.png",
            Image.new("RGB", (300, 300), (200, 90, 30)),
            red_and_blue_swapped(),
            (30, 90, 200),
        ),
        (
            "a.png",
            Image.new("RGB", (300, 300), (200, 90, 30)).quantize(4),
            red_and_blue_swapped(),
            (30, 90, 200),
        ),
        # Half of the light is 188 in sRGB.
        ("a.jpg", Image.new("L", (300, 300), 128), linear_grey(), (188, 188, 188)),
        (
            "a.jpg",
            Image.new("CMYK", (300, 300), (255, 0, 0, 0)),
            cyan_is_middle_grey(),
            (119, 119, 119),
        ),
    ],
    ids=["jpeg", "png", "palette", "grey", "cmyk"],
)
def test_a_picture_with_its_own_profile_is_converted_to_srgb(
    tmp_path: Path,
    name: str,
    picture: Image.Image,
    profile: bytes,
    expected: tuple[int, int, int],
) -> None:
    shown = _shown(tmp_path / name, picture, profile)

    assert _is_near(shown, expected), shown


def test_transparent_parts_stay_the_background_when_the_colours_are_converted(
    tmp_path: Path,
) -> None:
    raw = Image.new("RGBA", (300, 300), (0, 0, 0, 0))
    raw.paste((200, 90, 30, 255), (0, 0, 150, 300))
    source = tmp_path / "transparent.png"
    raw.save(source, "PNG", icc_profile=red_and_blue_swapped())

    with _thumbnail(source, 128) as thumb:
        opaque = _rgb(thumb, (20, 64))
        transparent = _rgb(thumb, (110, 64))

    assert _is_near(opaque, (30, 90, 200)), opaque
    assert _is_near(transparent, THUMBNAIL_BACKGROUND), transparent


@pytest.mark.parametrize(
    "clear, transparent_colour",
    [(Image.new("LA", (300, 300), (0, 0)), None), (Image.new("L", (300, 300), 0), 0)],
    ids=["alpha-channel", "one-transparent-colour"],
)
def test_a_transparent_grey_picture_has_the_greys_of_its_profile(
    tmp_path: Path, clear: Image.Image, transparent_colour: int | None
) -> None:
    raw = clear.copy()
    raw.paste((128, 255) if raw.mode == "LA" else 128, (0, 0, 150, 300))
    source = tmp_path / "grey.png"
    raw.save(source, "PNG", icc_profile=linear_grey(), transparency=transparent_colour)

    with _thumbnail(source, 128) as thumb:
        opaque = _rgb(thumb, (20, 64))
        transparent = _rgb(thumb, (110, 64))

    assert _is_near(opaque, (188, 188, 188)), opaque
    assert _is_near(transparent, THUMBNAIL_BACKGROUND), transparent


def _deep_grey(columns: tuple[int, ...]) -> Image.Image:
    """A 16-bit grey picture of 300 by 300 pixels with these greys side by side."""
    picture = Image.new("I;16", (300, 300))
    width = 300 // len(columns)
    for at, grey in enumerate(columns):
        # Pasting a bare number would keep only its lowest 8 bits.
        picture.paste(Image.new("I;16", (width, 300), grey), (at * width, 0))
    return picture


def test_a_grey_picture_of_16_bits_keeps_its_greys(tmp_path: Path) -> None:
    source = tmp_path / "deep.png"
    _deep_grey((2570, 20_000, 40_000, 60_000)).save(source, "PNG")

    with _thumbnail(source, 128) as thumb:
        greys = [_rgb(thumb, (x, 64)) for x in (16, 48, 80, 112)]

    # 65535 is white, 255.
    for shown, grey in zip(greys, (10, 78, 156, 233), strict=True):
        assert _is_near(shown, (grey, grey, grey)), greys


def test_the_transparent_colour_of_a_grey_picture_of_16_bits_shows_the_background(
    tmp_path: Path,
) -> None:
    source = tmp_path / "deep.png"
    # Both are 78 in 8 bits; only one of them is the transparent colour.
    _deep_grey((20_001, 20_000)).save(source, "PNG", transparency=20_000)

    with _thumbnail(source, 128) as thumb:
        opaque = _rgb(thumb, (20, 64))
        transparent = _rgb(thumb, (110, 64))

    assert _is_near(opaque, (78, 78, 78)), opaque
    assert _is_near(transparent, THUMBNAIL_BACKGROUND), transparent


def test_only_a_profile_that_can_be_used_changes_the_colours(tmp_path: Path) -> None:
    raw = Image.new("RGB", (300, 300), (200, 90, 30))
    whole = red_and_blue_swapped()
    shown = {
        name: _shown(tmp_path / f"{name}.jpg", raw, profile)
        for name, profile in {
            "whole": whole,
            "none": None,
            "not a profile": b"not a profile",
            "cut short": whole[:200],
            "of grey pixels": linear_grey(),
        }.items()
    }

    assert _is_near(shown.pop("whole"), (30, 90, 200))
    assert all(_is_near(colour, (200, 90, 30)) for colour in shown.values()), shown


def _striped(clear: Image.Image, colour: int | tuple[int, ...]) -> Image.Image:
    """``clear`` with every second column of pixels in ``colour``."""
    picture = clear.copy()
    for x in range(1, picture.width, 2):
        picture.paste(colour, (x, 0, x + 1, picture.height))
    return picture


def _with_transparent(picture: Image.Image, colour: int) -> Image.Image:
    picture.info["transparency"] = colour
    return picture


def _two_colours(first: tuple[int, int, int], second: tuple[int, int, int]) -> Image.Image:
    """A palette picture of 512 by 512 pixels, all in the first of its two colours."""
    picture = Image.new("P", (512, 512), 0)
    picture.putpalette([*first, *second])
    return picture


# In the striped pictures every second column is transparent, so the background is half of
# what a pixel of the thumbnail shows.
@pytest.mark.parametrize(
    "name, picture, profile, expected",
    [
        (
            "a.png",
            Image.new("RGB", (600, 600), (200, 90, 30)),
            red_and_blue_swapped(),
            (30, 90, 200),
        ),
        (
            "a.png",
            _striped(_two_colours((30, 200, 90), (200, 90, 30)), 1),
            red_and_blue_swapped(),
            (60, 145, 115),
        ),
        (
            "a.png",
            _with_transparent(_striped(_two_colours((0, 0, 0), (200, 90, 30)), 1), 0),
            red_and_blue_swapped(),
            (142, 172, 228),
        ),
        (
            "a.png",
            _striped(Image.new("RGBA", (512, 512), (0, 0, 0, 0)), (200, 90, 30, 255)),
            red_and_blue_swapped(),
            (142, 172, 228),
        ),
        (
            "a.png",
            _with_transparent(_striped(Image.new("L", (512, 512), 0), 128), 0),
            linear_grey(),
            (221, 221, 221),
        ),
        (
            "a.png",
            _striped(Image.new("LA", (512, 512), (0, 0)), (128, 255)),
            linear_grey(),
            (221, 221, 221),
        ),
        (
            "a.jpg",
            Image.new("CMYK", (600, 600), (255, 0, 0, 0)),
            cyan_is_middle_grey(),
            (119, 119, 119),
        ),
    ],
    ids=[
        "rgb",
        "palette",
        "palette-with-a-transparent-colour",
        "rgba",
        "grey-with-a-transparent-colour",
        "grey-with-alpha",
        "cmyk",
    ],
)
def test_the_colours_are_converted_on_the_small_picture(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    name: str,
    picture: Image.Image,
    profile: bytes,
    expected: tuple[int, int, int],
) -> None:
    converted: list[tuple[int, int]] = []
    convert = cast("Callable[..., Image.Image | None]", ImageCms.profileToProfile)

    def recorded(im: Image.Image, *args: object, **kwargs: object) -> Image.Image | None:
        converted.append(im.size)
        return convert(im, *args, **kwargs)

    monkeypatch.setattr(ImageCms, "profileToProfile", recorded)

    shown = _shown(tmp_path / name, picture, profile)

    assert converted == [(128, 128)]
    assert _is_near(shown, expected), shown

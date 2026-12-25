"""The files of a cover: where the picture is kept, the thumbnail sizes a client may
ask for, where each is kept beside its picture, and how one is made."""

import struct
from collections.abc import Callable
from io import BytesIO
from pathlib import Path
from threading import BoundedSemaphore, Lock

from PIL import ExifTags, Image, ImageCms

from app.core.disk_full import is_disk_full
from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.services.keyed_locks import KeyedLocks

# The thumbnail sizes a client may ask for: pixels along the longer side.
THUMBNAIL_SIZES = (128, 512)

# What a transparent part of a cover shows in its thumbnail, a JPEG having no alpha.
THUMBNAIL_BACKGROUND = (255, 255, 255)

# A decode can hold a whole original in memory, so few run at once.
_THUMBNAIL_SLOTS = BoundedSemaphore(2)

# What makes a picture upright, by its EXIF orientation; 1 is upright already.
_UPRIGHT_BY_ORIENTATION = {
    2: Image.Transpose.FLIP_LEFT_RIGHT,
    3: Image.Transpose.ROTATE_180,
    4: Image.Transpose.FLIP_TOP_BOTTOM,
    5: Image.Transpose.TRANSPOSE,
    6: Image.Transpose.ROTATE_270,
    7: Image.Transpose.TRANSVERSE,
    8: Image.Transpose.ROTATE_90,
}


def cover_art_path(stored: Path, cover_art_dir: Path) -> Path:
    """Where the cover with the ``stored`` path is kept. Only its name counts: the data
    folder may have moved since it was written, and no other folder is ever touched."""
    return cover_art_dir / stored.name


def thumbnail_path(original: Path, size: int) -> Path:
    """Where the thumbnail of the cover art kept at ``original`` is kept: beside
    it, under its name and the size, always a JPEG."""
    return original.with_name(f"{original.stem}_{size}.jpg")


def thumbnail_bytes(original: Path, size: int) -> bytes:
    with Image.open(original) as opened:
        opened.draft("RGB", (size, size))
        transparent = _has_transparency(opened)
        profile = opened.info.get("icc_profile")
        opened.load()
        upright = _in_eight_bits(_upright(opened))
    small = _resizable(upright, transparent)
    small.thumbnail((size, size), Image.Resampling.LANCZOS)
    picture = _in_srgb(small, profile, "RGBA" if transparent else "RGB")
    if transparent:
        backdrop = Image.new("RGBA", picture.size, (*THUMBNAIL_BACKGROUND, 255))
        picture = Image.alpha_composite(backdrop, picture)
    out = BytesIO()
    picture.convert("RGB").save(out, "JPEG", quality=85)
    return out.getvalue()


def _upright(picture: Image.Image) -> Image.Image:
    """The picture turned as its EXIF says, or as it is where that cannot be read.
    Pillow's own ``exif_transpose`` also writes the EXIF anew, which fails for a picture
    with one broken entry."""
    try:
        orientation = picture.getexif().get(ExifTags.Base.Orientation, 1)
    except (SyntaxError, ValueError, struct.error):
        return picture
    turn = _UPRIGHT_BY_ORIENTATION.get(orientation)
    return picture if turn is None else picture.transpose(turn)


def _in_eight_bits(picture: Image.Image) -> Image.Image:
    """The picture itself, or a 16-bit grey one with its greys scaled to 8 bits, where
    Pillow's own conversion shows every grey above 255 as white."""
    if not picture.mode.startswith("I;16"):
        return picture
    deep = picture.convert("I")
    greys = deep.point([round(grey / 257) for grey in range(65536)], "L")
    clear = picture.info.get("transparency")
    if clear is None:
        return greys
    alpha = deep.point([0 if grey == clear else 255 for grey in range(65536)], "L")
    return Image.merge("LA", (greys, alpha))


def _resizable(picture: Image.Image, transparent: bool) -> Image.Image:
    """The picture in a mode whose pixels can be averaged, a transparent colour or
    palette entry made an alpha channel. A grey or CMYK profile describes only pixels
    of that kind, so these are not made RGB."""
    if picture.mode in ("L", "LA"):
        mode = "LA" if transparent else "L"
    elif picture.mode == "CMYK":
        mode = "CMYK"
    else:
        mode = "RGBA" if transparent else "RGB"
    return picture if picture.mode == mode else picture.convert(mode)


def _in_srgb(picture: Image.Image, profile: bytes | None, mode: str) -> Image.Image:
    """The ``_resizable`` picture in ``mode`` (RGB or RGBA), its colours converted to
    sRGB from the ``profile`` stored with it. Without one that fits its pixels they stay
    as they are."""
    if picture.mode == "LA":
        # A grey profile fits grey pixels only, without their transparency.
        colours = _in_srgb(picture.getchannel("L"), profile, "RGB")
        colours.putalpha(picture.getchannel("A"))
        return colours
    if profile:
        try:
            converted = ImageCms.profileToProfile(
                picture, BytesIO(profile), ImageCms.createProfile("sRGB"), outputMode=mode
            )
            return not_none(converted, "the converted picture")
        except ImageCms.PyCMSError:
            pass
    return picture.convert(mode)


def _has_transparency(image: Image.Image) -> bool:
    return image.mode in ("RGBA", "LA", "PA") or "transparency" in image.info


class ThumbnailMaker:
    """Makes each missing thumbnail once, however many requests ask for it."""

    def __init__(self, files_lock: Lock) -> None:
        # Also held by the removal of a cover, so none is written for one just removed.
        self._files_lock = files_lock
        self._target_locks = KeyedLocks[Path]()

    def get(
        self, original: Path, size: int, *, write: Callable[[Path, bytes], object]
    ) -> Path | None:
        """The thumbnail's path. None when the picture is gone or cannot be
        decoded; ``original`` itself when the disk has no room to keep it.
        Raises ValueError for a size not in ``THUMBNAIL_SIZES``."""
        if size not in THUMBNAIL_SIZES:
            raise ValueError(f"thumbnail size {size} is not offered")
        target = thumbnail_path(original, size)
        if target.is_file():
            return target
        with self._target_locks.lock(target):
            if target.is_file():
                return target
            try:
                with _THUMBNAIL_SLOTS:
                    picture = thumbnail_bytes(original, size)
            except (OSError, ValueError, SyntaxError, Image.DecompressionBombError) as e:
                operator_logger.warning(
                    "No thumbnail of cover art %s could be made (%s)",
                    original.name,
                    type(e).__name__,
                )
                return None
            try:
                with self._files_lock:
                    if not original.is_file():
                        return None
                    if not target.is_file():
                        write(target, picture)
            except OSError as e:
                if not is_disk_full(e):
                    raise
                return original
        return target


def remove_with_thumbnails(original: Path) -> None:
    for size in THUMBNAIL_SIZES:
        thumbnail = thumbnail_path(original, size)
        # Most covers have none, and a removal touches only files that are there.
        if thumbnail.is_file():
            thumbnail.unlink(missing_ok=True)
    original.unlink(missing_ok=True)

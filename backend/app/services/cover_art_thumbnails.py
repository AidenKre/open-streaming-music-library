"""Thumbnails of cover art: the sizes a client may ask for, where each is kept
beside its picture, and how one is made."""

from io import BytesIO
from pathlib import Path

from PIL import Image

# The thumbnail sizes a client may ask for: pixels along the longer side.
THUMBNAIL_SIZES = (128, 512)


def thumbnail_path(original: Path, size: int) -> Path:
    """Where the thumbnail of the cover art kept at ``original`` is kept: beside
    it, under its name and the size, always a JPEG."""
    return original.with_name(f"{original.stem}_{size}.jpg")


def thumbnail_bytes(original: Path, size: int) -> bytes:
    with Image.open(original) as image:
        picture = image.convert("RGB")
    picture.thumbnail((size, size), Image.Resampling.LANCZOS)
    out = BytesIO()
    picture.save(out, "JPEG", quality=85)
    return out.getvalue()


def remove_with_thumbnails(original: Path) -> None:
    for size in THUMBNAIL_SIZES:
        thumbnail_path(original, size).unlink(missing_ok=True)
    original.unlink(missing_ok=True)

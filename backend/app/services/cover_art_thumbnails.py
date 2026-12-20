"""Thumbnails of cover art: the sizes a client may ask for, where each is kept
beside its picture, and how one is made."""

from io import BytesIO
from pathlib import Path

from PIL import Image, ImageOps

# The thumbnail sizes a client may ask for: pixels along the longer side.
THUMBNAIL_SIZES = (128, 512)

# What a transparent part of a cover shows in its thumbnail, a JPEG having no alpha.
THUMBNAIL_BACKGROUND = (255, 255, 255)


def thumbnail_path(original: Path, size: int) -> Path:
    """Where the thumbnail of the cover art kept at ``original`` is kept: beside
    it, under its name and the size, always a JPEG."""
    return original.with_name(f"{original.stem}_{size}.jpg")


def thumbnail_bytes(original: Path, size: int) -> bytes:
    with Image.open(original) as opened:
        opened.draft("RGB", (size, size))
        transparent = _has_transparency(opened)
        upright = ImageOps.exif_transpose(opened)
    picture = upright.convert("RGBA" if transparent else "RGB")
    picture.thumbnail((size, size), Image.Resampling.LANCZOS)
    if transparent:
        backdrop = Image.new("RGBA", picture.size, (*THUMBNAIL_BACKGROUND, 255))
        picture = Image.alpha_composite(backdrop, picture)
    out = BytesIO()
    picture.convert("RGB").save(out, "JPEG", quality=85)
    return out.getvalue()


def _has_transparency(image: Image.Image) -> bool:
    return image.mode in ("RGBA", "LA", "PA") or "transparency" in image.info


def remove_with_thumbnails(original: Path) -> None:
    for size in THUMBNAIL_SIZES:
        thumbnail_path(original, size).unlink(missing_ok=True)
    original.unlink(missing_ok=True)

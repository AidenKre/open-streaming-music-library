"""Small colour profiles whose effect on a pixel can be worked out by hand."""

import struct

from PIL import ImageCms

_D50 = struct.pack(">3i", 0xF6D6, 0x10000, 0xD32D)


def red_and_blue_swapped() -> bytes:
    """An RGB profile: sRGB with the red and the blue primary in each other's place,
    so the stored pixel (r, g, b) is the sRGB colour (b, g, r)."""
    srgb = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
    return srgb.replace(b"rXYZ", b"????", 1).replace(b"bXYZ", b"rXYZ", 1).replace(b"????", b"bXYZ")


def linear_grey() -> bytes:
    """A grey profile without a tone curve: a stored value is the light itself."""
    white = b"XYZ \0\0\0\0" + _D50
    straight_curve = b"curv\0\0\0\0" + struct.pack(">I", 0)
    first = 128 + 4 + 2 * 12
    tags = struct.pack(">I", 2)
    tags += struct.pack(">4s2I", b"wtpt", first, len(white))
    tags += struct.pack(">4s2I", b"kTRC", first + len(white), len(straight_curve))
    header = struct.pack(
        ">I4sI4s4s4s12s4s28s12s48s",
        first + len(white) + len(straight_curve),
        b"",
        0x02400000,
        b"mntr",
        b"GRAY",
        b"XYZ ",
        struct.pack(">6H", 2024, 1, 1, 0, 0, 0),
        b"acsp",
        b"",
        _D50,
        b"",
    )
    return header + tags + white + straight_curve

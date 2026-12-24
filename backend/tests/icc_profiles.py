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
    return _profile(b"mntr", b"GRAY", b"XYZ ", {b"wtpt": white, b"kTRC": straight_curve})


def cyan_is_middle_grey() -> bytes:
    """A CMYK profile of paper that is white without ink, a middle grey (L* 50) under
    full cyan alone, and black under every other full ink."""
    white, middle, black = bytes([255, 128, 128]), bytes([128, 128, 128]), bytes([0, 128, 128])
    # The corners of the ink cube, cyan changing slowest and black ink fastest.
    corners = {0b0000: white, 0b1000: middle}
    unity = struct.pack(">9i", 0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x10000)
    straight = bytes(range(256))
    table = b"mft1\0\0\0\0" + bytes([4, 3, 2, 0]) + unity + straight * 4
    table += b"".join(corners.get(inks, black) for inks in range(16)) + straight * 3
    return _profile(b"prtr", b"CMYK", b"Lab ", {b"A2B0": table})


def _profile(device: bytes, pixels: bytes, connection: bytes, tags: dict[bytes, bytes]) -> bytes:
    """A version 2.4 profile; the length of each tag is a multiple of four bytes."""
    start = 128 + 4 + 12 * len(tags)
    index, data = struct.pack(">I", len(tags)), b""
    for name, tag in tags.items():
        index += struct.pack(">4s2I", name, start + len(data), len(tag))
        data += tag
    header = struct.pack(
        ">I4sI4s4s4s12s4s28s12s48s",
        start + len(data),
        b"",
        0x02400000,
        device,
        pixels,
        connection,
        struct.pack(">6H", 2024, 1, 1, 0, 0, 0),
        b"acsp",
        b"",
        _D50,
        b"",
    )
    return header + index + data

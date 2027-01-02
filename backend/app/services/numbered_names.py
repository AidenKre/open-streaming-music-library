"""The numbered names that tracks with one file name get in a library folder."""

import os
import re

from app.database.core import _fold_path
from app.services.path_sanitize import _MAX_COMPONENT_LEN, cut_to_bytes, utf8_len


def numbered_name(stem: str, n: int, ext: str) -> str:
    """``"<stem> (n)<ext>"``, the stem cut so the whole name fits the
    component byte cap."""
    suffix = f" ({n}){ext}"
    return cut_to_bytes(stem, _MAX_COMPONENT_LEN - utf8_len(suffix)).rstrip(" .") + suffix


def family_number(base: str, name: str) -> int | None:
    """1 when ``name`` is ``base``, n when it is the n-th numbered name of ``base``, None
    otherwise. Names compare in folded form."""
    key = _fold_path(name)
    if key == _fold_path(base):
        return 1
    stem, ext = os.path.splitext(base)
    match = re.fullmatch(r".* \((\d+)\)" + re.escape(_fold_path(ext)), key, re.DOTALL)
    if match is None:
        return None
    n = int(match[1])
    return n if _fold_path(numbered_name(stem, n, ext)) == key else None

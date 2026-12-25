"""What the tracks of a library folder say when a file is imported there: whether a
file name is the wanted one or a numbered name made of it, and the stored audio hash."""

import os
import re

from app.database.core import _fold_path
from app.services.audio_identity import ExactAudioHash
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


def stored_hash(row: dict | None) -> ExactAudioHash | None:
    """The exact hash a track row stores, when it is current."""
    if row is None or row.get("exact_state") != "current" or not row.get("exact_digest"):
        return None
    return ExactAudioHash(
        row["exact_kind"],
        row["exact_digest"],
        row["sample_rate_hz"],
        row["channels"],
        row["bits_per_sample"],
    )

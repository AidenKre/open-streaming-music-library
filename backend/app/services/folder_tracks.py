"""The numbered names that tracks with one file name get in a library folder, the files and
tracks that hold its names, and the audio hash a track row stores."""

import os
import re
from collections.abc import Iterable
from pathlib import Path

from app.database.core import _fold_path
from app.services.audio_identity import ExactAudioHash
from app.services.file_ops import same_file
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


def taken_names(folder: Path, names: Iterable[str], rows: Iterable[dict]) -> dict[str, list[list]]:
    """Folded name -> every [existing path, its track row or None] under it: each file of the
    ``names`` on disk in ``folder``, a track row joining the file it names."""
    taken: dict[str, list[list]] = {}
    for name in names:
        taken.setdefault(_fold_path(name), []).append([folder / name, None])
    for row in rows:
        row_path = Path(row["file_path"])
        entries = taken.setdefault(_fold_path(row_path.name), [])
        on_disk = next((e for e in entries if e[1] is None and same_file(e[0], row_path)), None)
        if on_disk is not None:
            on_disk[1] = row
        else:
            entries.append([row_path, row])
    return taken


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

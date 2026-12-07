"""Byte sizes: one parser for what an operator writes, one formatter for what a
person reads. The formatter equals the app's ``formatBytes`` for every input."""

import re
from fractions import Fraction

from app.core.sqlite_limits import SQLITE_INTEGER_MAX

_UNITS = {"": 1, "K": 1024, "M": 1024**2, "G": 1024**3, "T": 1024**4}
_SIZE = re.compile(r"([0-9]+(?:\.[0-9]+)?)([KMGT]?)", re.ASCII)


class SizeTooLarge(ValueError):
    """A size above what the database can store; refused like any text that is not a size."""


class SizeTooSmall(ValueError):
    """A size that rounds down to less than one byte; the one refusal read as a limit of zero."""


def parse_size(text: str) -> int | None:
    """Plain bytes, or a number with an optional ``.`` fraction and an optional K, M, G
    or T (powers of 1024), at most ``SQLITE_INTEGER_MAX`` bytes; any case, surrounding spaces ignored. ``none`` gives None.
    The result is rounded down to whole bytes and is at least 1; anything else,
    a trailing ``B`` or ``iB`` included, raises ValueError."""
    cleaned = text.strip().upper()
    if cleaned == "NONE":
        return None
    match = _SIZE.fullmatch(cleaned)
    if match is None:
        raise ValueError(f"not a size: {text!r}")
    if len(match.group(1).split(".")[0].lstrip("0")) > len(str(SQLITE_INTEGER_MAX)):
        # Too large for every unit; refused before any arithmetic on the digits.
        raise SizeTooLarge(f"a size must be at most {SQLITE_INTEGER_MAX} bytes: {text!r}")
    nbytes = int(Fraction(match.group(1)) * _UNITS[match.group(2)])
    if nbytes < 1:
        raise SizeTooSmall(f"a size must be at least 1 byte: {text!r}")
    if nbytes > SQLITE_INTEGER_MAX:
        raise SizeTooLarge(f"a size must be at most {SQLITE_INTEGER_MAX} bytes: {text!r}")
    return nbytes


def _rounded(numerator: int, denominator: int, decimals: int) -> str:
    """numerator / denominator with ``decimals`` digits, ties away from zero, as the
    app's ``toStringAsFixed`` writes the exact value of the division."""
    scale = 10**decimals
    magnitude = (abs(numerator) * scale * 2 + denominator) // (denominator * 2)
    sign = "-" if numerator < 0 else ""
    return f"{sign}{magnitude // scale}.{magnitude % scale:0{decimals}d}"


def format_bytes(n: int) -> str:
    """Units of 1024: under 1 KB, the number of bytes; one decimal for KB and MB, two
    from 1 GB."""
    if n < 1024:
        return "1 byte" if n == 1 else f"{n:,} bytes"
    if n < 1024**2:
        return f"{_rounded(n, 1024, 1)} KB"
    if n < 1024**3:
        return f"{_rounded(n, 1024**2, 1)} MB"
    return f"{_rounded(n, 1024**3, 2)} GB"


def over_by(size: int, limit: int) -> str:
    """A sentence naming the excess when ``size`` and ``limit`` would read the same in
    the unit the message shows; empty when the two rounded figures differ."""
    if format_bytes(size) != format_bytes(limit):
        return ""
    excess = size - limit
    shown = format_bytes(excess)
    return f" It is over the limit by {shown}."

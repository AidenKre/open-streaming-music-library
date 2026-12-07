"""Texts of conversion jobs that more than one module stores. No imports, so
start-up recovery can use them without loading the conversion module."""

TRACK_CHANGED_ERROR = (
    "The track changed after the conversion was asked for. The original was kept."
)

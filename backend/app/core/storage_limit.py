"""The kinds of a user's storage limit (``users.storage_limit_kind``). A leaf:
imports nothing from the app. The members equal the schema's list of allowed
kinds (``tests/test_storage_limit_columns.py``); SQL binds ``member.value`` as a
placeholder, never the text."""

from enum import StrEnum


class StorageLimitKind(StrEnum):
    DEFAULT = "default"  # the server's STORAGE_LIMIT_DEFAULT_BYTES applies
    NONE = "none"  # no limit
    BYTES = "bytes"  # the user's own limit, users.storage_limit_bytes


def effective_limit_bytes(
    kind: StorageLimitKind, stored_bytes: int | None, default: int | None
) -> int | None:
    """The limit in bytes that applies, or None for no limit."""
    if kind is StorageLimitKind.DEFAULT:
        return default
    if kind is StorageLimitKind.NONE:
        return None
    return stored_bytes

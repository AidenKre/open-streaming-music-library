"""Named sets of upload item states (``upload_items.state``). A leaf: imports
nothing from the app. Each set is checked against the schema's list of
allowed states (``tests/test_upload_states.py``); SQL binds the members as
placeholders, never as text."""

from collections.abc import Mapping
from enum import StrEnum

# Ended: no transfer, worker or import acts on the item again (the job
# registry's terminal states; the janitor's and retention's "ended").
ENDED_STATES: tuple[str, ...] = ("imported", "duplicate", "expanded", "expired", "cancelled")

# The states in which an upload waits for the person: the janitor expires it
# once it made no progress for the whole expiry time.
EXPIRABLE_STATES: tuple[str, ...] = (
    "allocated",
    "review_ready",
    "duplicate_conflict",
    "failed",
)

# The states in which a removed staged source may be released
# (``Database.release_removed_upload_source``).
SOURCE_RELEASE_STATES: tuple[str, ...] = (*ENDED_STATES, "failed")

# The states in which a staged upload is a possible duplicate of another: the
# validation worker compares a new upload with the owner's items in these
# states, and the duplicate report shows such a match as available. Nothing
# can be imported from an upload that has ended.
STAGED_MATCH_STATES: tuple[str, ...] = ("review_ready", "committing", "duplicate_conflict")

# The states a cancel may leave. A cancelled or expanded ZIP parent also
# cancels its children that are in one of these states
# (Database.cancel_upload_item).
CANCELLABLE = frozenset(
    {"allocated", "receiving", "validating", "review_ready", "duplicate_conflict", "failed"}
)

# States after a complete receipt: the same bytes sent again are only verified.
COMPLETED_STATES = frozenset(
    {
        "validating",
        "review_ready",
        "committing",
        "imported",
        "duplicate",
        "duplicate_conflict",
        "expanded",
    }
)

# Error codes of a failed item that say the file's own content was refused: no
# setting, no retry and no later state of the server can change the answer for
# the same bytes. Only these make the known-files lookup answer "failed before",
# while the item is failed or has expired (expiry keeps the code);
# a code that depends on a setting (the archive ratio and member count), a size,
# a transfer, the storage limit or the disk is not a member. upload_invalid_audio
# is not a member: it is also the answer for a tool fault the server cannot name,
# which a later try can pass.
CONTENT_FAILURE_CODES = frozenset(
    {
        "upload_unsupported_audio",
        "upload_archive_corrupt",
        "upload_archive_encrypted",
        "upload_archive_invalid",
        "upload_archive_nested",
        "upload_archive_unsafe_path",
        "upload_archive_unsafe_member",
        "upload_archive_unsupported",
        "upload_archive_unsupported_compression",
        "upload_archive_duplicate_names",
    }
)

# The tally of an upload batch: ten groups of states. ``expanded`` (a ZIP after
# it was unpacked) is in no group: its files are counted, not the ZIP.
TALLY_GROUPS: dict[str, frozenset[str]] = {
    "imported": frozenset({"imported"}),
    "skipped": frozenset({"duplicate"}),
    "need_review": frozenset({"review_ready", "duplicate_conflict"}),
    "failed": frozenset({"failed"}),
    "waiting_to_check": frozenset({"validating"}),
    "queued": frozenset({"allocated"}),
    "uploading": frozenset({"receiving"}),
    "importing": frozenset({"committing"}),
    "cancelled": frozenset({"cancelled"}),
    "expired": frozenset({"expired"}),
}


def tally(state_counts: Mapping[str, int]) -> dict[str, int]:
    """Every group's count of items, 0 where nothing counts."""
    return {
        key: sum(state_counts.get(state, 0) for state in states)
        for key, states in TALLY_GROUPS.items()
    }


class HoldReason(StrEnum):
    """Why a reviewable upload item is held (``upload_items.hold_reason``).
    The values are the schema's allowed list and the names on the wire."""

    NEEDS_TAGS = "needs_tags"
    CHECK_INCOMPLETE = "check_incomplete"
    IMPORT_FAILED = "import_failed"
    SAME_AUDIO_OTHER_TAGS = "same_audio_other_tags"

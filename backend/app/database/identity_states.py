"""The identity tables' value columns and the states the identity writers share.

A leaf module: the core and the parts import it, and it imports no database module.
"""

# Identity-value columns of the identity tables only. Lifecycle columns
# (generation, match_state, attempts, priority, stat_*, ...) belong to the
# database writers.
IDENTITY_COLUMNS: tuple[str, ...] = (
    "exact_state",
    "exact_kind",
    "exact_digest",
    "sample_rate_hz",
    "channels",
    "bits_per_sample",
    "failure_reason",
    "computed_at",
    "tool_versions",
)


# Fingerprint-layer value columns, disjoint from IDENTITY_COLUMNS. Written by
# identity_to_columns only for a computed FingerprintIdentity.
FINGERPRINT_COLUMNS: tuple[str, ...] = (
    "fp_state",
    "fp_algorithm",
    "fp_backend",
    "fp_duration_s",
    "fp_item_count",
    "fp_data",
)


# Why a track's audio identity went stale (see _mark_audio_identity_stale_in).
STALE_REASONS = frozenset({"tag_write", "conversion", "settle"})


# Layer states that mean "this track can definitively not be compared on that
# layer". A track that settles into one of them keeps no open duplicate pairs of
# that kind. 'failed' is not one of them: it means unknown, and unknown is not
# "no match", so a failed layer keeps its pairs as they are.
EXACT_NOT_COMPARABLE_STATES = frozenset({"unsupported"})


FINGERPRINT_NOT_COMPARABLE_STATES = frozenset({"too_short", "low_information"})

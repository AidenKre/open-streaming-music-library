"""The exact hash a stored row answers with."""

from typing import Any

import pytest

from app.services.audio_identity import ExactAudioHash, stored_hash

DIGEST = "ab" * 32
ROW: dict[str, Any] = {
    "exact_state": "current",
    "exact_kind": "pcm_sha256",
    "exact_digest": DIGEST,
    "sample_rate_hz": 48000,
    "channels": 1,
    "bits_per_sample": 24,
}


@pytest.mark.parametrize(
    "row, expected",
    [
        (ROW, ExactAudioHash("pcm_sha256", DIGEST, 48000, 1, 24)),
        # A digest kept through a tag write is not yet the hash of the file.
        ({**ROW, "exact_state": "pending"}, None),
        ({**ROW, "exact_digest": None}, None),
        (None, None),
    ],
    ids=["current", "kept_digest_of_a_pending_row", "no_digest", "no_row"],
)
def test_only_a_current_digest_is_the_stored_hash(
    row: dict[str, Any] | None, expected: ExactAudioHash | None
) -> None:
    assert stored_hash(row) == expected

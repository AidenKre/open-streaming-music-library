"""The type of a storage refusal decides its answer; an unknown code has none."""

import pytest

from app.services.storage_ledger import InsufficientStorage, StorageLimitExceeded
from app.services.upload_errors import upload_archive_over_limit, upload_storage_refused


def test_an_unknown_storage_refusal_code_raises_instead_of_answering() -> None:
    exc = InsufficientStorage("other", "x", needed=1, available=2)

    with pytest.raises(ValueError, match="unknown storage refusal other"):
        upload_storage_refused(exc)


@pytest.mark.parametrize(
    "exc",
    [
        InsufficientStorage("some_limit", "Your room is full.", needed=13, available=2),
        InsufficientStorage("some_quota", "No room.", needed=14, available=1),
    ],
    ids=["a_limit_like_code", "a_quota_like_code"],
)
def test_an_unknown_code_never_answers_with_the_ledgers_raw_message(
    exc: InsufficientStorage,
) -> None:
    with pytest.raises(ValueError, match=f"unknown storage refusal {exc.code}"):
        upload_storage_refused(exc)


def test_only_the_limits_own_type_answers_as_the_persons_limit() -> None:
    by_text = InsufficientStorage("storage_limit_exceeded", "x", needed=1, available=2)

    with pytest.raises(ValueError, match="unknown storage refusal storage_limit_exceeded"):
        upload_storage_refused(by_text)

    refused = upload_storage_refused(
        StorageLimitExceeded(needed=4, used=9, limit=12, sizes_unknown=1)
    )
    assert refused.to_http().status_code == 413


def test_a_library_already_past_its_limit_has_nothing_left() -> None:
    refusal = StorageLimitExceeded(needed=4, used=3000, limit=1000, sizes_unknown=0)

    assert (refusal.available, refusal.left) == (0, 0)
    message = upload_archive_over_limit(refusal, unpacked_bytes=2000).to_http().detail
    assert "0 bytes left of 1,000 bytes" in str(message)

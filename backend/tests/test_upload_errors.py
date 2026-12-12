"""upload_storage_refused answers only the ledger's three codes."""

import pytest

from app.services.storage_ledger import InsufficientStorage
from app.services.upload_errors import upload_storage_refused


def test_an_unknown_storage_refusal_code_raises_instead_of_answering() -> None:
    exc = InsufficientStorage("other", "x", needed=1, available=2)

    with pytest.raises(ValueError, match="unknown storage refusal other"):
        upload_storage_refused(exc)


@pytest.mark.parametrize(
    "exc",
    [
        InsufficientStorage("some_limit", "Your room is full.", needed=13, available=2, limit=30),
        InsufficientStorage("some_quota", "No room.", needed=14, available=1),
    ],
    ids=["with_limit", "no_limit"],
)
def test_an_unknown_code_never_answers_with_the_ledgers_raw_message(
    exc: InsufficientStorage,
) -> None:
    with pytest.raises(ValueError, match=f"unknown storage refusal {exc.code}"):
        upload_storage_refused(exc)

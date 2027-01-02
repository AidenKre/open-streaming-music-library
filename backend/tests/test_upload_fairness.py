"""The transfers one sign-in may have running at once: the setting reaches the
count the upload route asks."""

from tests.conftest import OpenAppClient


def test_the_receipt_runtime_counts_per_sign_in_with_the_setting(
    open_app_client: OpenAppClient,
) -> None:
    with open_app_client(env={"UPLOAD_MAX_RECEIVES_PER_DEVICE": "2"}) as client:
        slots = client.app.state.upload_receipt.slots

        assert slots.try_acquire("a" * 64) is not None
        assert slots.try_acquire("a" * 64) is not None
        assert slots.try_acquire("a" * 64) is None
        assert slots.try_acquire("b" * 64) is not None

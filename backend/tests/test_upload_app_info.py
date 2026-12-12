"""``/app/info`` carries one optional
``uploads: {version: 1, limits: {...}}`` feature block whose limits are the
effective values the server enforces, never the raw settings."""

from typing import TypedDict

import pytest
from pydantic import ValidationError

from app.core.media_types import AUDIO_EXTENSIONS
from app.models.api_return_models import UploadLimitsInfo
from tests.conftest import AppClient, OpenAppClient
from tests.upload_limit_values import EFFECTIVE_DEFAULTS

# The wire form: sorted, lower case, no leading dot.
AUDIO_EXTENSION_LIST = sorted(extension.lstrip(".").lower() for extension in AUDIO_EXTENSIONS)


class _Uploads(TypedDict):
    version: int
    limits: dict[str, int | None]
    audio_extensions: list[str]


def _uploads(open_app_client: OpenAppClient, **env: object) -> _Uploads:
    with open_app_client(env={k.upper(): str(v) for k, v in env.items()}) as client:
        response = client.get("/app/info")
    assert response.status_code == 200, response.text
    return response.json()["uploads"]


def test_the_block_advertises_the_effective_defaults(open_app_client: OpenAppClient) -> None:
    assert _uploads(open_app_client) == {
        "version": 1,
        "limits": EFFECTIVE_DEFAULTS,
        "audio_extensions": AUDIO_EXTENSION_LIST,
    }


def test_the_block_lists_the_audio_extensions_the_server_imports(
    open_app_client: OpenAppClient,
) -> None:
    uploads = _uploads(open_app_client)

    assert uploads["audio_extensions"] == ["flac", "m4a", "mp3", "wav"]
    assert uploads["audio_extensions"] == AUDIO_EXTENSION_LIST


def test_the_block_has_no_quota_fields(open_app_client: OpenAppClient) -> None:
    uploads = _uploads(open_app_client)

    assert not [key for key in uploads["limits"] if "quota" in key]
    assert not [key for key in uploads if "quota" in key]
    assert uploads["version"] == 1


def test_the_block_advertises_four_transfers_per_device_and_no_per_file_limit_by_default(
    open_app_client: OpenAppClient,
) -> None:
    limits = _uploads(open_app_client)["limits"]

    assert limits["receives_per_device"] == 4
    assert "max_file_bytes" in limits and limits["max_file_bytes"] is None


def test_the_block_advertises_the_per_file_limit_and_the_transfers_per_device_that_are_set(
    open_app_client: OpenAppClient,
) -> None:
    limits = _uploads(
        open_app_client, upload_max_file_bytes=9001, upload_max_receives_per_device=2
    )["limits"]

    assert (limits["max_file_bytes"], limits["receives_per_device"]) == (9001, 2)


def test_the_limits_are_the_six_fields_in_order_and_none_of_the_four_removed(
    open_app_client: OpenAppClient,
) -> None:
    limits = _uploads(open_app_client)["limits"]

    assert list(limits) == [
        "max_files_per_batch",
        "max_file_bytes",
        "max_batch_bytes",
        "max_archive_entries",
        "max_compression_ratio",
        "receives_per_device",
    ]
    assert not {
        "max_expanded_bytes_per_batch",
        "max_expanded_member_bytes",
        "max_audio_items_per_batch",
        "max_archive_members",
    } & set(limits)


def test_the_block_has_neither_the_server_wide_nor_the_per_user_receive_count(
    open_app_client: OpenAppClient,
) -> None:
    limits = _uploads(open_app_client)["limits"]

    assert "receives" not in limits
    assert "receives_per_user" not in limits


def test_the_limits_type_refuses_an_unknown_field() -> None:
    with pytest.raises(ValidationError):
        UploadLimitsInfo(**EFFECTIVE_DEFAULTS, surprise=1)


def test_the_block_advertises_capped_values_not_the_raw_settings(
    open_app_client: OpenAppClient,
) -> None:
    uploads = _uploads(
        open_app_client,
        upload_max_file_bytes=9001,
        upload_max_batch_bytes=8001,
    )

    limits = uploads["limits"]
    assert limits["max_file_bytes"] == 9001
    assert limits["max_batch_bytes"] == 8001


def test_the_block_never_advertises_the_free_space_floor(open_app_client: OpenAppClient) -> None:
    with open_app_client(env={"STORAGE_FREE_SPACE_FLOOR_BYTES": "123457"}) as client:
        response = client.get("/app/info")

    assert "123457" not in response.text
    assert set(response.json()["uploads"]["limits"]) == set(EFFECTIVE_DEFAULTS)


def test_the_block_is_served_without_a_token(app_client: AppClient) -> None:
    app_client.headers.pop("Authorization")

    response = app_client.get("/app/info")

    assert response.status_code == 200
    assert response.json()["uploads"]["version"] == 1

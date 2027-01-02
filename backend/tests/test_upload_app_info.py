"""``/app/info`` carries one optional
``uploads: {version: 1, limits: {...}}`` feature block whose limits are the
effective values the server enforces, never the raw settings."""

from typing import TypedDict

import pytest
from pydantic import ValidationError

from app.models.api_return_models import UploadLimitsInfo
from tests.conftest import AppClient, OpenAppClient
from tests.upload_limit_values import EFFECTIVE_DEFAULTS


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
        # The wire form: sorted, lower case, no leading dot.
        "audio_extensions": ["flac", "m4a", "mp3", "wav"],
    }


def test_the_block_advertises_the_limits_that_are_set(open_app_client: OpenAppClient) -> None:
    limits = _uploads(
        open_app_client,
        upload_max_file_bytes=9001,
        upload_max_batch_bytes=8001,
        upload_max_receives_per_device=2,
    )["limits"]

    assert limits == {
        **EFFECTIVE_DEFAULTS,
        "max_file_bytes": 9001,
        "max_batch_bytes": 8001,
        "receives_per_device": 2,
    }


def test_the_limits_type_refuses_an_unknown_field() -> None:
    with pytest.raises(ValidationError):
        UploadLimitsInfo(**EFFECTIVE_DEFAULTS, surprise=1)


def test_the_block_never_advertises_the_free_space_floor(open_app_client: OpenAppClient) -> None:
    with open_app_client(env={"STORAGE_FREE_SPACE_FLOOR_BYTES": "123457"}) as client:
        response = client.get("/app/info")

    assert response.status_code == 200
    assert "123457" not in response.text


def test_the_block_is_served_without_a_token(app_client: AppClient) -> None:
    app_client.headers.pop("Authorization")

    response = app_client.get("/app/info")

    assert response.status_code == 200
    assert response.json()["uploads"]["version"] == 1

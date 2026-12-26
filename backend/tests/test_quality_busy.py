"""Setting the streaming quality while the database is busy: the server's one busy
answer, for the administrator, whose quality is also the server's, and for another person."""

from typing import NoReturn

import pytest

from app.database.database import Database
from tests.conftest import AppClient
from tests.sqlite_helpers import sqlite_error
from tests.test_database_busy import assert_busy
from tests.upload_test_fixtures import second_user


@pytest.mark.parametrize("administrator", [True, False])
def test_setting_the_quality_on_a_busy_database_answers_database_busy(
    app_client: AppClient, monkeypatch: pytest.MonkeyPatch, administrator: bool
) -> None:
    headers = {} if administrator else second_user(app_client)[1]
    quality = app_client.app.state.encoder_coordinator.default_quality

    def busy(self: Database, *args: object, **kwargs: object) -> NoReturn:
        raise sqlite_error("database is locked")

    with monkeypatch.context() as patched:
        patched.setattr(Database, "set_user_setting", busy)
        assert_busy(app_client.put("/settings/quality", json={"quality": "192"}, headers=headers))

    assert app_client.app.state.encoder_coordinator.default_quality == quality
    assert app_client.get("/settings/quality", headers=headers).json() == {"quality": "original"}

"""``OSML_INSECURE_FAST_PASSWORD_HASHING`` makes the server hash passwords with
cheap, test-only argon2 settings. When it is on, start-up says so once, as a
warning in the operator log (the logger uvicorn shows at its default level);
when it is off, nothing is said about it.

The sentence itself is not pinned, so these tests pin only the level, the
logger, the count and that the line names the setting."""

import logging

import pytest
from fastapi.testclient import TestClient

from tests.conftest import ConfigureApp

OPERATOR = "uvicorn.error"
SETTING = "OSML_INSECURE_FAST_PASSWORD_HASHING"


def _naming_the_setting(caplog: pytest.LogCaptureFixture) -> list[logging.LogRecord]:
    return [r for r in caplog.records if SETTING in r.getMessage()]


def test_the_setting_on_gives_exactly_one_operator_warning(
    configure_app: ConfigureApp, caplog: pytest.LogCaptureFixture
) -> None:
    main = configure_app(env={SETTING: "true"})

    with caplog.at_level(logging.DEBUG), TestClient(main.app):
        pass

    lines = _naming_the_setting(caplog)
    assert [(r.name, r.levelno) for r in lines] == [(OPERATOR, logging.WARNING)]


def test_the_setting_off_gives_no_line(
    configure_app: ConfigureApp, caplog: pytest.LogCaptureFixture
) -> None:
    main = configure_app(env={SETTING: "false"})

    with caplog.at_level(logging.DEBUG), TestClient(main.app):
        pass

    assert _naming_the_setting(caplog) == []

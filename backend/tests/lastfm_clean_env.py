"""``clean_lastfm_env``, autouse in each test module that imports it.

Not listed in the conftest's ``pytest_plugins``: there it would apply to every
test."""

import pytest

from tests.lastfm_routes import clean_env


@pytest.fixture(autouse=True)
def clean_lastfm_env(monkeypatch: pytest.MonkeyPatch) -> None:
    """Every test of a module that imports this starts with no Last.fm variable
    in the process environment."""
    clean_env(monkeypatch)

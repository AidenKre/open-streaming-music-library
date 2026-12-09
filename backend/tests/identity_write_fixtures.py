"""Fixtures of the identity writer tests: an ingest setup and a connection-depth spy."""

import contextlib

import pytest

from app.database.database import Database
from app.services.cover_art_manager import CoverArtContext, CoverArtManager


@pytest.fixture
def env(db, tmp_path):
    manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
    return db, manager, tmp_path


@pytest.fixture
def connection_depth(monkeypatch):
    """The deepest nesting of ``Database._connection`` seen on this thread."""
    real = Database._connection
    state = {"depth": 0, "max": 0}

    @contextlib.contextmanager
    def tracked(self, *args, **kwargs):
        state["depth"] += 1
        state["max"] = max(state["max"], state["depth"])
        try:
            with real(self, *args, **kwargs) as conn:
                yield conn
        finally:
            state["depth"] -= 1

    monkeypatch.setattr(Database, "_connection", tracked)
    return state

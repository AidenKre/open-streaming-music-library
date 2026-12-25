"""Cover art is a shared server resource behind an ownership check on every read:
``GET /cover_art/{id}`` serves only when one of the caller's tracks references
the art, otherwise 404; the response is ``Cache-Control: private``.
"""

import sqlite3
from collections.abc import Callable, Iterator, Mapping, Sequence
from contextlib import contextmanager
from pathlib import Path
from typing import TypedDict, Unpack

import pytest

from app.core.api_errors import database_busy_error
from app.database.database import Database
from app.library import Library
from app.models import Track
from tests.conftest import AppClient
from tests.owned_database import add_test_user
from tests.rows import track_of
from tests.sqlite_helpers import sqlite_error
from tests.upload_recovery_fixtures import png

Art = tuple[AppClient, dict[str, int]]


class _ConnectionOptions(TypedDict, total=False):
    commit: bool
    timeout: float
    immediate: bool


@pytest.fixture(scope="module")
def art_ids() -> dict[str, int]:
    """The seeded art ids by name, filled in once by ``module_app_seed``."""
    return {}


@pytest.fixture(scope="module")
def module_app_seed(art_ids: dict[str, int]) -> Callable[[AppClient], None]:
    """mine: the admin's track; theirs: only sam's; shared: both; loose: none."""

    def seed(client: AppClient) -> None:
        state = client.app.state
        art_dir = state.cover_art_manager.ctx.cover_art_dir
        music = art_dir.parent.parent / "music"
        sam = Library(state.database, add_test_user(state.database, "sam"))
        # Distinct rows inserted directly: solid-colour images would phash-dedupe
        # into one shared row through add_album_art.
        ids: dict[str, int] = {}
        for i, name in enumerate(("mine", "theirs", "shared", "loose")):
            path = art_dir / f"{name}.png"
            path.write_bytes(png(f"#{60 * i:02x}0000"))
            ids[name] = state.database.insert_cover_art(
                sha256=name, phash=f"{i:016x}", phash_prefix=f"{i:02x}", file_path=str(path)
            )

        def track(path: Path, title: str, cover_art_id: int) -> Track:
            return track_of(path, title, has_album_art=True, cover_art_id=cover_art_id)

        assert state.admin_library.add_track(track(music / "admin" / "a.flac", "A", ids["mine"]))
        assert state.admin_library.add_track(track(music / "admin" / "b.flac", "B", ids["shared"]))
        assert sam.add_track(track(music / "sam" / "c.flac", "C", ids["theirs"]))
        assert sam.add_track(track(music / "sam" / "d.flac", "D", ids["shared"]))
        art_ids.update(ids)

    return seed


@pytest.fixture
def art(module_app_client: AppClient, art_ids: dict[str, int]) -> Art:
    return module_app_client, art_ids


@pytest.mark.parametrize("name", ["mine", "shared"])
def test_art_the_caller_references_is_served_privately(art: Art, name: str) -> None:
    client, ids = art

    r = client.get(f"/cover_art/{ids[name]}")

    assert r.status_code == 200
    assert r.headers["cache-control"] == "private, max-age=31536000, immutable"
    path = client.app.state.cover_art_manager.get_album_art(ids[name])
    assert r.content == path.read_bytes()


@pytest.mark.parametrize("name", ["theirs", "loose"])
def test_art_no_track_of_the_caller_references_is_404(art: Art, name: str) -> None:
    client, ids = art

    assert client.get(f"/cover_art/{ids[name]}").status_code == 404


def test_an_unknown_id_is_404(art: Art) -> None:
    client, _ = art

    assert client.get("/cover_art/999999").status_code == 404


def test_owns_cover_art_is_per_owner(art: Art) -> None:
    client, ids = art
    admin = client.app.state.admin_library

    assert admin.owns_cover_art(ids["mine"]) is True
    assert admin.owns_cover_art(ids["shared"]) is True
    assert admin.owns_cover_art(ids["theirs"]) is False
    assert admin.owns_cover_art(ids["loose"]) is False


BUSY = {"detail": database_busy_error().detail}


# A busy database is the retryable 503 ``database_busy``, never a 404 the app
# would take as "no art".


class _BusyOn:
    """A connection whose statements containing ``fragment`` find the database
    locked (SQLite's own error); everything else runs normally."""

    def __init__(self, conn: sqlite3.Connection, fragment: str) -> None:
        self._conn = conn
        self._fragment = fragment

    def execute(
        self, sql: str, parameters: Sequence[object] | Mapping[str, object] = (), /
    ) -> sqlite3.Cursor:
        if self._fragment in sql:
            raise sqlite_error("database is locked")
        return self._conn.execute(sql, parameters)

    def __getattr__(self, name: str) -> object:
        return getattr(self._conn, name)


def _busy_on(monkeypatch: pytest.MonkeyPatch, database: Database, fragment: str) -> None:
    real = type(database)._connection

    @contextmanager
    def connection(self: Database, **kwargs: Unpack[_ConnectionOptions]) -> Iterator[_BusyOn]:
        with real(self, **kwargs) as conn:
            yield _BusyOn(conn, fragment)

    monkeypatch.setattr(type(database), "_connection", connection)


@pytest.mark.parametrize(
    "fragment",
    [
        "FROM cover_arts WHERE id",  # the art row lookup
        "tm.cover_art_id = ? AND t.owner_id",  # the ownership check
    ],
)
def test_a_busy_database_answers_503_not_404(
    art: Art, monkeypatch: pytest.MonkeyPatch, fragment: str
) -> None:
    client, ids = art
    _busy_on(monkeypatch, client.app.state.database, fragment)

    r = client.get(f"/cover_art/{ids['mine']}")

    assert r.status_code == 503, r.text
    assert r.json() == BUSY


@pytest.mark.parametrize("name", ["mine", "theirs", "loose", "unknown"])
def test_a_busy_database_answers_every_id_alike(
    art: Art, monkeypatch: pytest.MonkeyPatch, name: str
) -> None:
    """Busy for every cover-art statement: an own, foreign, unreferenced or
    unknown id all get the same 503, so busy reveals nothing about ownership."""
    client, ids = art
    cover_art_id = ids.get(name, 999999)
    _busy_on(monkeypatch, client.app.state.database, "cover_art")

    r = client.get(f"/cover_art/{cover_art_id}")

    assert (r.status_code, r.json()) == (503, BUSY)


@pytest.mark.parametrize("name", ["theirs", "loose"])
def test_a_busy_art_lookup_leaves_a_foreign_ids_answer_unchanged(
    art: Art, monkeypatch: pytest.MonkeyPatch, name: str
) -> None:
    client, ids = art
    before = client.get(f"/cover_art/{ids[name]}")
    _busy_on(monkeypatch, client.app.state.database, "FROM cover_arts WHERE id")

    r = client.get(f"/cover_art/{ids[name]}")

    assert (
        (r.status_code, r.json())
        == (before.status_code, before.json())
        == (404, {"detail": "Cover art not found"})
    )

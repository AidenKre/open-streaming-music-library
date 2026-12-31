"""The count of breaking API changes: the app and the server hold the same one, and
no change breaks the API without raising it."""

import re
from pathlib import Path

import pytest

from app.version import BREAKING_CHANGE_COUNT
from tests import api_facts
from tests.api_facts import api_of, breaks, facts_of, read_saved, write_saved
from tests.conftest import ConfigureApp, OpenAppClient

APP_COPY = Path(__file__).parents[2] / "frontend/lib/models/breaking_change_count.dart"


def test_the_app_holds_the_same_count() -> None:
    found = re.search(r"^const breakingChangeCount = (\d+);$", APP_COPY.read_text("utf-8"), re.M)
    assert found is not None
    assert int(found[1]) == BREAKING_CHANGE_COUNT


def test_the_api_breaks_nothing_without_raising_the_count(configure_app: ConfigureApp) -> None:
    saved_count, before = read_saved()
    assert saved_count == BREAKING_CHANGE_COUNT, (
        "the count was raised: write the saved copy again (see tests/api_facts.py)"
    )
    broken = breaks(before, facts_of(api_of(configure_app().app)))
    assert broken == [], (
        "this breaks apps in use: raise BREAKING_CHANGE_COUNT and the app's copy, "
        "or keep what was there"
    )


NO_BODY = {
    "POST /auth/logout",
    "PUT /tracks/uploads/items/{item_uuid}/content",
}


def test_the_bodies_an_app_sends_are_part_of_the_facts(configure_app: ConfigureApp) -> None:
    facts = facts_of(api_of(configure_app().app))
    routes = {f.removesuffix(" | has") for f in facts if f.endswith(" | has") and f.count(" ") == 3}
    may_send = {r for r in routes if r.split(" ")[0] in ("POST", "PUT", "PATCH")}
    assert may_send - {f.split(" body")[0] for f in facts if " body" in f} == NO_BODY
    assert "POST /tracks/uploads body.batch_uuid | demands sending" in facts


def test_app_info_states_the_count_beside_the_instance_id(open_app_client: OpenAppClient) -> None:
    with open_app_client() as client:
        info = client.get("/app/info").json()
    assert set(info["server"]) == {"instance_id", "breaking_change_count"}
    assert info["server"]["breaking_change_count"] == BREAKING_CHANGE_COUNT
    assert set(info) == {
        "entities",
        "conversion",
        "server",
        "history",
        "auth",
        "uploads",
        "library_tools",
        "integrations",
    }


def _api(answer: dict, sent: dict | None = None, path: str = "/songs") -> dict:
    operation: dict = {"responses": {"200": {"content": {"application/json": {"schema": answer}}}}}
    if sent is not None:
        operation["requestBody"] = {"content": {"application/json": {"schema": sent}}}
    return {"paths": {path: {"post": operation}}}


def _object(required: tuple[str, ...] = (), **fields: object) -> dict:
    return {"type": "object", "properties": fields, "required": list(required)}


TEXT = {"type": "string"}
NUMBER = {"type": "integer"}
NEW_PART = _object(("kind",), kind=TEXT)
TEXT_OR_NONE = {"anyOf": [TEXT, {"type": "null"}]}
OLD = _api(_object(title=TEXT), _object(("name",), name=TEXT))


@pytest.mark.parametrize(
    ("new", "broken"),
    [
        (_api(_object(title=TEXT, year=NUMBER), _object(("name",), name=TEXT, note=TEXT)), []),
        (_api(_object(title=TEXT), _object(name=TEXT_OR_NONE)), []),
        (
            _api(_object(name=TEXT), _object(("name",), name=TEXT)),
            ["gone: POST /songs answer.title | has"],
        ),
        (
            _api(_object(title=TEXT_OR_NONE), _object(("name",), name=TEXT)),
            ["new: POST /songs answer.title | demands reads null"],
        ),
        (
            _api(_object(title=TEXT), _object(("name", "note"), name=TEXT, note=TEXT)),
            ["new: POST /songs body.note | demands sending"],
        ),
        (
            _api(_object(title=TEXT), _object(("name",), name=NUMBER)),
            ["gone: POST /songs body.name | has accepts string"],
        ),
        (_api(_object(title=TEXT), _object(("name",), name={})), []),
        (_api(_object(title=TEXT), _object(("name",), name=TEXT, note=NEW_PART)), []),
    ],
    ids=[
        "additions",
        "asks for less",
        "renamed",
        "may be empty",
        "asks for more",
        "other type",
        "any type",
        "a new optional part",
    ],
)
def test_what_counts_as_a_breaking_change(new: dict, broken: list[str]) -> None:
    assert breaks(facts_of(OLD), facts_of(new)) == broken


def test_a_removed_path_breaks_and_a_new_one_does_not() -> None:
    old, moved = facts_of(OLD), facts_of(_api(_object(title=TEXT), path="/tracks"))
    assert "gone: POST /songs | has" in breaks(old, moved)
    assert breaks(old, old | moved) == []


def test_a_value_no_longer_accepted_breaks_and_so_does_a_field_no_longer_always_given() -> None:
    old = _api(_object(("title",), title=TEXT), _object(kind=TEXT | {"enum": ["a", "b"]}))
    new = _api(_object(title=TEXT), _object(kind=TEXT | {"enum": ["a", "c"]}))
    assert breaks(facts_of(old), facts_of(new)) == [
        "gone: POST /songs answer.title | has always",
        "gone: POST /songs body.kind | has accepts the value b",
    ]


def test_a_schema_that_holds_itself_ends() -> None:
    node = _object(child={"$ref": "#/components/schemas/Node"})
    api = _api({"$ref": "#/components/schemas/Node"}) | {"components": {"schemas": {"Node": node}}}
    assert "POST /songs answer.child | has" in facts_of(api)


def test_the_saved_copy_is_not_written_over_a_break(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(api_facts, "SAVED", tmp_path / "facts.txt")
    old, new = facts_of(OLD), facts_of(_api(_object(name=TEXT)))
    write_saved(1, old)
    with pytest.raises(SystemExit, match=r"answer\.title"):
        write_saved(1, new)
    assert read_saved() == (1, old)
    write_saved(2, new)
    assert read_saved() == (2, new)

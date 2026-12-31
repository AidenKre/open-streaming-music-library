"""What an app can rely on in the server's API, as lines of text.

``has`` lines may not vanish (a path, a field, a type a request accepts).
``demands`` lines may not appear on something that was there before (a field a
request must send, a type an answer may give).
Not seen: answers a route builds without a response model, new values in a text
field, and a field that only changes its meaning.

Write the saved copy (``api_facts.txt``) again with each release, and after
raising ``BREAKING_CHANGE_COUNT``::

    uv run python -m tests.api_facts
"""

import inspect
from pathlib import Path

from fastapi import FastAPI
from fastapi.params import Depends
from fastapi.routing import APIRoute
from pydantic import BaseModel

SAVED = Path(__file__).with_name("api_facts.txt")
_ANY = ("array", "boolean", "integer", "null", "number", "object", "string")
_METHODS = ("get", "put", "post", "patch", "delete")


class _Reader:
    def __init__(self, api: dict) -> None:
        self._components = api.get("components", {})
        self.facts: set[str] = set()

    def _resolve(self, node: dict) -> tuple[dict, str | None]:
        ref = node.get("$ref")
        if ref is None:
            return node, None
        _, _, kind, name = ref.split("/")
        return self._components[kind][name], name

    def value(self, where: str, node: dict, *, sent: bool, inside: tuple[str, ...] = ()) -> None:
        """``sent``: the app sends this value; otherwise it receives it."""
        schema, name = self._resolve(node)
        if name is not None:
            if name in inside:
                return
            inside = (*inside, name)
        for part in ("anyOf", "oneOf", "allOf"):
            for choice in schema.get(part, []):
                self.value(where, choice, sent=sent, inside=inside)
        kind = schema.get("type")
        kinds = ("integer", "number") if kind == "number" else (kind,)
        if kind is None:
            kinds = () if {"anyOf", "oneOf", "allOf"} & schema.keys() else _ANY
        for each in kinds:
            self.facts.add(f"{where} | {'has accepts' if sent else 'demands reads'} {each}")
        for value in schema.get("enum", []) if sent else []:
            self.facts.add(f"{where} | has accepts the value {value}")
        required = schema.get("required", [])
        for field, child in schema.get("properties", {}).items():
            self.facts.add(f"{where}.{field} | has")
            if field in required:
                word = "demands sending" if sent else "has always"
                self.facts.add(f"{where}.{field} | {word}")
            self.value(f"{where}.{field}", child, sent=sent, inside=inside)
        if isinstance(schema.get("items"), dict):
            self.value(f"{where}[]", schema["items"], sent=sent, inside=inside)
        if isinstance(schema.get("additionalProperties"), dict):
            self.value(f"{where}{{}}", schema["additionalProperties"], sent=sent, inside=inside)

    def operation(self, where: str, operation: dict) -> None:
        self.facts.add(f"{where} | has")
        for given in operation.get("parameters", []):
            parameter, _ = self._resolve(given)
            spot = f"{where} {parameter['in']}.{parameter['name']}"
            self.facts.add(f"{spot} | has")
            if parameter.get("required"):
                self.facts.add(f"{spot} | demands sending")
            self.value(spot, parameter.get("schema", {}), sent=True)
        for media in operation.get("requestBody", {}).get("content", {}).values():
            self.value(f"{where} body", media.get("schema", {}), sent=True)
        for status, answer in operation.get("responses", {}).items():
            if status.startswith("2"):
                for media in self._resolve(answer)[0].get("content", {}).values():
                    self.value(f"{where} answer", media.get("schema", {}), sent=False)


def _body_model(route: APIRoute) -> type[BaseModel] | None:
    """The model of a body that a dependency reads and OpenAPI therefore lacks."""
    for given in inspect.signature(route.endpoint, eval_str=True).parameters.values():
        kind = given.annotation
        read = isinstance(given.default, Depends) and inspect.isclass(kind)
        if read and issubclass(kind, BaseModel):
            return kind
    return None


def api_of(app: FastAPI) -> dict:
    """The app's OpenAPI document, with the bodies that dependencies read."""
    api = app.openapi()
    bodies = api["components"].setdefault("bodies", {})
    for route in (r for r in app.routes if isinstance(r, APIRoute)):
        model = _body_model(route)
        if model is None or "GET" in route.methods:
            continue
        schema = model.model_json_schema(ref_template="#/components/bodies/{model}")
        bodies.update(schema.pop("$defs", {}))
        for method in route.methods:
            api["paths"][route.path_format][method.lower()]["requestBody"] = {
                "content": {"application/json": {"schema": schema}}
            }
    return api


def facts_of(api: dict) -> set[str]:
    reader = _Reader(api)
    for path, item in api["paths"].items():
        for method in _METHODS:
            if method in item:
                reader.operation(f"{method.upper()} {path}", item[method])
    return reader.facts


def breaks(before: set[str], now: set[str]) -> list[str]:
    """Each line of a change that an app built against ``before`` cannot take."""
    gone = {f for f in before - now if " | has" in f}
    known = {f.split(" | ")[0] for f in before}

    def was_there(fact: str) -> bool:
        spot = fact.split(" | ")[0]
        if spot in known or not fact.endswith("demands sending"):
            return spot in known
        # A new required part breaks when what holds it was there before.
        method, path, part = spot.split(" ", 2)
        holder = part.rpartition(".")[0]
        inside_new_part = "." in holder and f"{method} {path} {holder}" not in known
        return f"{method} {path}" in known and not inside_new_part

    new_demands = {f for f in now - before if " | demands" in f and was_there(f)}
    return sorted([f"gone: {f}" for f in gone] + [f"new: {f}" for f in new_demands])


def read_saved() -> tuple[int, set[str]]:
    count, *facts = SAVED.read_text(encoding="utf-8").splitlines()
    return int(count.removeprefix("breaking_change_count ")), set(facts)


def write_saved(count: int, now: set[str]) -> None:
    """Refuses to hide a breaking change behind a new copy."""
    if SAVED.exists():
        saved_count, before = read_saved()
        if count == saved_count and (broken := breaks(before, now)):
            raise SystemExit("Raise BREAKING_CHANGE_COUNT first:\n" + "\n".join(broken))
    SAVED.write_text(
        "\n".join([f"breaking_change_count {count}", *sorted(now)]) + "\n", encoding="utf-8"
    )


if __name__ == "__main__":
    from app.main import app
    from app.version import BREAKING_CHANGE_COUNT

    write_saved(BREAKING_CHANGE_COUNT, facts_of(api_of(app)))

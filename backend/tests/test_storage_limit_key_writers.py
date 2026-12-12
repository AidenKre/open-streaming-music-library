"""No route and no service sets a storage limit: only the operator's tool does. The
streaming quality stays the only ``user_settings`` key a route or a service writes.
A source test: it reads every ``.py`` file under ``app/routers/`` and ``app/services/``."""

import ast
from pathlib import Path

from tests.app_source import as_tree, clear_source_cache, source_and_tree

APP = Path(__file__).resolve().parents[1] / "app"
QUALITY_KEY = "default_streaming_quality"


def _called_name(call: ast.Call) -> str | None:
    func = call.func
    if isinstance(func, ast.Attribute):
        return func.attr
    if isinstance(func, ast.Name):
        return func.id
    return None


def _offences(source: "str | ast.Module", where: str) -> list[str]:
    found = []
    for node in ast.walk(as_tree(source)):
        if not isinstance(node, ast.Call):
            continue
        name = _called_name(node)
        if name == "set_storage_limit":
            found.append(f"{where}:{node.lineno} calls set_storage_limit")
        elif name == "set_user_setting":
            key = node.args[0] if node.args else None
            if not (isinstance(key, ast.Constant) and key.value == QUALITY_KEY):
                found.append(f"{where}:{node.lineno} writes a user setting other than the quality")
    return found


def _sources() -> list[Path]:
    files = sorted((APP / "routers").rglob("*.py")) + sorted((APP / "services").rglob("*.py"))
    assert files, "no route or service file found"
    return files


def test_no_route_or_service_sets_a_limit_or_writes_another_user_setting() -> None:
    offences = []
    for path in _sources():
        offences += _offences(source_and_tree(path)[1], str(path.relative_to(APP)))
    assert offences == []


def test_the_check_refuses_a_call_of_set_storage_limit() -> None:
    source = "def route(library):\n    library.set_storage_limit(kind, 5, owner_id=1)\n"
    assert _offences(source, "x.py") == ["x.py:2 calls set_storage_limit"]


def test_the_check_refuses_a_user_setting_with_another_key() -> None:
    source = (
        "def route(library, key):\n"
        "    library.set_user_setting('storage_limit_bytes', '5')\n"
        "    library.set_user_setting(key, '5')\n"
        "    library.set_user_setting('default_streaming_quality', 'high')\n"
    )
    assert _offences(source, "x.py") == [
        "x.py:2 writes a user setting other than the quality",
        "x.py:3 writes a user setting other than the quality",
    ]


def test_a_limit_written_by_a_planted_route_is_seen_from_its_tree(tmp_path: Path) -> None:
    route = tmp_path / "route.py"
    clear_source_cache(route)
    source = "def route(library):\n    library.set_storage_limit(kind, 5, owner_id=1)\n"
    route.write_text(source, encoding="utf-8")

    offences = _offences(source_and_tree(route)[1], "routers/route.py")

    assert (
        offences
        == _offences(source, "routers/route.py")
        == ["routers/route.py:2 calls set_storage_limit"]
    )
    clear_source_cache(route)

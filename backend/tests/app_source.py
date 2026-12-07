"""The source of the app's modules and their parsed trees, read once per test
process: the source guards read every file under ``backend/app``. A tree here is
shared: a guard only walks it and never changes it. A test that changes a source
file on purpose calls ``clear_source_cache()`` before it reads the file again."""

import ast
from pathlib import Path

_CACHE: dict[Path, tuple[str, ast.Module]] = {}


def source_and_tree(path: Path) -> tuple[str, ast.Module]:
    """The exact UTF-8 text of ``path`` and its parsed module, by resolved path."""
    resolved = Path(path).resolve()
    if resolved not in _CACHE:
        source = resolved.read_text(encoding="utf-8")
        _CACHE[resolved] = (source, ast.parse(source))
    return _CACHE[resolved]


def clear_source_cache(path: Path | None = None) -> None:
    """Forget every file, or only ``path`` (a test that planted that one file)."""
    if path is None:
        _CACHE.clear()
    else:
        _CACHE.pop(Path(path).resolve(), None)


def as_tree(source_or_tree: "str | ast.Module") -> ast.Module:
    """A parsed module for a guard that takes planted text or an app tree."""
    if isinstance(source_or_tree, ast.Module):
        return source_or_tree
    return ast.parse(source_or_tree)

"""Return types for `annotate_tests.py`: pyright's inferred types, made writable."""

from __future__ import annotations

import ast
import json
import re
import subprocess
import sys
from collections.abc import Iterable, Iterator
from pathlib import Path
from typing import Union

from tools.codemods.annotation_types import KNOWN

BATCH = 25
FunctionNode = Union[ast.FunctionDef, ast.AsyncFunctionDef]
TYPES = {"bool", "int", "float", "complex", "str", "bytes", "None"}
UNION_ORDER = ("bool", "int", "float", "complex", "str", "bytes")
REVEALED = re.compile(r'Type of "[^"]*" is "(.*)"$', re.S)


def own_nodes(node: ast.AST) -> Iterator[ast.AST]:
    """The nodes of a function's own body, without nested functions and classes."""
    pending = list(ast.iter_child_nodes(node))
    while pending:
        child = pending.pop()
        yield child
        if not isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda, ast.ClassDef)):
            pending.extend(ast.iter_child_nodes(child))


def is_generator(node: FunctionNode) -> bool:
    return any(isinstance(n, (ast.Yield, ast.YieldFrom)) for n in own_nodes(node))


def wrapper(node: ast.expr) -> str:
    if isinstance(node, ast.Name):
        return node.id
    return node.attr if isinstance(node, ast.Attribute) else ""


def functions(tree: ast.Module) -> Iterator[FunctionNode]:
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            yield node


def literal_type(node: ast.expr) -> str | None:
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, (ast.USub, ast.UAdd)):
        node = node.operand
        if not (isinstance(node, ast.Constant) and type(node.value) in (int, float)):
            return None
    if isinstance(node, ast.JoinedStr):
        return "str"
    if isinstance(node, ast.Constant):
        name = "None" if node.value is None else type(node.value).__name__
        return name if name in TYPES else None
    return None


def union(names: Iterable[str]) -> str:
    """`names` joined as a union in a fixed order, `None` last."""
    distinct = set(names)
    ordered = [n for n in UNION_ORDER if n in distinct]
    ordered += sorted(distinct - set(UNION_ORDER) - {"None"})
    if "None" in distinct:
        ordered.append("None")
    return " | ".join(ordered)


def _split_return(signature: str) -> str | None:
    """The return type in pyright's printed `(params) -> R`."""
    if not signature.startswith("("):
        return None
    depth = 0
    for i, char in enumerate(signature):
        if char in "([":
            depth += 1
        elif char in ")]":
            depth -= 1
            if depth == 0:
                rest = signature[i + 1 :]
                return rest[4:] if rest.startswith(" -> ") else None
    return None


def _strip_parens(text: str) -> str:
    while text.startswith("(") and text.endswith(")"):
        depth = 0
        for i, char in enumerate(text):
            depth += char == "("
            depth -= char == ")"
            if depth == 0 and i < len(text) - 1:
                return text
        text = text[1:-1]
    return text


class _Widen(ast.NodeTransformer):
    """`Literal[...]` to the types of its values; rejects what is not a plain type."""

    def __init__(self) -> None:
        self.problem: str | None = None

    def visit_Subscript(self, node: ast.Subscript) -> ast.expr:
        if wrapper(node.value) != "Literal":
            self.generic_visit(node)
            return node
        values = node.slice.elts if isinstance(node.slice, ast.Tuple) else [node.slice]
        kinds: list[str] = []
        for value in values:
            if isinstance(value, ast.Attribute) and isinstance(value.value, ast.Name):
                kinds.append(value.value.id)
                continue
            kind = literal_type(value)
            if kind is None:
                self.problem = "a literal that is not a plain value"
                return node
            kinds.append(kind)
        return ast.parse(union(kinds), mode="eval").body

    def visit_Name(self, node: ast.Name) -> ast.expr:
        if node.id == "Unknown":
            self.problem = "pyright cannot tell"
        if node.id == "LiteralString":
            return ast.Name("str", ast.Load())
        return node

    def generic_visit(self, node: ast.AST) -> ast.AST:
        if isinstance(node, (ast.Call, ast.Starred, ast.Lambda, ast.Compare, ast.Dict)):
            self.problem = "not a plain type"
            return node
        return super().generic_visit(node)


def inferred(text: str, function: FunctionNode) -> ast.expr | str:
    """The annotation for pyright's inferred return type `text`, or why there is none."""
    text = _strip_parens(re.sub(r"Self@\w+", "Self", text))
    try:
        value = ast.parse(text, mode="eval").body
    except SyntaxError:
        return "a callable or another type that cannot be written"
    if isinstance(function, ast.AsyncFunctionDef) and not is_generator(function):
        if isinstance(value, ast.Subscript) and wrapper(value.value) in (
            "CoroutineType",
            "Coroutine",
        ):
            parts = value.slice.elts if isinstance(value.slice, ast.Tuple) else []
            if len(parts) != 3:
                return "an unexpected coroutine type"
            value = parts[2]
    elif is_generator(function):
        parts = []
        if isinstance(value, ast.Subscript) and isinstance(value.slice, ast.Tuple):
            parts = value.slice.elts
        kind = wrapper(value.value) if isinstance(value, ast.Subscript) else ""
        unused = [ast.unparse(p) for p in parts[1:]]
        if kind == "Generator" and len(parts) == 3 and set(unused) <= {"Any", "None"}:
            if unused[1] != "None":
                return "a generator that returns a value"
            value = ast.parse(f"Iterator[{ast.unparse(parts[0])}]", mode="eval").body
        elif kind == "AsyncGenerator" and len(parts) == 2 and unused[0] in ("Any", "None"):
            value = ast.parse(f"AsyncIterator[{ast.unparse(parts[0])}]", mode="eval").body
        else:
            return "a generator that takes sent values"
    widen = _Widen()
    value = widen.visit(value)
    if widen.problem:
        return widen.problem
    if any(isinstance(v, ast.Name) and v.id == "Any" for v in _members(value)):
        return "`Any`"
    return _qualified(value)


def _members(value: ast.expr) -> list[ast.expr]:
    """The members of a union (`value` itself if it is not one)."""
    if isinstance(value, ast.BinOp) and isinstance(value.op, ast.BitOr):
        return _members(value.left) + _members(value.right)
    return [value]


def _qualified(value: ast.expr) -> ast.expr:
    """Names `annotation_types.KNOWN` spells with their module, so spelled."""

    class Spell(ast.NodeTransformer):
        def visit_Name(self, node: ast.Name) -> ast.expr:
            spelling = KNOWN.get(node.id)
            if spelling is None or spelling == node.id:
                return node
            return ast.parse(spelling, mode="eval").body

    return Spell().visit(value)


def reveal_copy(text: str) -> tuple[str, dict[int, int]]:
    """`text` with decorators blanked and a `reveal_type` after each function without
    a return annotation; maps the copy's zero-based line of each to the `def` line."""
    tree = ast.parse(text)
    blank: set[int] = set()
    after: dict[int, list[tuple[int, str, int]]] = {}
    for function in functions(tree):
        for decorator in function.decorator_list:
            blank.update(range(decorator.lineno - 1, decorator.end_lineno or decorator.lineno))
        if function.returns is None:
            end = function.end_lineno or function.lineno
            after.setdefault(end, []).append((function.col_offset, function.name, function.lineno))
    out: list[str] = []
    marks: dict[int, int] = {}
    for number, line in enumerate(text.split("\n"), start=1):
        out.append("" if number - 1 in blank else line)
        for col, name, lineno in sorted(after.get(number, [])):
            marks[len(out)] = lineno
            out.append(" " * col + f"reveal_type({name})")
    return "\n".join(out), marks


def read_reveals(output: str, marks: dict[str, dict[int, int]]) -> dict[str, dict[int, str]]:
    """Per copy (as pyright names it), the return type of each function by its `def`
    line, from pyright's `--outputjson`."""
    found: dict[str, dict[int, str]] = {}
    for item in json.loads(output).get("generalDiagnostics", []):
        if item.get("severity") != "information":
            continue
        match = REVEALED.match(item.get("message", ""))
        name = str(Path(item["file"]).resolve())
        line = item["range"]["start"]["line"]
        if match is None or line not in marks.get(name, {}):
            continue
        returned = _split_return(match.group(1))
        if returned is not None:
            found.setdefault(name, {})[marks[name][line]] = returned
    return found


def run_pyright(paths: list[Path], root: Path) -> dict[str, dict[int, str]]:
    """Pyright's inferred return types for the files, by resolved path."""
    found: dict[str, dict[int, str]] = {}
    for at in range(0, len(paths), BATCH):
        copies: dict[str, str] = {}
        marks: dict[str, dict[int, int]] = {}
        try:
            for path in paths[at : at + BATCH]:
                copy = path.with_name(f"_reveal_{path.name}")
                text, marks_of = reveal_copy(path.read_text())
                copy.write_text(text)
                copies[str(copy.resolve())] = str(path.resolve())
                marks[str(copy.resolve())] = marks_of
            process = subprocess.run(
                [sys.executable, "-m", "pyright", "-p", "pyproject.toml", "--outputjson", *copies],
                cwd=root,
                capture_output=True,
                text=True,
                check=False,
            )
        finally:
            for copy in copies:
                Path(copy).unlink()
        for name, types in read_reveals(process.stdout, marks).items():
            found[copies[name]] = types
    return found

"""Drop imports of fixtures that pytest already finds through `pytest_plugins`.

Usage: drop_fixture_imports.py [--conftest PATH] [--check] FILE ...

A test module that imports a fixture from a module listed in the conftest's
`pytest_plugins` does not need the import: the plugin makes the fixture visible to
every test. The import only shadows the parameter of the same name (ruff's F811).

A name is dropped from a module-level `from <plugin> import ...` when all of these
hold: the plugin defines it as a fixture under its own name (no `name=`), it is
imported without `as`, some function takes it as a parameter, every other read or
binding of the name is inside a function that takes it or binds it as a local, and
no other file imports it from this one. A `# noqa: F401` comment on the statement goes too
unless a name that stays still needs it. Every other name is left as it was.

With --check nothing is written and the exit code is 1 if a file would change.
"""

from __future__ import annotations

import argparse
import ast
import re
import sys
from collections import Counter
from collections.abc import Iterable, Iterator
from pathlib import Path
from typing import NamedTuple, Union

DEFAULT_CONFTEST = Path("backend/tests/conftest.py")
NOQA_F401 = re.compile(r"#\s*noqa:\s*F401\b(?!\s*,)")
ALIAS_LINE = re.compile(r"^\s*(\w+)(?:\s+as\s+(\w+))?\s*,?\s*(#.*)?$")
Function = Union[ast.FunctionDef, ast.AsyncFunctionDef]


class Edit(NamedTuple):
    removed: list[str]
    notes: list[str]
    text: str


def plugin_modules(conftest: Path) -> list[str]:
    for node in ast.parse(conftest.read_text()).body:
        if (
            isinstance(node, ast.Assign)
            and any(isinstance(t, ast.Name) and t.id == "pytest_plugins" for t in node.targets)
            and isinstance(node.value, (ast.List, ast.Tuple))
        ):
            return [
                e.value
                for e in node.value.elts
                if isinstance(e, ast.Constant) and isinstance(e.value, str)
            ]
    return []


def _fixture_decorator(node: ast.expr) -> ast.expr | None:
    target = node.func if isinstance(node, ast.Call) else node
    if (isinstance(target, ast.Attribute) and target.attr == "fixture") or (
        isinstance(target, ast.Name) and target.id == "fixture"
    ):
        return node
    return None


def plugin_fixtures(path: Path) -> set[str]:
    """Top-level fixtures registered under their own function name."""
    names: set[str] = set()
    for node in ast.parse(path.read_text()).body:
        if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        for decorator in node.decorator_list:
            found = _fixture_decorator(decorator)
            if found is None:
                continue
            if isinstance(found, ast.Call) and any(k.arg == "name" for k in found.keywords):
                break
            names.add(node.name)
            break
    return names


def module_path(root: Path, module: str) -> Path:
    return root.joinpath(*module.split(".")).with_suffix(".py")


def imported_from(files: Iterable[Path], root: Path) -> dict[Path, set[str]]:
    """For each module under `root`, the names other files import from it."""
    found: dict[Path, set[str]] = {}
    for path in files:
        for node in ast.walk(ast.parse(path.read_text())):
            if isinstance(node, ast.ImportFrom) and node.module and node.level == 0:
                target = module_path(root, node.module).resolve()
                found.setdefault(target, set()).update(a.name for a in node.names)
    return found


NESTED = (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef, ast.Lambda)
COMPREHENSION = (ast.ListComp, ast.SetComp, ast.DictComp, ast.GeneratorExp)


def local_names(body: list[ast.stmt]) -> set[str]:
    """The names a function body binds, which hide a module-level name of the same
    spelling everywhere in that function."""
    bound: set[str] = set()
    declared: set[str] = set()
    todo: list[ast.AST] = list(body)
    while todo:
        node = todo.pop()
        if isinstance(node, (ast.Global, ast.Nonlocal)):
            declared.update(node.names)
        elif isinstance(node, ast.Name) and not isinstance(node.ctx, ast.Load):
            bound.add(node.id)
        elif isinstance(node, ast.alias):
            bound.add(node.asname or node.name.split(".")[0])
        elif isinstance(node, ast.ExceptHandler) and node.name:
            bound.add(node.name)
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            bound.add(node.name)
        if not isinstance(node, (*NESTED, *COMPREHENSION)):
            todo.extend(ast.iter_child_nodes(node))
    return bound - declared


class Uses(ast.NodeVisitor):
    """Counts, per name, the parameters that take it and every other reference
    that does not resolve to a function's own parameter or local name."""

    def __init__(self, skip: set[int]) -> None:
        self.params: Counter[str] = Counter()
        self.free: Counter[str] = Counter()
        self.skip = skip
        self.scopes: list[set[str]] = []

    def _bound(self, name: str) -> bool:
        return any(name in scope for scope in self.scopes)

    def _free(self, name: str) -> None:
        if not self._bound(name):
            self.free[name] += 1

    def _outer(self, args: ast.arguments) -> None:
        for default in [*args.defaults, *args.kw_defaults]:
            if default is not None:
                self.visit(default)
        for arg in self._args(args):
            if arg.annotation is not None:
                self.visit(arg.annotation)

    @staticmethod
    def _args(args: ast.arguments) -> list[ast.arg]:
        every = [*args.posonlyargs, *args.args, *args.kwonlyargs]
        every += [a for a in (args.vararg, args.kwarg) if a is not None]
        return every

    def _function(self, node: Function) -> None:
        for decorator in node.decorator_list:
            self.visit(decorator)
        self._outer(node.args)
        if node.returns is not None:
            self.visit(node.returns)
        self._free(node.name)
        names = {a.arg for a in self._args(node.args)}
        self.params.update(names)
        self.scopes.append(names | local_names(node.body))
        for statement in node.body:
            self.visit(statement)
        self.scopes.pop()

    def visit_FunctionDef(self, node: ast.FunctionDef) -> None:
        self._function(node)

    def visit_AsyncFunctionDef(self, node: ast.AsyncFunctionDef) -> None:
        self._function(node)

    def visit_Lambda(self, node: ast.Lambda) -> None:
        self._outer(node.args)
        self.scopes.append({a.arg for a in self._args(node.args)})
        self.visit(node.body)
        self.scopes.pop()

    def visit_ClassDef(self, node: ast.ClassDef) -> None:
        self._free(node.name)
        self.generic_visit(node)

    def visit_Name(self, node: ast.Name) -> None:
        self._free(node.id)

    def visit_alias(self, node: ast.alias) -> None:
        self._free(node.asname or node.name.split(".")[0])

    def visit_ImportFrom(self, node: ast.ImportFrom) -> None:
        if id(node) not in self.skip:
            self.generic_visit(node)

    def visit_Global(self, node: ast.Global) -> None:
        for name in node.names:
            self._free(name)

    def visit_Nonlocal(self, node: ast.Nonlocal) -> None:
        for name in node.names:
            self._free(name)

    def visit_ExceptHandler(self, node: ast.ExceptHandler) -> None:
        if node.name:
            self._free(node.name)
        self.generic_visit(node)


def _split_comment(line: str) -> tuple[str, str]:
    code, sep, comment = line.partition("#")
    return code.rstrip(), (sep + comment).strip()


def _render(alias: ast.alias) -> str:
    return alias.name if alias.asname is None else f"{alias.name} as {alias.asname}"


def _with_comment(code: str, comment: str, needs_noqa: bool) -> str:
    if comment and (needs_noqa or NOQA_F401.match(comment) is None):
        return f"{code}  {comment}\n"
    return code + "\n"


def _rewrite(
    lines: list[str], node: ast.ImportFrom, drop: set[str], free: Counter[str]
) -> list[str] | None:
    """The statement's new lines, or None when its layout is not one this handles."""
    first, last = node.lineno - 1, node.end_lineno or node.lineno
    kept = [a for a in node.names if a.asname is not None or a.name not in drop]
    needs_noqa = any(free[a.asname or a.name] == 0 for a in kept)
    if last - first == 1:
        code, comment = _split_comment(lines[first])
        if ";" in code or "(" in code:
            return None
        names = ", ".join(_render(a) for a in kept)
        new = [_with_comment(f"from {node.module} import {names}", comment, needs_noqa)]
        return new if kept else []
    head_code, head_comment = _split_comment(lines[first])
    tail_code, tail_comment = _split_comment(lines[last - 1])
    if head_code != f"from {node.module} import (" or tail_code != ")":
        return None
    out = [_with_comment(head_code, head_comment, needs_noqa)]
    for line in lines[first + 1 : last - 1]:
        match = ALIAS_LINE.match(line)
        if match is None:
            return None
        if match.group(2) is not None or match.group(1) not in drop:
            out.append(line)
    out.append(_with_comment(tail_code, tail_comment, needs_noqa))
    return out if kept else []


def edit(source: str, plugins: dict[str, set[str]], exported: set[str]) -> Edit:
    tree = ast.parse(source)
    imports = [
        node
        for node in tree.body
        if isinstance(node, ast.ImportFrom)
        and node.level == 0
        and node.module in plugins
        and node.col_offset == 0
    ]
    uses = Uses({id(node) for node in imports})
    uses.visit(tree)
    lines = source.splitlines(keepends=True)
    removed: list[str] = []
    notes: list[str] = []
    for node in reversed(imports):
        fixtures = plugins[node.module or ""]
        drop: set[str] = set()
        for alias in node.names:
            name = alias.asname or alias.name
            if alias.name not in fixtures or uses.params[name] == 0:
                continue
            reason = None
            if alias.asname is not None:
                reason = f"imported as {alias.asname}"
            elif uses.free[name]:
                reason = "used outside a parameter list"
            elif name in exported:
                reason = "another file imports it from here"
            if reason:
                notes.append(f"{node.lineno}: kept {alias.name} ({reason})")
            else:
                drop.add(name)
        if not drop:
            continue
        new = _rewrite(lines, node, drop, uses.free)
        if new is None:
            notes.append(
                f"{node.lineno}: kept {', '.join(sorted(drop))} (import layout not handled)"
            )
            continue
        lines[node.lineno - 1 : node.end_lineno] = new
        removed[:0] = sorted(drop)
    return Edit(removed, sorted(notes), "".join(lines))


def run(paths: list[Path], conftest: Path, check: bool) -> Iterator[tuple[str, bool]]:
    """Edits each file (unless `check`) and yields a line per name kept and per file
    changed, with whether it reports a change."""
    root = conftest.parent.parent
    plugins = {
        module: plugin_fixtures(module_path(root, module)) for module in plugin_modules(conftest)
    }
    exported = imported_from(sorted(conftest.parent.rglob("*.py")), root)
    for path in paths:
        source = path.read_text()
        result = edit(source, plugins, exported.get(path.resolve(), set()))
        for note in result.notes:
            yield f"{path}:{note}", False
        if result.text != source:
            verb = "would drop" if check else "dropped"
            yield f"{path}: {verb} {', '.join(result.removed)}", True
            if not check:
                path.write_text(result.text)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="drop_fixture_imports.py")
    parser.add_argument("--conftest", type=Path, default=DEFAULT_CONFTEST)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("files", nargs="+", type=Path)
    args = parser.parse_args(argv)
    changed = False
    for line, change in run(args.files, args.conftest, args.check):
        changed = changed or change
        sys.stdout.write(line + "\n")
    return 1 if args.check and changed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

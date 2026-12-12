"""Add type annotations to pytest test modules and their helper modules.

Usage: annotate_tests.py [--root DIR] [--check] [--returns] [--table] FILE ...

Parameters (always): each parameter without an annotation of a test function or a
fixture gets the type of what pytest passes it:
  - a `@pytest.mark.parametrize` argument: the type of its literal values (`str`,
    `int | None`, ...); values that are not plain literals leave it unannotated;
  - a fixture: the return annotation of the fixture pytest would pick (the enclosing
    class, the module, a `from tests.x import name` in the module, then the
    conftest and its `pytest_plugins`), with `Iterator[X]` / `Generator[X, ...]`
    read as `X`; a fixture without a return annotation leaves it unannotated;
  - one of pytest's own fixtures: the type in `annotation_types.FIXTURES`.

Returns (with --returns): each function without a return annotation gets the type
pyright infers for it, when that type is complete (no `Unknown`, no bare `Any`, no
callable or module) and every name in it can be bound: literals are widened
(`Literal['a']` -> `str`), a generator becomes `Iterator[X]` and a coroutine its
result. Pyright runs on copies of the files (with `--root`'s configuration, from the
Python running this script).

A parameter whose line has `# noqa: ANN001`, or a `def` line with a noqa for its
return, is left as it is. A name the new annotation needs is imported (from where
the fixture's module has it, or by `annotation_types`); a name the module binds only
after the function is defined is quoted. Run the import sorter and the formatter
afterwards. Anything left unannotated is listed. A second run adds only what the
first one made known (a fixture's new return type, say), so run it until nothing
changes. With --check nothing is written and the exit code is 1 if a file would
change. --table prints the fixture types the conftest and its plugins give.
"""

from __future__ import annotations

import argparse
import ast
import builtins
import io
import re
import sys
import tokenize
from collections.abc import Iterable, Iterator
from pathlib import Path
from typing import NamedTuple

if not __package__:  # run as a script: `tools` is imported from two folders up
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from tools.codemods.annotation_types import FIXTURES, IMPORTS
from tools.codemods.inferred_returns import (
    TYPES,
    FunctionNode,
    functions,
    inferred,
    is_generator,
    literal_type,
    run_pyright,
    union,
    wrapper,
)

CONFTEST = "tests/conftest.py"
KEPT = re.compile(r"#\s*noqa:[^#]*\bANN001\b")
KEPT_RETURN = re.compile(r"#\s*noqa:[^#]*\bANN20[1-6]\b")
WRAPPERS = {"Iterator", "Generator", "AsyncIterator", "AsyncGenerator", "Iterable"}


class Binding(NamedTuple):
    """A module-level name: where its value comes from (`key`), the line it is bound
    on, and the import that binds it in another module."""

    key: tuple[str, str]
    line: int
    statement: str


class Insert(NamedTuple):
    offset: int
    text: str


class Edit(NamedTuple):
    params: int
    returns: int
    notes: list[str]
    text: str


class Module:
    """One parsed module: its module-level bindings and fixtures."""

    def __init__(self, dotted: str, text: str) -> None:
        self.dotted = dotted
        self.text = text
        self.tree = ast.parse(text)
        self.future = any(
            isinstance(n, ast.ImportFrom)
            and n.module == "__future__"
            and any(a.name == "annotations" for a in n.names)
            for n in self.tree.body
        )
        self.bindings: dict[str, Binding] = {}
        self.checking_only: dict[str, Binding] = {}
        self.fixtures: dict[str, FunctionNode] = {}
        self.class_fixtures: dict[str, dict[str, FunctionNode]] = {}
        self.plugins: list[str] = []
        for node in self.tree.body:
            self._bind(node, checking=False)
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and _is_fixture(node):
                self.fixtures[_fixture_name(node)] = node
            if isinstance(node, ast.ClassDef):
                self.class_fixtures[node.name] = {
                    _fixture_name(n): n
                    for n in node.body
                    if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)) and _is_fixture(n)
                }
            if _assigns(node, "pytest_plugins"):
                value = getattr(node, "value", None)
                if isinstance(value, (ast.List, ast.Tuple)):
                    self.plugins = [
                        e.value
                        for e in value.elts
                        if isinstance(e, ast.Constant) and isinstance(e.value, str)
                    ]

    def _bind(self, node: ast.stmt, *, checking: bool) -> None:
        """Without the `__future__` import, names bound under `if TYPE_CHECKING:` go
        to `checking_only`: another module can import them, this one must quote."""
        if checking and not self.future:
            runtime = self.bindings
            self.bindings = self.checking_only
            try:
                self._bind(node, checking=False)
            finally:
                self.bindings = runtime
            return
        if isinstance(node, ast.Import):
            for alias in node.names:
                name = alias.asname or alias.name.split(".")[0]
                module = alias.name if alias.asname else name
                text = f"import {alias.name}" + (f" as {alias.asname}" if alias.asname else "")
                self._add(name, Binding((module, ""), node.lineno, text))
        elif isinstance(node, ast.ImportFrom):
            module = "." * node.level + (node.module or "")
            for alias in node.names:
                name = alias.asname or alias.name
                text = f"from {module} import {alias.name}" + (
                    f" as {alias.asname}" if alias.asname else ""
                )
                self._add(name, Binding((module, alias.name), node.lineno, text))
        elif isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            line = min([node.lineno] + [d.lineno for d in node.decorator_list])
            self._own(node.name, line)
        elif isinstance(node, (ast.Assign, ast.AnnAssign)):
            targets = node.targets if isinstance(node, ast.Assign) else [node.target]
            for target in targets:
                if isinstance(target, ast.Name):
                    self._own(target.id, node.lineno)
        elif isinstance(node, ast.If):
            inner = _is_type_checking(node.test)
            for child in node.body:
                self._bind(child, checking=inner)
            for child in node.orelse:
                self._bind(child, checking=False)
        elif isinstance(node, ast.Try):
            for child in node.body:
                self._bind(child, checking=False)

    def _own(self, name: str, line: int) -> None:
        self._add(name, Binding((self.dotted, name), line, f"from {self.dotted} import {name}"))

    def _add(self, name: str, binding: Binding) -> None:
        if name not in self.bindings:
            self.bindings[name] = binding


def _assigns(node: ast.stmt, name: str) -> bool:
    targets = node.targets if isinstance(node, ast.Assign) else []
    return any(isinstance(t, ast.Name) and t.id == name for t in targets)


def _is_type_checking(test: ast.expr) -> bool:
    return ast.unparse(test) in ("TYPE_CHECKING", "typing.TYPE_CHECKING")


def _decorator_name(node: ast.expr) -> str:
    return ast.unparse(node.func if isinstance(node, ast.Call) else node)


def _is_fixture(node: FunctionNode) -> bool:
    return any(_decorator_name(d) in ("pytest.fixture", "fixture") for d in node.decorator_list)


def _fixture_name(node: FunctionNode) -> str:
    for decorator in node.decorator_list:
        if isinstance(decorator, ast.Call) and _decorator_name(decorator) in (
            "pytest.fixture",
            "fixture",
        ):
            for keyword in decorator.keywords:
                if keyword.arg == "name" and isinstance(keyword.value, ast.Constant):
                    return str(keyword.value.value)
    return node.name


class _Unquote(ast.NodeTransformer):
    """A quoted annotation, or quoted part of one, as the expression it spells."""

    def visit_Subscript(self, node: ast.Subscript) -> ast.expr:
        if wrapper(node.value) == "Literal":
            return node
        self.generic_visit(node)
        return node

    def visit_Constant(self, node: ast.Constant) -> ast.expr:
        if isinstance(node.value, str):
            return self.visit(ast.parse(node.value, mode="eval").body)
        return node


def yielded(fixture: FunctionNode) -> ast.expr | None:
    """The type a test receives from `fixture`, read from its return annotation."""
    returns = fixture.returns
    if returns is None:
        return None
    returns = _Unquote().visit(returns)
    if not is_generator(fixture):
        return returns
    if isinstance(returns, ast.Subscript) and wrapper(returns.value) in WRAPPERS:
        inner = returns.slice
        return inner.elts[0] if isinstance(inner, ast.Tuple) else inner
    return None


class Registry:
    """The modules under `root`, parsed once, and the fixtures the conftest gives."""

    def __init__(self, root: Path, texts: dict[str, str] | None = None) -> None:
        self.root = root
        self.texts = texts or {}
        self.modules: dict[str, Module | None] = {}

    def module(self, dotted: str) -> Module | None:
        if dotted not in self.modules:
            relative = dotted.replace(".", "/") + ".py"
            text = self.texts.get(relative)
            path = self.root / relative
            if text is None and path.is_file():
                text = path.read_text()
            self.modules[dotted] = Module(dotted, text) if text is not None else None
        return self.modules[dotted]

    def conftest_chain(self) -> list[Module]:
        conftest = self.module(CONFTEST[:-3].replace("/", "."))
        if conftest is None:
            return []
        found = [conftest]
        for dotted in conftest.plugins:
            plugin = self.module(dotted)
            if plugin is not None:
                found.append(plugin)
        return found

    def imported_fixture(
        self, module: Module, name: str, seen: frozenset[str] = frozenset()
    ) -> tuple[FunctionNode, Module] | None:
        """`name` as a fixture of `module`, defined there or imported from a tests
        module."""
        if module.dotted in seen:
            return None
        if name in module.fixtures:
            return module.fixtures[name], module
        binding = module.bindings.get(name)
        if binding is None or not binding.key[0].startswith("tests.") or binding.key[1] != name:
            return None
        source = self.module(binding.key[0])
        if source is None:
            return None
        return self.imported_fixture(source, name, seen | {module.dotted})

    def table(self) -> dict[str, str]:
        found = dict(FIXTURES)
        for module in reversed(self.conftest_chain()):
            for name, node in sorted(module.fixtures.items()):
                value = yielded(node)
                found[name] = ast.unparse(value) if value is not None else "(no return type)"
        return dict(sorted(found.items()))


class _Source:
    """Converts `ast` positions (UTF-8 byte columns) to offsets into the text."""

    def __init__(self, text: str) -> None:
        self.lines = text.split("\n")
        self.starts = [0]
        for line in self.lines:
            self.starts.append(self.starts[-1] + len(line) + 1)

    def offset(self, lineno: int, col: int) -> int:
        line = self.lines[lineno - 1].encode()
        return self.starts[lineno - 1] + len(line[:col].decode())


def _parents(tree: ast.AST) -> dict[ast.AST, ast.AST]:
    return {child: node for node in ast.walk(tree) for child in ast.iter_child_nodes(node)}


def _argnames(node: ast.expr) -> list[str] | None:
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return [n.strip() for n in node.value.split(",") if n.strip()]
    if isinstance(node, (ast.List, ast.Tuple)) and all(
        isinstance(e, ast.Constant) and isinstance(e.value, str) for e in node.elts
    ):
        return [str(e.value) for e in node.elts if isinstance(e, ast.Constant)]
    return None


def _is_param_call(node: ast.expr) -> bool:
    return isinstance(node, ast.Call) and _decorator_name(node) in ("pytest.param", "param")


def _row(value: ast.expr, width: int, single: bool) -> list[ast.expr] | None:
    """The values of one parameter set; `single`: one name given as a string, whose
    values are not unpacked."""
    if isinstance(value, ast.Call) and _is_param_call(value):
        values = list(value.args)
        return values if len(values) == width else None
    if single:
        return [value]
    if isinstance(value, (ast.Tuple, ast.List)) and len(value.elts) == width:
        return list(value.elts)
    return None


def _module_constant(module: Module, name: str) -> ast.expr | None:
    for node in module.tree.body:
        if _assigns(node, name):
            return getattr(node, "value", None)
        if (
            isinstance(node, ast.AnnAssign)
            and isinstance(node.target, ast.Name)
            and node.target.id == name
        ):
            return node.value
    return None


def parametrized(decorators: Iterable[ast.expr], module: Module) -> dict[str, str | None]:
    """Per argument a `@pytest.mark.parametrize` among `decorators` passes directly
    (not `indirect`), the type of its values, or None if they are not all literals."""
    found: dict[str, str | None] = {}
    for decorator in decorators:
        if not (
            isinstance(decorator, ast.Call)
            and _decorator_name(decorator).endswith("mark.parametrize")
        ):
            continue
        keywords = {k.arg: k.value for k in decorator.keywords if k.arg}
        names_node = decorator.args[0] if decorator.args else keywords.get("argnames")
        values_node = decorator.args[1] if len(decorator.args) > 1 else keywords.get("argvalues")
        names = _argnames(names_node) if names_node is not None else None
        if not names:
            continue
        single = len(names) == 1 and isinstance(names_node, ast.Constant)
        indirect_node = keywords.get("indirect")
        indirect: set[str] = set()
        if isinstance(indirect_node, ast.Constant) and indirect_node.value is True:
            indirect = set(names)
        elif indirect_node is not None:
            indirect = set(_argnames(indirect_node) or names)
        if isinstance(values_node, ast.Name):
            values_node = _module_constant(module, values_node.id)
        columns: list[list[str] | None] = [[] for _ in names]
        if isinstance(values_node, (ast.List, ast.Tuple)) and values_node.elts:
            for value in values_node.elts:
                row = _row(value, len(names), single)
                for i, column in enumerate(columns):
                    kind = literal_type(row[i]) if row is not None else None
                    if column is not None and kind is not None:
                        column.append(kind)
                    else:
                        columns[i] = None
        else:
            columns = [None for _ in names]
        for name, column in zip(names, columns):
            if name not in indirect:
                found[name] = union(column) if column else None
    return found


def _module_marks(module: Module) -> list[ast.expr]:
    for node in module.tree.body:
        if _assigns(node, "pytestmark"):
            value = getattr(node, "value", None)
            if isinstance(value, (ast.List, ast.Tuple)):
                return list(value.elts)
            return [value] if value is not None else []
    return []


def _class_marks(node: ast.ClassDef) -> list[ast.expr]:
    marks = list(node.decorator_list)
    for child in node.body:
        if _assigns(child, "pytestmark"):
            value = getattr(child, "value", None)
            marks += list(value.elts) if isinstance(value, (ast.List, ast.Tuple)) else [value]
    return [m for m in marks if m is not None]


class _Planner:
    """The annotations of one module and the imports they need."""

    def __init__(self, module: Module, registry: Registry) -> None:
        self.module = module
        self.registry = registry
        self.source = _Source(module.text)
        self.parents = _parents(module.tree)
        self.inserts: list[Insert] = []
        self.imports: set[str] = set()
        self.notes: list[str] = []
        self.params = 0
        self.returns = 0
        self._tokens: list[tokenize.TokenInfo] | None = None

    def _top(self, node: ast.AST) -> tuple[ast.AST, bool]:
        """The module-level statement around `node`, and whether `node` is nested in a
        function (its annotations are then evaluated only when that runs)."""
        nested = False
        while True:
            parent = self.parents.get(node)
            if parent is None or isinstance(parent, ast.Module):
                return node, nested
            if isinstance(parent, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
                nested = True
            node = parent

    def _start_line(self, node: ast.AST) -> int:
        decorators = getattr(node, "decorator_list", [])
        return min([getattr(node, "lineno", 0)] + [d.lineno for d in decorators])

    def spell(
        self, value: ast.expr, function: FunctionNode, origin: Module | None
    ) -> tuple[str, set[str]] | str:
        """`value` (a type from `origin`, or from the tables if None) as an annotation
        in this module and the imports it needs, or why it cannot be written."""
        imports: set[str] = set()
        late = False
        top, nested = self._top(function)
        start = self._start_line(top)
        for node in ast.walk(value):
            if not isinstance(node, ast.Name) or (
                node.id in TYPES or (hasattr(builtins, node.id) and node.id[0].islower())
            ):
                continue
            here = self.module.bindings.get(node.id)
            checking = here is None and node.id in self.module.checking_only
            if checking:
                here = self.module.checking_only[node.id]
            if origin is None or origin is self.module:
                statement = IMPORTS.get(node.id)
                wanted = _key_of(node.id, statement) if statement else None
                if here is None and statement is None:
                    return f"`{node.id}` is not bound"
            else:
                there = origin.bindings.get(node.id) or origin.checking_only.get(node.id)
                if there is None:
                    return f"`{node.id}` is not bound in {origin.dotted}"
                wanted, statement = there.key, there.statement
                if statement.startswith("from ."):
                    return f"`{node.id}` comes from a relative import"
            if here is None:
                if statement:
                    imports.add(statement)
                continue
            if wanted is not None and _same(here.key) != _same(wanted):
                return f"`{node.id}` means something else here"
            if checking or (not nested and here.line >= start and not self.module.future):
                late = True
        text = ast.unparse(value)
        return (f'"{text}"' if late else text), imports

    def _tokens_of(self) -> list[tokenize.TokenInfo]:
        if self._tokens is None:
            readline = io.StringIO(self.module.text).readline
            self._tokens = list(tokenize.generate_tokens(readline))
        return self._tokens

    def _params_close(self, function: FunctionNode) -> int:
        """The offset just after the `)` that closes the parameter list."""
        tokens = self._tokens_of()
        line = function.lineno
        at = next(
            i
            for i, t in enumerate(tokens)
            if t.start[0] == line and t.type == tokenize.NAME and t.string == "def"
        )
        depth = 0
        for token in tokens[at:]:
            if token.type == tokenize.OP and token.string in "([{":
                depth += 1
            elif token.type == tokenize.OP and token.string in ")]}":
                depth -= 1
                if depth == 0:
                    row, col = token.end
                    return self.source.starts[row - 1] + col
        raise ValueError(f"no parameter list at line {line}")

    def _add(self, offset: int, text: str, imports: set[str]) -> None:
        self.inserts.append(Insert(offset, text))
        self.imports |= imports

    def _resolve(
        self, name: str, function: FunctionNode, cls: ast.ClassDef | None
    ) -> tuple[ast.expr, Module | None] | str:
        """The type pytest's fixture `name` has for `function`, and its module."""
        found: tuple[FunctionNode, Module] | None = None
        if cls is not None:
            own = self.module.class_fixtures.get(cls.name, {})
            if name in own and own[name] is not function:
                found = own[name], self.module
        if found is None:
            local = self.module.fixtures.get(name)
            if local is not None and local is not function:
                found = local, self.module
            elif local is None:
                found = self.registry.imported_fixture(self.module, name)
        if found is None:
            chain = [
                m
                for m in self.registry.conftest_chain()
                if m.dotted != self.module.dotted and name in m.fixtures
            ]
            if len(chain) > 1:
                return f"fixture `{name}` is defined in {chain[0].dotted} and {chain[1].dotted}"
            if chain:
                found = chain[0].fixtures[name], chain[0]
        if found is None:
            if name in FIXTURES:
                return ast.parse(FIXTURES[name], mode="eval").body, None
            return "no fixture or parametrize value"
        value = yielded(found[0])
        if value is None:
            return f"fixture `{name}` in {found[1].dotted} has no return type"
        return value, found[1]

    def plan_params(self) -> None:
        module_marks = _module_marks(self.module)
        for function in functions(self.module.tree):
            parent = self.parents.get(function)
            cls = parent if isinstance(parent, ast.ClassDef) else None
            is_test = function.name.startswith("test") and (
                isinstance(parent, ast.Module) or (cls is not None and cls.name.startswith("Test"))
            )
            if not (is_test or _is_fixture(function)):
                continue
            marks = list(module_marks)
            if cls is not None:
                marks += _class_marks(cls)
            values = parametrized(marks + list(function.decorator_list), self.module)
            arguments = function.args.posonlyargs + function.args.args + function.args.kwonlyargs
            if cls is not None and arguments and not _is_static(function):
                arguments = arguments[1:]
            for argument in arguments:
                if argument.annotation is not None:
                    continue
                self._plan_param(argument, function, cls, values)

    def _plan_param(
        self,
        argument: ast.arg,
        function: FunctionNode,
        cls: ast.ClassDef | None,
        values: dict[str, str | None],
    ) -> None:
        name = argument.arg
        if KEPT.search(self.source.lines[argument.lineno - 1]):
            return
        resolved: tuple[ast.expr, Module | None] | str
        if name in values:
            kind = values[name]
            resolved = (
                (ast.parse(kind, mode="eval").body, None)
                if kind
                else "parametrize values that are not all literals"
            )
        else:
            resolved = self._resolve(name, function, cls)
        spelled = (
            resolved
            if isinstance(resolved, str)
            else self.spell(*resolved[:1], function, resolved[1])
        )
        if isinstance(spelled, str):
            self.notes.append(f"{argument.lineno}: kept `{name}` ({spelled})")
            return
        offset = self.source.offset(argument.lineno, argument.col_offset) + len(name)
        self._add(offset, f": {spelled[0]}", spelled[1])
        self.params += 1

    def plan_returns(self, revealed: dict[int, str]) -> None:
        for function in functions(self.module.tree):
            text = revealed.get(function.lineno)
            kept = KEPT_RETURN.search(self.source.lines[function.lineno - 1])
            if function.returns is not None or text is None or kept:
                continue
            value = inferred(text, function)
            spelled = self.spell(value, function, None) if not isinstance(value, str) else value
            if isinstance(spelled, str):
                self.notes.append(
                    f"{function.lineno}: no return type for `{function.name}` ({spelled})"
                )
                continue
            self._add(self._params_close(function), f" -> {spelled[0]}", spelled[1])
            self.returns += 1


def _key_of(name: str, statement: str) -> tuple[str, str]:
    return Module("", statement).bindings[name].key


def _same(key: tuple[str, str]) -> tuple[str, str]:
    """`typing.X` and `collections.abc.X` are the same name."""
    return ("collections.abc", key[1]) if key[0] in ("typing", "typing_extensions") else key


def _is_static(function: FunctionNode) -> bool:
    return any(_decorator_name(d) == "staticmethod" for d in function.decorator_list)


def _leading_imports_end(tree: ast.Module) -> int:
    """The line after which new imports go: after the leading imports, or after the
    docstring if there are none."""
    end = 0
    for node in tree.body:
        if isinstance(node, (ast.Import, ast.ImportFrom)) or (
            end == 0
            and isinstance(node, ast.Expr)
            and isinstance(node.value, ast.Constant)
            and isinstance(node.value.value, str)
        ):
            end = node.end_lineno or node.lineno
        else:
            break
    return end


def _apply(text: str, inserts: list[Insert], imports: set[str], tree: ast.Module) -> str:
    out = text
    for insert in sorted(inserts, reverse=True):
        out = out[: insert.offset] + insert.text + out[insert.offset :]
    if imports:
        lines = out.split("\n")
        at = _leading_imports_end(tree)
        lines[at:at] = sorted(imports)
        out = "\n".join(lines)
    return out


def edit(path: str, text: str, registry: Registry, revealed: dict[int, str] | None = None) -> Edit:
    """`text` (the module at `path`, relative to the root) with its parameters
    annotated, and its returns too when `revealed` gives pyright's inferred return
    types by the line of each `def`."""
    module = Module(path[:-3].replace("/", "."), text)
    planner = _Planner(module, registry)
    planner.plan_params()
    if revealed is not None:
        planner.plan_returns(revealed)
    new = _apply(text, planner.inserts, planner.imports, module.tree)
    notes = sorted(planner.notes, key=lambda n: (int(n.split(":")[0]), n))
    return Edit(planner.params, planner.returns, notes, new)


def run(paths: list[Path], root: Path, *, check: bool, returns: bool) -> Iterator[tuple[str, bool]]:
    """Edits each file (unless `check`) and yields a line per note and per file
    changed, with whether it reports a change."""
    registry = Registry(root)
    revealed = run_pyright(paths, root) if returns else {}
    for path in paths:
        source = path.read_text()
        relative = path.resolve().relative_to(root.resolve()).as_posix()
        result = edit(
            relative, source, registry, revealed.get(str(path.resolve()), {}) if returns else None
        )
        for note in result.notes:
            yield f"{path}:{note}", False
        if result.text != source:
            verb = "would annotate" if check else "annotated"
            yield f"{path}: {verb} {result.params} parameters, {result.returns} returns", True
            if not check:
                path.write_text(result.text)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="annotate_tests.py")
    parser.add_argument("--root", type=Path, default=Path("backend"))
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--returns", action="store_true")
    parser.add_argument("--table", action="store_true")
    parser.add_argument("files", nargs="*", type=Path)
    args = parser.parse_args(argv)
    if args.table:
        for name, kind in Registry(args.root).table().items():
            sys.stdout.write(f"{name}: {kind}\n")
        return 0
    changed = False
    for line, change in run(args.files, args.root, check=args.check, returns=args.returns):
        changed = changed or change
        sys.stdout.write(line + "\n")
    return 1 if args.check and changed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

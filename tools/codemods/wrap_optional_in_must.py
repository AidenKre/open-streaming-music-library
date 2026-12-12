"""Wrap values the type checker reports as possibly None in `must(...)`.

Usage: wrap_optional_in_must.py [--root DIR] [--check] FILE ...

Runs pyright on the files (named from the repository root; its configuration and
interpreter come from `--root`, default `backend`, and from the Python running this
script) and, for each of these reports, wraps the value that may be None:

  reportOptionalSubscript, reportOptionalMemberAccess, reportOptionalOperand,
  reportOptionalCall, reportOptionalIterable, reportOptionalContextManager

`must(value)` (in `tests/rows.py`) returns `value` and raises when it is None, so the
only new check is that the value is there. A value that is a plain name goes through
its nearest earlier `name = <expression>` in the same function: the right-hand side is
wrapped once, and every later use is then typed. A name without such an assignment, or
any other expression, is wrapped where it is used. Code that compares a value with
None is never reported by pyright, so it is never touched. Each file that gains a
`must(` also gains `from tests.rows import must` (run the import sorter and the
formatter afterwards).

One pass wraps what pyright reports; a value that stays reported (for example a name
that is None on another branch) is wrapped on the next pass, and a file without
reports is not touched, so running it until nothing changes is safe. With --check
nothing is written and the exit code is 1 if a file would change.
"""

from __future__ import annotations

import argparse
import ast
import json
import subprocess
import sys
from collections import Counter
from collections.abc import Iterable, Iterator
from pathlib import Path
from typing import NamedTuple, Union

HELPER = "must"
HELPER_IMPORT = "from tests.rows import must"
HELPER_MODULE = "tests/rows.py"
RULES = {
    "reportOptionalSubscript",
    "reportOptionalMemberAccess",
    "reportOptionalOperand",
    "reportOptionalCall",
    "reportOptionalIterable",
    "reportOptionalContextManager",
}
BATCH = 25
Scope = Union[ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda]
SCOPES = (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)
OPAQUE = (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda, ast.ClassDef)


class Report(NamedTuple):
    """A pyright report: rule and the zero-based (line, character) start and end."""

    rule: str
    start: tuple[int, int]
    end: tuple[int, int]


class Edit(NamedTuple):
    wrapped: int
    notes: list[str]
    text: str


class _Source:
    """Converts between (line, column) positions and offsets into the text."""

    def __init__(self, text: str) -> None:
        self.lines = [line + "\n" for line in text.split("\n")]
        self.starts = [0]
        for line in self.lines:
            self.starts.append(self.starts[-1] + len(line))

    def offset(self, line: int, character: int) -> int:
        """`line` zero-based, `character` in characters."""
        return self.starts[line] + character

    def node_span(self, node: ast.expr) -> tuple[int, int]:
        """`ast` columns are UTF-8 byte offsets."""
        end_lineno = node.end_lineno or node.lineno
        end_col = node.end_col_offset or node.col_offset

        def at(lineno: int, col: int) -> int:
            line = self.lines[lineno - 1].encode()
            return self.starts[lineno - 1] + len(line[:col].decode())

        return at(node.lineno, node.col_offset), at(end_lineno, end_col)


def _parents(tree: ast.AST) -> dict[ast.AST, ast.AST]:
    return {child: node for node in ast.walk(tree) for child in ast.iter_child_nodes(node)}


def _scope_of(node: ast.AST, parents: dict[ast.AST, ast.AST]) -> Scope:
    while not isinstance(node, SCOPES):
        node = parents[node]
    return node


def _statements(scope: Scope) -> Iterator[ast.AST]:
    """The nodes of `scope`'s own body, without nested functions and classes."""
    pending: list[ast.AST] = list(ast.iter_child_nodes(scope))
    while pending:
        node = pending.pop()
        yield node
        if not isinstance(node, OPAQUE):
            pending.extend(ast.iter_child_nodes(node))


def _is_helper_call(node: ast.expr) -> bool:
    return isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == HELPER


def _assigned_value(name: ast.Name, scope: Scope) -> ast.expr | None:
    """The right-hand side of the nearest `name = value` before `name`, if wrapping it
    can type the later uses."""
    best: ast.stmt | None = None
    for node in _statements(scope):
        if isinstance(node, ast.Assign):
            targets = node.targets
        elif isinstance(node, ast.AnnAssign) and node.value is not None:
            targets = [node.target]
        else:
            continue
        if not (
            len(targets) == 1
            and isinstance(targets[0], ast.Name)
            and targets[0].id == name.id
            and node.lineno < name.lineno
        ):
            continue
        if best is None or node.lineno > best.lineno:
            best = node
    value = getattr(best, "value", None)
    if value is None or _is_helper_call(value):
        return None
    if isinstance(value, ast.Constant) and value.value is None:
        return None
    return value


class _Index:
    """The expressions of a module by span, and its attribute accesses by the span
    of their attribute name."""

    def __init__(self, tree: ast.AST, source: _Source) -> None:
        self.by_span: dict[tuple[int, int], ast.expr] = {}
        self.by_name_span: dict[tuple[int, int], ast.expr] = {}
        for node in ast.walk(tree):
            if not isinstance(node, ast.expr):
                continue
            span = source.node_span(node)
            self.by_span.setdefault(span, node)
            if isinstance(node, ast.Attribute):
                self.by_name_span[(span[1] - len(node.attr), span[1])] = node.value

    def target(self, report: Report, source: _Source) -> ast.expr | None:
        """The expression the report is about: the reported range, or for a member
        access the object before the dot."""
        span = (source.offset(*report.start), source.offset(*report.end))
        if report.rule == "reportOptionalMemberAccess":
            return self.by_name_span.get(span)
        node = self.by_span.get(span)
        if report.rule == "reportOptionalCall" and isinstance(node, ast.Call):
            return node.func
        return node


def edit(text: str, reports: Iterable[Report], *, module_is_helper: bool = False) -> Edit:
    """`text` with each reported value wrapped; `reports` are the pyright reports."""
    notes: list[str] = []
    source = _Source(text)
    tree = ast.parse(text)
    parents = _parents(tree)
    index = _Index(tree, source)
    spans: set[tuple[int, int]] = set()
    for report in sorted({r for r in reports if r.rule in RULES}):
        target = index.target(report, source)
        if target is None or _is_helper_call(target):
            notes.append(f"{report.start[0] + 1}: kept ({report.rule}: no matching expression)")
            continue
        if isinstance(target, ast.Name):
            value = _assigned_value(target, _scope_of(target, parents))
            if value is not None:
                target = value
        spans.add(source.node_span(target))
    opens: Counter[int] = Counter(start for start, _ in spans)
    closes: Counter[int] = Counter(end for _, end in spans)
    out: list[str] = []
    for position, char in enumerate(text + "\0"):
        out.append(")" * closes[position])
        out.append(f"{HELPER}(" * opens[position])
        out.append(char)
    new = "".join(out)[:-1]
    if spans and not module_is_helper:
        new = _with_import(new)
    return Edit(len(spans), sorted(notes), new)


def _leading_imports(tree: ast.Module) -> list[ast.stmt]:
    """The imports at the top of the module, before any other statement."""
    found: list[ast.stmt] = []
    for node in tree.body:
        if isinstance(node, (ast.Import, ast.ImportFrom)):
            found.append(node)
        elif not _is_docstring(node):
            break
    return found


def _is_docstring(node: ast.stmt) -> bool:
    return (
        isinstance(node, ast.Expr)
        and isinstance(node.value, ast.Constant)
        and isinstance(node.value.value, str)
    )


def _docstring_end(tree: ast.Module) -> int:
    first = tree.body[0] if tree.body else None
    return (first.end_lineno or first.lineno) if first and _is_docstring(first) else 0


def _with_import(text: str) -> str:
    tree = ast.parse(text)
    imports = [n for n in tree.body if isinstance(n, (ast.Import, ast.ImportFrom))]
    bound = {(a.asname or a.name).split(".")[0] for n in imports for a in n.names} | {
        n.name
        for n in tree.body
        if isinstance(n, (ast.FunctionDef, ast.ClassDef, ast.AsyncFunctionDef))
    }
    if HELPER in bound:
        return text
    lines = text.split("\n")
    leading = _leading_imports(tree)
    first_tests = next(
        (
            n
            for n in leading
            if isinstance(n, ast.ImportFrom) and (n.module or "").split(".")[0] == "tests"
        ),
        None,
    )
    if first_tests is not None:
        at = first_tests.lineno - 1
    elif leading:
        at = leading[-1].end_lineno or leading[-1].lineno
    else:
        at = _docstring_end(tree)
    lines.insert(at, HELPER_IMPORT)
    return "\n".join(lines)


def read_reports(output: str) -> dict[str, list[Report]]:
    """Per file (as pyright names it), the Optional reports in its `--outputjson`."""
    found: dict[str, list[Report]] = {}
    for item in json.loads(output).get("generalDiagnostics", []):
        if item.get("rule") not in RULES:
            continue
        span = item["range"]
        report = Report(
            item["rule"],
            (span["start"]["line"], span["start"]["character"]),
            (span["end"]["line"], span["end"]["character"]),
        )
        found.setdefault(str(Path(item["file"]).resolve()), []).append(report)
    return found


def run_pyright(files: list[Path], root: Path) -> dict[str, list[Report]]:
    found: dict[str, list[Report]] = {}
    for at in range(0, len(files), BATCH):
        batch = [str(path.resolve().relative_to(root.resolve())) for path in files[at : at + BATCH]]
        process = subprocess.run(
            [sys.executable, "-m", "pyright", "-p", "pyproject.toml", "--outputjson", *batch],
            cwd=root,
            capture_output=True,
            text=True,
            check=False,
        )
        for name, reports in read_reports(process.stdout).items():
            found.setdefault(str(Path(root.resolve(), name).resolve()), []).extend(reports)
    return found


def run(paths: list[Path], root: Path, check: bool) -> Iterator[tuple[str, bool]]:
    """Edits each file (unless `check`) and yields a line per file changed, with
    whether it reports a change."""
    found = run_pyright(paths, root)
    for path in paths:
        reports = found.get(str(path.resolve()), [])
        source = path.read_text()
        result = edit(
            source, reports, module_is_helper=path.resolve() == (root / HELPER_MODULE).resolve()
        )
        for note in result.notes:
            yield f"{path}:{note}", False
        if result.text != source:
            verb = "would wrap" if check else "wrapped"
            yield f"{path}: {verb} {result.wrapped}", True
            if not check:
                path.write_text(result.text)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="wrap_optional_in_must.py")
    parser.add_argument("--root", type=Path, default=Path("backend"))
    parser.add_argument("--check", action="store_true")
    parser.add_argument("files", nargs="+", type=Path)
    args = parser.parse_args(argv)
    changed = False
    for line, change in run(args.files, args.root, args.check):
        changed = changed or change
        sys.stdout.write(line + "\n")
    return 1 if args.check and changed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

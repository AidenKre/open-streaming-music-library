"""The floor guard: stops the cheap ways to a green build in a change's diff.

Usage: floor_guard.py --base B [--ci] [-- PATH ...]

Without --ci it reads the change from the merge base of B and HEAD to the working
tree, untracked files included, without touching the real index. With --ci it
reads the merge base to HEAD. Given paths (absolute or from the current folder),
it reports only what it finds in those files; the whole diff is still read, so
renames are matched.

Exit codes: 0 clean; 2 a rule broken, or the guard could not run. Findings name
the file, line and rule (or the test or setting concerned), never a line's whole
text, because a flagged line may hold a secret and this output lands in logs.

The rules, each on what the change adds:
- A suppression (`noqa`, `pyright:`, `pragma: no cover`, `fmt: off`, `fmt: skip`,
  `isort: skip`, Dart's `ignore:`, `ignore_for_file:`, `coverage:ignore-` and
  `dart format off`) needs a `Reason:` comment directly above it: full-line
  comments, from the nearest one starting `Reason:` down to the suppression, with
  five words or more after `Reason:`. A blank line, a code line or another
  suppression ends the block. A `pyright:` comment that only raises the bar
  (`strict`, a rule set to true or error) needs none.
- A skipped or expected-to-fail test needs a reason string of five words or more:
  pytest's skip, skipif and xfail, unittest's skip, skipIf and skipUnless (also
  imported bare), and in Dart test files `skip:` and `@Skip`. A variable is taken
  on trust. pytest's importorskip takes `reason=` or a `Reason:` comment above;
  unittest's expectedFailure takes no argument, so it needs the comment.
- A full-line comment must not be commented-out code. In Python it is code if it
  parses and holds more than words: not a bare name or number, a sentence, or an
  annotation without a value ("Note: something"). In Dart it is an import, export
  or part, or it ends in `;`, `{` or `}` with balanced brackets, no two plain words
  in a row, and a bracket or the shape of a statement. Doc comments, shebangs,
  encoding and type comments, pragmas and suppressions are not looked at.
In these three rules, one that the removed lines already had, in any file, is not
new: a reformat, a moved block, a test file split in two.
- A change to dependencies needs a commit message line `Dependency:` with five
  words or more on why. Without --ci, where that message may not exist yet, a
  missing line is a note.
Generated files (named `.g.dart`, `.freezed.dart` or `.steps.dart`, or saying
"generated" and "do not edit" or "do not modify" in their first five lines) are
left out of the first three rules, if every side of the change is generated.

The ratchets, over the whole change, so that an entry may move between files:
- The folders in pyright's `strict` lists may only grow.
- An exemption may only be removed or narrowed: a ruff per-file ignore; a pyright
  `ignore` glob; a Dart `analyzer: exclude` glob; a folder analysis_options.yaml
  that turns a rule or strict mode off, or does not include another one under
  frontend/; in a ruff.toml outside tools/, an `ignore` code, an `exclude` glob, a
  `select` of its own or no `extend`; and a whole-file suppression comment. In
  tools/shape_baseline.json and tools/pyright_baseline.json, an entry may only be
  removed and a number only lowered.
- The one time such an exemption may be added is the change that switches on what
  it exempts from: a name added to ENABLED in tools/check.py (`lint` for ruff
  codes but ANN, `annotations` for ANN, `types` for pyright and its baseline,
  `shape` for the shape baseline, `coverage` for `coverage:ignore-file`), a ruff
  prefix newly selected, or a Dart rule or strict mode newly turned on in
  frontend/analysis_options.yaml (any lint rule, if its `include:` changes).
  Without --ci, where only part of that change may be there, it is a note.
Narrower means a glob inside a removed one: see narrows().

Attention flags are for a reviewer to look at and never change the exit code.
Without --ci they are notes; with it, each is an `attention:` line in the log and
in the job summary. They are:
- A change to a bar file, one that can switch tests, coverage or checks off:
  BAR_NAMES in any folder, BAR_PATHS, and the parts of pyproject.toml,
  pubspec.yaml and conftest.py that do. This is the one list of them.
- A test removed, or with fewer assertions. Tests are matched by name over every
  test file in the change, per language (Python `def test_*` with its class, Dart
  `test(` and `testWidgets(` by their first argument), so moving one is free and
  renaming one removes it. Assertions that move between a test and a helper are
  not lost.
- A count that rises, appears or stops being a number in a table under a
  "Measured" heading of CONSTRAINTS.md.

It imports nothing from tools/, so that this one file can be run on its own.
"""

from __future__ import annotations

import argparse
import ast
import contextlib
import fnmatch
import functools
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import warnings
from collections import Counter
from collections.abc import Iterable
from typing import NamedTuple

PY_SUPPRESSION = re.compile(
    r"#\s*(?:(?:ruff\s*:\s*|flake8\s*:\s*)?noqa\b|pyright\s*:\s*\w"
    r"|pragma\s*:\s*no\s*cover|fmt\s*:\s*(?:off|skip)\b"
    r"|(?:ruff\s*:\s*)?isort\s*:\s*(?:skip|off|skip_file)\b)",
    re.I,
)
PY_FILE_PYRIGHT = re.compile(r"#\s*pyright\s*:(?!\s*ignore\b)\s*([^#]*)", re.I)
DART_SUPPRESSION = re.compile(
    r"^//\s*(?:ignore(?:_for_file)?\s*:|coverage\s*:\s*ignore-|dart\s+format\s+off\b)"
)
# A bare `mark.skip` is pytest's, imported with `from pytest import mark`.
PY_SKIP = re.compile(
    r"(?:\bpytest\s*\.\s*|(?<![\w.]))mark\s*\.\s*(skip|skipif|xfail)\b"
    r"|\bpytest\s*\.\s*(skip|xfail|importorskip)(?=\s*\()"
    r"|\bunittest\s*\.\s*(skipIf|skipUnless|skip|expectedFailure)\b"
)
PY_IMPORT_FROM = re.compile(
    r"^[ \t]*from[ \t]+(unittest|pytest)[ \t]+import[ \t]+(\([^)]*\)|[^\n]*)", re.M
)
SKIP_NAMES = {
    "unittest": ("skip", "skipIf", "skipUnless", "expectedFailure"),
    "pytest": ("skip", "xfail", "importorskip"),
}
# Which positional argument holds the reason, per kind of Python skip; None where
# only `reason=` does.
PY_REASON_AT: dict[str, int | None] = {
    "mark.skip": 0,
    "mark.skipif": None,
    "mark.xfail": None,
    "skip": 0,
    "xfail": 0,
    "importorskip": None,
    "unittest.skip": 0,
    "unittest.skipIf": 1,
    "unittest.skipUnless": 1,
}
DART_SKIP = re.compile(r"(?<![\w.$])skip\s*:|@\s*Skip\b")
QUOTED = r"""(?:"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*')"""
STRING = rf"[rRbBuUfF]{{0,2}}{QUOTED}"
REASON_ARG = re.compile(rf"\breason\s*=\s*\(?\s*((?:{STRING}\s*)+)")
GENERATED_NAMES = (".g.dart", ".freezed.dart", ".steps.dart")
GENERATED_HEADER = re.compile(r"generated", re.I)
DO_NOT_EDIT = re.compile(r"do\s+not\s+(?:modify|edit)", re.I)
PYPROJECT_DEPS = (
    "project.dependencies*",
    "project.optional-dependencies*",
    "dependency-groups*",
    "tool.uv.dev-dependencies*",
    "tool.uv.sources*",
)
DEP_BLOCKS = ("dependencies", "dev_dependencies", "dependency_overrides")
DEPENDENCY_LINE = re.compile(r"^Dependency:(.*)$", re.M)
MIN_WORDS = 5

# An HTTP route, an example, or one keyword alone is prose in either language.
PROSE_START = re.compile(
    r"(?:GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS)\s+/|(?:e\.g\.|i\.e\.|eg|ie)[\s,:]"
    r"|(?:yield|await|return)\s*$"
)
PY_TOOL_COMMENT = re.compile(r"#\s*(?:type|pragma|noqa)\s*:")
PY_ENCODING = re.compile(r"#.*?coding[:=][ \t]*[-\w.]+")  # only in the first two lines
# Words that may come before a bracket after a space in code ("if (x)"); after any
# other word ("returns (x, y)") the line is prose.
PY_PAREN_WORD = re.compile(
    r"if|elif|while|for|in|not|and|or|is|return|yield|await|assert|del|with|except|raise|"
    r"lambda|import|from|as|else|print|exec"
)
DART_PAREN_WORD = re.compile(
    r"if|for|while|switch|catch|return|await|assert|yield|throw|in|is|as|case|when|new|"
    r"const|final|var|late|else|do|on|async|sync"
)
# Dart words that come before a name in code ("final x", "return x"), and those that
# join two names ("x in xs"): such a pair of plain words is not prose.
DART_LEAD = re.compile(
    r"final|const|var|late|return|await|yield|throw|new|int|double|num|bool|void|"
    r"dynamic|static|required|covariant|external|factory|class|enum|mixin|extension|"
    r"typedef|import|export|part|library|case|else|get|set|operator|abstract|sealed|"
    r"base|interface|extends|implements|with|on|async|sync|is|as|in"
)
DART_JOIN = re.compile(r"in|is|as|on|extends|implements|with")
# A statement with no bracket: a declaration or assignment, a `final` or `late` field,
# `x++;`, or a jump.
DART_STATEMENT = re.compile(
    r"(?:(?:final|const|var|late|static)\s+)*(?:[A-Za-z_][\w<>?,.]*\s+)?[A-Za-z_][\w.]*"
    r"\s*(?:[-+*/%~^|&]|\?\?|<<|>>)?=(?!=)\s*[^;=]\S*.*;"
    r"|(?:(?:static|late|final)\s+)+(?:[A-Z]\w*|int|double|num|bool)(?:<[\w<>?, ]*>)?\??"
    r"\s+[a-z_]\w*;"
    r"|[A-Za-z_][\w.]*(?:\+\+|--);|(?:return|break|continue|throw|rethrow|yield|await)\b[^;]*;"
)
DART_DIRECTIVE = re.compile(
    rf"(?:import|export|part(?:\s+of)?)\s+{QUOTED}"
    r"(?:\s+(?:deferred\s+)?as\s+\w+)?(?:\s+(?:show|hide)\s+\w+(?:\s*,\s*\w+)*)*\s*;"
)


# Any file with one of these names, wherever it is: each tool uses the nearest one.
BAR_NAMES = frozenset(
    {
        "ruff.toml",
        ".ruff.toml",
        "pyrightconfig.json",
        "analysis_options.yaml",
        "build.yaml",
        "Makefile",
        # `*.py -diff` would hide lines from a diff, and an ignore entry a secret
        ".gitattributes",
        ".gitleaksignore",
        # pytest, coverage, dart test and flutter test take settings from these
        "pytest.ini",
        "tox.ini",
        "setup.cfg",
        ".coveragerc",
        "dart_test.yaml",
        "flutter_test_config.dart",
    }
)
BAR_PATHS = (
    "tools/",
    ".githooks/",
    ".github/",
    ".gitleaks.toml",
    "CONSTRAINTS.md",
    # its file filter decides which tests run at all
    "frontend/tool/gen_test_shards.dart",
)
PYPROJECT_BAR = (
    "tool.ruff*",
    "tool.pyright",
    "tool.pyright.*",
    "tool.pytest*",
    "tool.coverage*",
    "dependency-groups*",
    "tool.uv.dev-dependencies*",
)
LINT_PACKAGE = re.compile(r"lints|very_good_analysis|\w+_lints?")
# Plugins, a hook, or the files a conftest.py leaves out of collection.
CONFTEST_BAR = re.compile(
    r"\bpytest_plugins\b|^(?:async\s+)?def\s+pytest_\w+"
    r"|^collect_ignore(?:_glob)?\s*(?::[^=]*)?(?:[-+|]?=(?!=)|\.\s*(?:append|extend)\s*\()"
)
COMPOUND = re.compile(r"(?:async\s+)?(?:if|elif|else|try|except|finally|with|for|while)\b")
CONSTRAINTS = "CONSTRAINTS.md"
CHECK_SCRIPT = "tools/check.py"
# Each baseline, and the name in ENABLED whose addition lets it grow.
BASELINES = {"tools/shape_baseline.json": "shape", "tools/pyright_baseline.json": "types"}
APP_ANALYSIS_OPTIONS = "frontend/analysis_options.yaml"
STRICT_MODES = frozenset({"strict-casts", "strict-inference", "strict-raw-types"})
RUFF_NAMES = ("pyproject.toml", "ruff.toml", ".ruff.toml")
PY_FILE_NOQA = re.compile(r"#\s*(?:ruff|flake8)\s*:\s*noqa\b(?:\s*:\s*([\w\s,]*))?", re.I)
PY_FILE_ISORT = re.compile(r"#\s*(?:ruff\s*:\s*)?isort\s*:\s*skip_file\b", re.I)
DART_FILE_IGNORE = re.compile(r"^//\s*ignore_for_file\s*:([^/]*)")
DART_FILE_COVERAGE = re.compile(r"^//\s*coverage\s*:\s*ignore-file\b")
# A text without any of these has no whole-file suppression and needs no scan.
FILE_MARKERS = re.compile(r"noqa|pyright|skip_file|ignore_for_file|ignore-file", re.I)
PY_ASSERT = re.compile(r"\bassert(?:\b|[A-Z_]\w*\s*\()|\bpytest\s*\.\s*raises\b")
DART_ASSERT = re.compile(r"\b(?:expectLater|expect|verify\w*)\s*\(")
PY_DEF = re.compile(r"[ \t]*(?:async[ \t]+)?def[ \t]+(\w+)|[ \t]*class[ \t]+(\w+)")
DART_TEST = re.compile(r"(?<![\w.$])(?:testWidgets|test)\s*\(")
NAME_SHOWN = 120


class Scan(NamedTuple):
    """A file split per line: code without comments, the same with string bodies
    blanked (columns kept), and each line's comment, marker included."""

    code: list[str]
    bare: list[str]
    comment: list[str]


class Change(NamedTuple):
    """One changed file: both paths (the same unless renamed) and both texts (None
    where the file is absent)."""

    old_path: str
    new_path: str
    old: str | None
    new: str | None


class Finding(NamedTuple):
    path: str
    line: int
    text: str

    def __str__(self) -> str:
        return f"{self.path}:{self.line}: {self.text}" if self.line else f"{self.path}: {self.text}"


# ---- Reading source text -----------------------------------------------------------


@functools.cache  # several rules read the same file
def scan(text: str, lang: str) -> Scan:
    """Split TEXT into code, bare code and comments; lang is py, dart or toml (also YAML)."""
    marker = "#" if lang in ("py", "toml") else "//"
    code: list[str] = []
    bare: list[str] = []
    comment: list[str] = []
    c_line: list[str] = []
    b_line: list[str] = []
    note = ""
    quote = ""
    raw = False
    block = False
    i = 0
    while i <= len(text):
        if i == len(text) or text[i] == "\n":
            code.append("".join(c_line))
            bare.append("".join(b_line))
            comment.append(note)
            c_line, b_line, note = [], [], ""
            if len(quote) == 1:
                quote = ""  # an unclosed one-line string ends with its line
            i += 1
            continue
        ch = text[i]
        if block:
            block = not text.startswith("*/", i)
            i += 1 if block else 2
        elif quote:
            if text.startswith(quote, i):
                c_line.append(quote)
                b_line.append(quote)
                i += len(quote)
                quote = ""
            elif ch == "\\" and not raw and text[i + 1 : i + 2] not in ("", "\n"):
                c_line.append(text[i : i + 2])
                b_line.append("  ")
                i += 2
            else:
                c_line.append(ch)
                b_line.append(" ")
                i += 1
        elif text.startswith(marker, i):
            end = text.find("\n", i)
            end = len(text) if end < 0 else end
            note = text[i:end]
            i = end
        elif lang == "dart" and text.startswith("/*", i):
            block = True
            i += 2
        elif ch in "'\"":
            quote = text[i : i + 3] if text[i : i + 3] in ("'''", '"""') else ch
            before = text[i - 1 : i]
            raw = (lang == "dart" and before in ("r", "R")) or (lang == "toml" and ch == "'")
            c_line.append(quote)
            b_line.append(quote)
            i += len(quote)
        else:
            c_line.append(ch)
            b_line.append(ch)
            i += 1
    return Scan(code, bare, comment)


def words(text: str) -> int:
    return len(text.split())


def string_text(literals: str) -> str:
    """The joined bodies of adjacent string literals."""
    found = re.findall(r""""((?:[^"\\\n]|\\.)*)"|'((?:[^'\\\n]|\\.)*)'""", literals)
    return "".join(a or b for a, b in found)


def depth_change(ch: str) -> int:
    return 1 if ch in "([{" else -1 if ch in ")]}" else 0


def closing(bare: str, start: int) -> int:
    """The index of the bracket that closes the one at START, or the end of the text."""
    depth = 0
    for i in range(start, len(bare)):
        depth += depth_change(bare[i])
        if depth == 0:
            return i
    return len(bare)


def top_level_args(bare: str) -> list[tuple[int, int]]:
    """The (start, end) of each argument in BARE, the text between a call's brackets."""
    spans = []
    depth = start = 0
    for i, ch in enumerate(bare):
        depth += depth_change(ch)
        if ch == "," and depth == 0:
            spans.append((start, i))
            start = i + 1
    return [*spans, (start, len(bare))]


def line_of(text: str, pos: int) -> int:
    return text.count("\n", 0, pos) + 1


def lang_of(path: str) -> str:
    return "py" if path.endswith(".py") else "dart" if path.endswith(".dart") else ""


def is_test(path: str) -> bool:
    name = path.rsplit("/", 1)[-1]
    if name.endswith(".py"):
        return name.startswith("test_") or name.endswith("_test.py")
    return name.endswith("_test.dart")


def is_test_support(path: str) -> bool:
    """A module that tests import but the runner does not collect: a conftest.py
    anywhere, or another file under a test folder."""
    if is_test(path) or not lang_of(path):
        return False
    parts = path.split("/")
    folders = ("tests", "test") if path.endswith(".py") else ("test", "integration_test")
    return parts[-1] == "conftest.py" or any(f in parts[:-1] for f in folders)


# ---- Rules on the lines a change adds ----------------------------------------------


def reason_above(s: Scan, n: int, pattern: re.Pattern[str]) -> str:
    """The words of the `Reason:` comment block directly above line N. A line that
    matches PATTERN ends the block, because each suppression needs its own reason."""
    parts: list[str] = []
    for i in range(n - 2, -1, -1):
        note = s.comment[i]
        if not note or s.code[i].strip() or pattern.search(note):
            return ""
        text = re.sub(r"^(?:#|//)/?\s*", "", note.strip())
        if text.startswith("Reason:"):
            return " ".join([text[len("Reason:") :], *reversed(parts)])
        parts.append(text)
    return ""


def pyright_lowered(note: str) -> list[str]:
    """The settings a file-level `# pyright:` comment lowers: a mode other than
    strict, or a rule set to anything but true or error."""
    m = PY_FILE_PYRIGHT.search(note)
    items = ("".join(i.split()) for i in (m.group(1).split(",") if m else ()))
    return [i for i in items if i and i != "strict" and not re.search(r"=(?:true|error)$", i)]


def suppressions(s: Scan, lang: str, lines: Iterable[int]) -> list[tuple[int, str, str]]:
    """Suppressions on LINES without a reason block directly above: (line, rule, key)."""
    pattern = PY_SUPPRESSION if lang == "py" else DART_SUPPRESSION
    out = []
    for n in lines:
        note = s.comment[n - 1]
        found = pattern.search(note)
        if not found:
            continue
        file_mode = PY_FILE_PYRIGHT.match(note, found.start())
        if file_mode and not pyright_lowered(note) and not pattern.search(note, found.end()):
            continue  # it only raises the bar
        if words(reason_above(s, n, pattern)) < MIN_WORDS:
            rule = "suppression without a `Reason:` line of five words or more directly above"
            out.append((n, rule, " ".join(note.split())))
    return out


def imported_skips(bare: str) -> list[tuple[int, int, str]]:
    """Uses of the bare skip names a file imports (`from unittest import skip as
    later`), as (start, end, kind)."""
    names: dict[str, str] = {}
    for m in PY_IMPORT_FROM.finditer(bare):
        module = m.group(1)
        for part in m.group(2).strip("() \t").split(","):
            pieces = part.split()
            if pieces and pieces[0] in SKIP_NAMES[module]:
                alias = pieces[2] if len(pieces) == 3 and pieces[1] == "as" else pieces[0]
                plain = module == "pytest" or pieces[0] == "expectedFailure"
                names[alias] = pieces[0] if plain else f"unittest.{pieces[0]}"
    if not names:
        return []
    pattern = re.compile(r"(?<![\w.])(" + "|".join(map(re.escape, names)) + r")\b(?!\s*=[^=])")
    out = []
    for m in pattern.finditer(bare):
        line_start = bare.rfind("\n", 0, m.start()) + 1
        if re.match(r"\s*(?:from|import)\b", bare[line_start : m.start()]):
            continue
        kind = names[m.group(1)]
        # a pytest function is a skip only where it is called
        if kind in SKIP_NAMES["pytest"] and not re.match(r"\s*\(", bare[m.end() :]):
            continue
        out.append((m.start(), m.end(), kind))
    return out


def py_skips(s: Scan, lines: set[int]) -> list[tuple[int, str, str]]:
    code = "\n".join(s.code)
    bare = "\n".join(s.bare)
    found: list[tuple[int, int, str]] = []
    for m in PY_SKIP.finditer(bare):
        kind = f"mark.{m.group(1)}" if m.group(1) else m.group(2) or f"unittest.{m.group(3)}"
        found.append((m.start(), m.end(), kind))
    out = []
    for start, end, kind in sorted(found + imported_skips(bare)):
        n = line_of(bare, start)
        if n not in lines:
            continue
        if kind.endswith("expectedFailure"):
            reason = reason_above(s, n, PY_SUPPRESSION)
            if words(reason) < MIN_WORDS:
                rule = "expectedFailure without a `Reason:` line above of five words or more"
                out.append((n, rule, "expectedFailure" + reason))
            continue
        rest = bare[end:]
        args = bare_args = ""
        if rest.lstrip().startswith("("):
            open_at = end + len(rest) - len(rest.lstrip())
            close = closing(bare, open_at)
            args, bare_args = code[open_at + 1 : close], bare[open_at + 1 : close]
        at = PY_REASON_AT[kind]
        spans = top_level_args(bare_args)
        positional = args[slice(*spans[at])] if at is not None and at < len(spans) else ""
        literal = REASON_ARG.search(args) or re.match(rf"\s*\(?\s*((?:{STRING}\s*)+)", positional)
        named = re.search(r"\breason\s*=", bare_args)
        if not literal and (named or re.fullmatch(r"\s*[A-Za-z_][\w.]*\s*", positional)):
            continue  # a variable: its reason is where it is built
        reason = string_text(literal.group(1)) if literal else ""
        if kind == "importorskip" and not literal:
            # Its first argument is a module name, so a reason may also sit above it.
            reason = reason_above(s, n, PY_SUPPRESSION)
        name = kind.rsplit(".", 1)[-1]
        if words(reason) < MIN_WORDS:
            out.append((n, f"{name} without a reason of five words or more", name + reason))
    return out


def dart_skips(s: Scan, lines: set[int]) -> list[tuple[int, str, str]]:
    code = "\n".join(s.code)
    bare = "\n".join(s.bare)
    out = []
    for m in DART_SKIP.finditer(bare):
        n = line_of(bare, m.start())
        value = code[m.end() :].lstrip()
        annotation = m.group(0).startswith("@")
        if annotation:
            value = value[1:].lstrip() if value.startswith("(") else ""
        literal = re.match(rf"(?:r?{QUOTED}\s*)+", value)
        if not literal and not annotation and not re.match(r"true\b", value):
            continue  # a variable or condition: its reason is where it is built
        reason = string_text(literal.group(0)) if literal else ""
        if n in lines and words(reason) < MIN_WORDS:
            out.append((n, "skip without a reason of five words or more", reason))
    return out


def prose(node: ast.AST) -> bool:
    """Whether an expression reads as words: names, constants, dots, commas, "and",
    "in", "is", hyphens ("pre-commit" parses as a subtraction), slashes and stars."""
    words_like = (ast.Name, ast.Constant, ast.Attribute, ast.Tuple, ast.BoolOp, ast.UnaryOp)
    glue = (ast.Starred, ast.BinOp, ast.Compare, ast.expr_context, ast.boolop, ast.unaryop)
    glue += (ast.operator, ast.In, ast.NotIn, ast.Is, ast.IsNot)
    return all(
        isinstance(sub, words_like + glue)
        and not (
            isinstance(sub, ast.BinOp) and not isinstance(sub.op, (ast.Sub, ast.Div, ast.Mult))
        )
        for sub in ast.walk(node)
    )


def py_code(text: str) -> bool:
    outside_strings = re.sub(QUOTED, "", text)
    words_before = re.findall(r"\b([A-Za-z_]\w*)\s+\(", outside_strings)
    if any(not PY_PAREN_WORD.fullmatch(w) for w in words_before):
        return False
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            tree = ast.parse(text)
    except (SyntaxError, ValueError, RecursionError, MemoryError):
        return False
    word_statements = (ast.Pass, ast.Break, ast.Continue, ast.Global, ast.Nonlocal)
    return not all(
        isinstance(stmt, word_statements)
        or (isinstance(stmt, ast.Expr) and prose(stmt.value))
        or (isinstance(stmt, ast.AnnAssign) and stmt.value is None)
        for stmt in tree.body
    )


def dart_code(text: str) -> bool:
    if DART_DIRECTIVE.fullmatch(text):
        return True
    if re.match(r"[*\-\u2022]", text):
        return False  # a list item
    text = re.sub(rf"`[^`]*`|{QUOTED}", "", text).strip()
    if text.startswith("(") or any(
        not DART_PAREN_WORD.fullmatch(w) for w in re.findall(r"\b([A-Za-z_]\w*)\s+\(", text)
    ):
        return False
    inner = re.sub(r"^\}|\{$", "", text)
    pairs = re.findall(r"\b([a-z]\w*) +(?=([a-z]\w*)\b)", text)
    return (
        text.endswith((";", "{", "}"))
        and re.search(r"[A-Za-z_]", text) is not None
        and (
            re.search(r"[()\[\]{}]", text) is not None or DART_STATEMENT.fullmatch(text) is not None
        )
        and all(inner.count(a) == inner.count(b) for a, b in ("()", "[]", "{}"))
        and all(DART_LEAD.fullmatch(a) or DART_JOIN.fullmatch(b) for a, b in pairs)
    )


def looks_like_code(note: str, lang: str) -> bool:
    """Whether a full-line comment, marker included, is commented-out code."""
    if lang == "py":
        text = note[1:].strip()
        if text.startswith("!") or PY_TOOL_COMMENT.match(note) or PY_SUPPRESSION.search(note):
            return False
        return not PROSE_START.match(text) and py_code(text)
    if note.startswith("///") or DART_SUPPRESSION.search(note):
        return False
    text = note[2:].strip()
    return not PROSE_START.match(text) and dart_code(text)


def commented_code(s: Scan, lang: str, lines: Iterable[int]) -> list[tuple[int, str, str]]:
    out = []
    for n in lines:
        note = s.comment[n - 1]
        if not note or s.code[n - 1].strip() or re.match(r"(?:#|//)\s*Reason:", note):
            continue
        if lang == "py" and n <= 2 and PY_ENCODING.match(note):
            continue
        if looks_like_code(note, lang):
            out.append((n, "commented-out code", " ".join(note.split())))
    return out


def generated(path: str, text: str | None) -> bool:
    """Whether a file is written by a code generator: by its name or its header."""
    if path.endswith(GENERATED_NAMES):
        return True
    head = "\n".join((text or "").split("\n")[:5])
    return bool(GENERATED_HEADER.search(head) and DO_NOT_EDIT.search(head))


def generated_change(c: Change) -> bool:
    """Generated on every side it has, so that adding a header to a hand-written
    file does not take it out of the rules."""
    sides = [(p, t) for p, t in ((c.old_path, c.old), (c.new_path, c.new)) if t is not None]
    return bool(sides) and all(generated(p, t) for p, t in sides)


def found_on(c: Change, side: str, lines: set[int]) -> list[tuple[int, str, str]]:
    """Unexplained suppressions and skips, and commented-out code, on LINES of one
    side of a change: (line, rule, key), where the key names the finding apart from
    its place."""
    path, text = (c.old_path, c.old) if side == "old" else (c.new_path, c.new)
    lang = lang_of(path)
    if not lang or not lines or text is None or "\0" in text or generated_change(c):
        return []
    s = scan(text, lang)
    found = suppressions(s, lang, sorted(lines)) + commented_code(s, lang, sorted(lines))
    if lang == "py":
        found += py_skips(s, lines)
    elif is_test(path):
        found += dart_skips(s, lines)
    # A formatter may add or drop the space after the comment marker.
    return [(n, rule, lang + " " + re.sub(r"(#|//)\s*", r"\1 ", key)) for n, rule, key in found]


def line_rules(spans: list[tuple[Change, set[int], set[int]]]) -> list[Finding]:
    """What found_on finds on the lines the change adds. One that its removed
    lines already had, in any file, is not new."""
    before = Counter(
        (rule, key) for c, removed, _ in spans for _, rule, key in found_on(c, "old", removed)
    )
    out = []
    for c, _, added in spans:
        for n, rule, key in found_on(c, "new", added):
            if before[(rule, key)]:
                before[(rule, key)] -= 1
            else:
                out.append(Finding(c.new_path, n, rule))
    return out


# ---- Tests kept --------------------------------------------------------------------


class Tests(NamedTuple):
    """A file's tests as (name, assertions), a name possibly more than once, and
    the assertions outside any test."""

    named: list[tuple[str, int]]
    outside: int


def py_tests(bare: str) -> Tests:
    """A test runs to the next line at its indent or less, outside brackets."""
    stack: list[tuple[int, str, str]] = []  # (indent, "class" | "def" | "test", name)
    names: list[str] = []
    counts: list[int] = []
    outside = depth = 0
    for row in bare.split("\n"):
        if depth == 0 and row.strip():
            indent = len(row) - len(row.lstrip())
            while stack and stack[-1][0] >= indent:
                stack.pop()
            m = PY_DEF.match(row)
            if m and m.group(2):
                stack.append((indent, "class", m.group(2)))
            elif m and m.group(1).startswith("test_") and not any(k == "test" for _, k, _ in stack):
                names.append(".".join([n for _, k, n in stack if k == "class"] + [m.group(1)]))
                counts.append(0)
                stack.append((indent, "test", m.group(1)))
            elif m:
                stack.append((indent, "def", m.group(1)))
        found = len(PY_ASSERT.findall(row))
        if any(k == "test" for _, k, _ in stack):
            counts[-1] += found
        else:
            outside += found
        depth = max(0, depth + sum(map(depth_change, row)))
    return Tests(list(zip(names, counts)), outside)


def dart_tests(code: str, bare: str) -> Tests:
    """A test is named by its first argument's text and runs to its closing bracket."""
    spans: list[tuple[int, int]] = []
    names: list[str] = []
    for m in DART_TEST.finditer(bare):
        start = m.end() - 1
        end = closing(bare, start)
        spans.append((start, end))
        first = code[start + 1 : start + 1 + top_level_args(bare[start + 1 : end])[0][1]]
        literal = re.match(rf"\s*((?:r?{QUOTED}\s*)+)", first)
        names.append(string_text(literal.group(1)) if literal else " ".join(first.split()))
    counts = [0] * len(spans)
    outside = 0
    for m in DART_ASSERT.finditer(bare):
        inside = [i for i, (a, b) in enumerate(spans) if a < m.start() < b]
        if inside:
            counts[inside[-1]] += 1
        else:
            outside += 1
    return Tests(list(zip(names, counts)), outside)


def tests_in(path: str, text: str | None) -> Tests:
    lang = lang_of(path)
    if text is None or not lang or not (is_test(path) or is_test_support(path)):
        return Tests([], 0)
    s = scan(text, lang)
    bare = "\n".join(s.bare)
    found = py_tests(bare) if lang == "py" else dart_tests("\n".join(s.code), bare)
    if is_test(path):
        return found
    # A support module's tests are not collected, so all its assertions are helpers'.
    return Tests([], found.outside + sum(n for _, n in found.named))


def totals(found: Tests) -> Counter[str]:
    out: Counter[str] = Counter()
    for name, n in found.named:
        out[name] += n
    return out


def short(name: str) -> str:
    name = name.replace("`", "'")
    return name if len(name) <= NAME_SHOWN else name[: NAME_SHOWN - 3] + "..."


def test_flags(changes: list[Change]) -> list[Finding]:
    """Tests removed, or asserting less, by name over the whole change."""
    sides = [
        (c, tests_in(c.old_path, c.old), tests_in(c.new_path, c.new))
        for c in changes
        if not generated_change(c)
    ]
    # Keys are (language, test name); values are [before, after].
    count: dict[tuple[str, str], list[int]] = {}
    asserts: dict[tuple[str, str], list[int]] = {}
    outside: dict[str, list[int]] = {}
    for c, old, new in sides:
        for at, path, found in ((0, c.old_path, old), (1, c.new_path, new)):
            lang = lang_of(path)
            for name, n in found.named:
                count.setdefault((lang, name), [0, 0])[at] += 1
                asserts.setdefault((lang, name), [0, 0])[at] += n
            outside.setdefault(lang, [0, 0])[at] += found.outside
    lost = {k for k, (was, now) in count.items() if now < was}
    weaker = {k for k, (was, now) in asserts.items() if k not in lost and count[k][0] and now < was}
    # A test's fall is excused up to the rise outside tests (a helper extracted),
    # and a fall outside tests up to the rise in tests kept (a helper inlined).
    spare = {lang: max(0, now - was) for lang, (was, now) in outside.items()}
    for key in sorted(weaker):
        fell = asserts[key][0] - asserts[key][1]
        if spare.get(key[0], 0) >= fell:
            spare[key[0]] -= fell
            weaker.discard(key)
    gained: Counter[str] = Counter()
    for key, (was, now) in asserts.items():
        if all(count[key]) and now > was:
            gained[key[0]] += now - was
    out = []
    for c, old, new in sides:
        gone = Counter(n for n, _ in old.named) - Counter(n for n, _ in new.named)
        path = c.new_path if new.named else c.old_path
        out += [
            Finding(path, 0, f"test removed {c.old_path}::{short(name)}")
            for name in gone
            if (lang_of(c.old_path), name) in lost
        ]
    summed = [(c.new_path, totals(old), totals(new)) for c, old, new in sides]
    for lang, name in sorted(weaker):
        holders = [h for h in summed if lang_of(h[0]) == lang and name in h[2]]
        fallen = [p for p, old, new in holders if name not in old or new[name] < old[name]]
        path = fallen[0] if fallen else holders[0][0]
        was, now = asserts[(lang, name)]
        text = f"assertions fell {path}::{short(name)} from {was} to {now}"
        out.append(Finding(path, 0, text))
    for c, old, new in sides:
        lang = lang_of(c.old_path)
        was, now = outside.get(lang, (0, 0))
        if new.outside < old.outside and now + gained[lang] < was:
            path = c.new_path if c.new is not None else c.old_path
            text = f"assertions fell outside tests in {path}, from {was} to {now} over the change"
            out.append(Finding(path, 0, text))
    return out


# ---- Settings files and dependencies ------------------------------------------------


def toml_key(raw: str) -> tuple[str, ...]:
    parts = re.findall(r"""\s*("(?:[^"\\]|\\.)*"|'[^']*'|[^.\s"']+)\s*""", raw)
    return tuple(p.strip("\"'") for p in parts)


def toml_entries(text: str | None) -> dict[tuple[str, ...], str]:
    """Every table and key of a TOML file, by dotted path, with its value's text."""
    s = scan(text or "", "toml")
    entries: dict[tuple[str, ...], str] = {}
    table: tuple[str, ...] = ()
    key: tuple[str, ...] = ()
    depth = 0
    for line, bare_line in zip(s.code, s.bare):
        code, bare = line, bare_line
        if depth <= 0:
            header = re.match(r"^\s*\[\[?(.*?)\]\]?\s*$", bare)
            if header:
                table = toml_key(code[header.start(1) : header.end(1)])
                entries.setdefault(table, "")
                key, depth = (), 0
                continue
            pair = re.match(r"^\s*([^\s=\[][^=]*?)\s*=", bare)
            if pair:
                key = table + toml_key(code[pair.start(1) : pair.end(1)])
                entries[key] = ""
                code, bare = code[pair.end() :], bare[pair.end() :]
                depth = 0
        if key:
            entries[key] = " ".join((entries[key] + " " + code).split())
            depth += sum(bare.count(b) for b in "[{") - sum(bare.count(b) for b in "]}")
    return entries


def yaml_entries(text: str | None) -> list[tuple[tuple[str, ...], str]]:
    """Each line of a simple YAML file as (key path, value); list items use the key "-"."""
    stack: list[tuple[int, str]] = []
    out = []
    for code in scan(text or "", "toml").code:
        body = code.strip()
        if not body:
            continue
        indent = len(code) - len(code.lstrip())
        item = body == "-" or body.startswith("- ")
        while stack and (stack[-1][0] > indent or (stack[-1][0] == indent and not item)):
            stack.pop()
        path = tuple(k for _, k in stack)
        m = None if item else re.match(r"^([^:]+?)\s*:(?:\s+(.*))?$", body)
        if item:
            out.append(((*path, "-"), body[1:].strip()))
        elif m:
            name = m.group(1).strip("'\" ")
            out.append(((*path, name), (m.group(2) or "").strip()))
            stack.append((indent, name))
        else:
            out.append((path, body))
    return out


def changed_keys(old: dict[tuple[str, ...], str], new: dict[tuple[str, ...], str]) -> list[str]:
    return sorted(".".join(k) for k in set(old) | set(new) if old.get(k) != new.get(k))


def matches(keys: Iterable[str], patterns: Iterable[str]) -> list[str]:
    return [k for k in keys if any(fnmatch.fnmatchcase(k, p) for p in patterns)]


def pubspec_deps(text: str | None) -> list[tuple[tuple[str, ...], str]]:
    return [(key, value) for key, value in yaml_entries(text) if key and key[0] in DEP_BLOCKS]


def json_object(text: str | None) -> dict[str, object]:
    """A JSON-with-comments file, as pyright reads it, or {} if it cannot be read."""
    code = "\n".join(scan(text or "", "dart").code)
    try:
        data = json.loads(re.sub(r",(\s*[\]}])", r"\1", code))
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def strings(value: object) -> list[str]:
    """The strings of a JSON list, or of the TOML text of a string or list."""
    if isinstance(value, list):
        return [v for v in value if isinstance(v, str)]
    if isinstance(value, str):
        return [a or b for a, b in re.findall(r""""((?:[^"\\]|\\.)*)"|'([^']*)'""", value)]
    return []


def dependency_changed(c: Change) -> bool:
    name = c.new_path.rsplit("/", 1)[-1]
    if name in ("uv.lock", "pubspec.lock"):
        return c.old != c.new
    if name == "pyproject.toml":
        return bool(matches(changed_keys(toml_entries(c.old), toml_entries(c.new)), PYPROJECT_DEPS))
    if name == "pubspec.yaml":
        return pubspec_deps(c.old) != pubspec_deps(c.new)
    return False


# ---- Bar files and measured counts -------------------------------------------------


def is_bar(path: str) -> bool:
    return path.rsplit("/", 1)[-1] in BAR_NAMES or any(
        path == b or (b.endswith("/") and path.startswith(b)) for b in BAR_PATHS
    )


def pubspec_bar(text: str | None) -> dict[str, str]:
    """A pubspec.yaml's environment pins and lint packages."""
    out: dict[str, str] = {}
    for key, value in yaml_entries(text):
        if key[:1] == ("environment",):
            group = "environment"
        elif len(key) >= 2 and key[0] in DEP_BLOCKS and LINT_PACKAGE.fullmatch(key[1]):
            group = f"{key[0]}: {key[1]}"
        else:
            continue
        out[group] = out.get(group, "") + "/".join(key) + "=" + value + "\n"
    return out


def conftest_bar(text: str | None, lines: set[int]) -> bool:
    """Whether one of LINES belongs to a top-level statement that loads plugins, is
    a pytest hook or sets what is collected, also from inside an `if` or `try`."""
    rows = scan(text or "", "py").bare
    tops = [i for i, row in enumerate(rows) if row.strip() and not row[0].isspace()]
    for n in lines:
        if n > len(rows):
            continue
        start = max((i for i in tops if i <= n - 1), default=n - 1)
        end = min((i for i in tops if i > n - 1), default=len(rows))
        block = rows[start:end] if COMPOUND.match(rows[start]) else rows[start : start + 1]
        if any(CONFTEST_BAR.search(row.lstrip()) for row in block):
            return True
    return False


def bar_parts(c: Change, removed: set[int], added: set[int]) -> str:
    """The parts of a pyproject.toml, pubspec.yaml or conftest.py that changed and
    belong to the bar, or ""."""
    name = c.new_path.rsplit("/", 1)[-1]
    if name == "pyproject.toml":
        keys = changed_keys(toml_entries(c.old), toml_entries(c.new))
        return ", ".join(matches(keys, PYPROJECT_BAR))
    if name == "pubspec.yaml":
        old, new = pubspec_bar(c.old), pubspec_bar(c.new)
        return ", ".join(k for k in sorted({*old, *new}) if old.get(k) != new.get(k))
    if name == "conftest.py" and (conftest_bar(c.old, removed) or conftest_bar(c.new, added)):
        return "pytest plugins, hooks or collection"
    return ""


def bar_flags(c: Change, removed: set[int], added: set[int]) -> list[Finding]:
    out = []
    old, new = c.old_path, c.new_path
    if old != new and is_bar(old):
        out.append(Finding(old, 0, f"bar file {old} (renamed to {new})"))
    parts = "" if is_bar(new) else bar_parts(c, removed, added)
    if is_bar(new) or parts:
        out.append(Finding(new, 0, f"bar file {new}" + (f" ({parts})" if parts else "")))
    return out


def measured_counts(text: str | None) -> dict[str, int | None]:
    """Each cell after the first in a table under a "Measured" heading, by "row /
    column": its leading number, or None. Fenced blocks are not read."""
    counts: dict[str, int | None] = {}
    level = 0
    header: list[str] | None = None
    fence = ""
    for line in (text or "").splitlines():
        opens = re.match(r"^ {0,3}(`{3,}|~{3,})", line)
        if fence or opens:
            if not fence and opens:
                fence = opens.group(1)
            elif re.fullmatch(rf" {{0,3}}{fence[0]}{{{len(fence)},}}\s*", line):
                fence = ""
            header = None
            continue
        heading = re.match(r"^(#+)\s+(.*)", line)
        if heading:
            if level and len(heading.group(1)) <= level:
                level = 0
            if not level and heading.group(2).strip().lower().startswith("measured"):
                level = len(heading.group(1))
        if heading or not level or not line.strip().startswith("|"):
            header = None
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if all(re.fullmatch(r":?-+:?", c) for c in cells):
            continue
        if header is None:
            header = cells
            continue
        for i, cell in enumerate(cells[1:], 1):
            column = header[i] if i < len(header) else str(i)
            number = re.match(r"\d[\d,]*", cell)
            value = int(number.group(0).replace(",", "")) if number else None
            counts[f"{cells[0]} / {column}"] = value
    return counts


def measured_flags(c: Change) -> list[Finding]:
    old = measured_counts(c.old if c.old_path == CONSTRAINTS else None)
    new = measured_counts(c.new if c.new_path == CONSTRAINTS else None)
    found = ["measured counts removed"] if old and not new else []
    for key, count in new.items():
        was = old.get(key)
        if old and key not in old:
            found.append(f"measured count added: {key}")
        elif was is not None and (count is None or count > was):
            what = "no longer a number" if count is None else "raised"
            found.append(f"measured count {what}: {key}")
    return [Finding(CONSTRAINTS, 0, text) for text in found]


# ---- Exemption entries -------------------------------------------------------------


def ruff_exemptions(path: str, text: str | None) -> set[str]:
    """A pyproject.toml's or ruff.toml's exemptions, each as "folder: glob code"."""
    out = set()
    folder = os.path.dirname(path) or "."
    pyproject = path.endswith("pyproject.toml")
    entries = toml_entries(text)
    for parts, value in entries.items():
        if pyproject and parts[:2] != ("tool", "ruff"):
            continue
        rel = parts[2:] if pyproject else parts
        pairs: list[tuple[str, str]] = []
        if rel and rel[-1].endswith("per-file-ignores") and value.startswith("{"):
            found = re.findall(r"""("[^"]*"|'[^']*'|[\w./*-]+)\s*=\s*\[([^\]]*)\]""", value)
            pairs = [(g.strip("\"'"), codes) for g, codes in found]
        elif len(rel) >= 2 and rel[-2].endswith("per-file-ignores"):
            pairs = [(rel[-1], value)]
        out |= {f"{folder}: {glob} {code}" for glob, codes in pairs for code in strings(codes)}
    # tools/ruff.toml stands alone on purpose.
    if pyproject or text is None or path.startswith("tools/"):
        return out
    for key in (("ignore",), ("extend-ignore",), ("lint", "ignore"), ("lint", "extend-ignore")):
        out |= {f"{folder}: ** {code}" for code in strings(entries.get(key, ""))}
    for key in (("exclude",), ("extend-exclude",), ("lint", "exclude")):
        out |= {f"{folder}: {glob} ALL" for glob in strings(entries.get(key, ""))}
    # Without `extend`, or with its own `select` (which replaces the list), the
    # server's rules do not reach the folder.
    extend = strings(entries.get(("extend",), ""))
    extends = bool(extend) and extend[0].rsplit("/", 1)[-1] in RUFF_NAMES
    if not extends or ("select",) in entries or ("lint", "select") in entries:
        out.add(f"{folder}: ** ALL")
    return out


def ruff_selected(path: str, text: str | None) -> set[str]:
    """The rule codes and prefixes a pyproject.toml or ruff.toml selects."""
    pyproject = path.endswith("pyproject.toml")
    out: set[str] = set()
    for parts, value in toml_entries(text).items():
        if pyproject and parts[:2] != ("tool", "ruff"):
            continue
        rel = parts[2:] if pyproject else parts
        if rel in (("select",), ("extend-select",), ("lint", "select"), ("lint", "extend-select")):
            out |= set(strings(value))
    return out


def pyright_lists(path: str, text: str | None) -> tuple[set[str], set[str]]:
    """Pyright's ignore globs and strict folders, each as "folder: entry"."""
    folder = os.path.dirname(path) or "."
    if path.endswith(".json"):
        data = json_object(text)
        ignore, strict = strings(data.get("ignore")), strings(data.get("strict"))
    else:
        entries = toml_entries(text)
        ignore = strings(entries.get(("tool", "pyright", "ignore"), ""))
        strict = strings(entries.get(("tool", "pyright", "strict"), ""))
    return {f"{folder}: {g}" for g in ignore}, {f"{folder}: {s}" for s in strict}


def dart_include(text: str | None) -> str | None:
    return next((v.strip("'\" ") for k, v in yaml_entries(text) if k == ("include",)), None)


def dart_exemptions(path: str, text: str | None) -> set[str]:
    """What an analysis_options.yaml exempts from, each as "file: what"."""
    if text is None:
        return set()
    entries = yaml_entries(text)
    out = {
        f"{path}: exclude " + value.strip("'\"")
        for key, value in entries
        if key == ("analyzer", "exclude", "-")
    }
    if path == APP_ANALYSIS_OPTIONS:
        return out
    include = dart_include(text)
    target = os.path.normpath(os.path.join(os.path.dirname(path), include or ""))
    reaches = target.startswith("frontend/") and target.endswith("/analysis_options.yaml")
    if not include or ":" in include or not reaches:
        out.add(f"{path}: include {include or '(none)'}")
    for key, value in entries:
        if len(key) == 3 and (
            (key[:2] == ("analyzer", "errors") and value == "ignore")
            or (key[:2] in (("linter", "rules"), ("analyzer", "language")) and value == "false")
        ):
            out.add(f"{path}: {key[2]}")
    return out


def dart_switched_on(text: str | None) -> set[str]:
    """The lint rules and strict modes an analysis_options.yaml turns on."""
    out = set()
    for key, value in yaml_entries(text):
        if key == ("linter", "rules", "-"):
            out.add(value)
        elif (
            len(key) == 3
            and key[:2] in (("linter", "rules"), ("analyzer", "language"))
            and value == "true"
        ):
            out.add(key[2])
    return out


def file_exemptions(path: str, text: str | None) -> list[tuple[int, str]]:
    """A Python or Dart file's whole-file suppressions, as (line, "tool code")."""
    lang = lang_of(path)
    if not lang or text is None or "\0" in text or not FILE_MARKERS.search(text):
        return []
    out: list[tuple[int, str]] = []
    for n, note in enumerate(scan(text, lang).comment, 1):
        if lang == "py":
            noqa = PY_FILE_NOQA.search(note)
            if noqa:
                codes = re.findall(r"\b[A-Z]{1,6}[0-9]{0,4}\b", noqa.group(1) or "") or ["ALL"]
                out += [(n, f"ruff noqa {code}") for code in codes]
            out += [(n, f"pyright {item[:NAME_SHOWN]}") for item in pyright_lowered(note)]
            if PY_FILE_ISORT.search(note):
                out.append((n, "isort skip_file I001"))
        else:
            ignore = DART_FILE_IGNORE.match(note)
            rules = re.findall(r"[\w.]+", ignore.group(1)) if ignore else []
            out += [(n, f"ignore_for_file {rule}") for rule in rules]
            if DART_FILE_COVERAGE.match(note):
                out.append((n, "coverage ignore-file"))
    return out


def baseline_entries(
    value: object, path: tuple[str, ...] = (), out: Counter[tuple[str, ...]] | None = None
) -> Counter[tuple[str, ...]]:
    """A baseline's JSON as entry -> size, whatever its shape: a number is the size
    of its key path, any other value counts one. A list's items have no position, an
    object among them being named by its fields that are not numbers."""
    out = Counter() if out is None else out
    if isinstance(value, dict):
        for key, item in value.items():
            baseline_entries(item, (*path, key), out)
    elif isinstance(value, list):
        for item in value:
            if not isinstance(item, dict):
                baseline_entries(item, path, out)
                continue
            sizes: dict[str, int] = {
                k: v for k, v in item.items() if isinstance(v, int) and not isinstance(v, bool)
            }
            name = json.dumps({k: v for k, v in item.items() if k not in sizes}, sort_keys=True)
            for key, size in sizes.items():
                out[(*path, name, key)] += size
            if not sizes:
                out[(*path, name)] += 1
    elif isinstance(value, int) and not isinstance(value, bool):
        out[path] += value
    else:
        out[(*path, str(value))] += 1
    return out


def baseline_growth(c: Change, steps: set[str]) -> list[Finding]:
    """Entries of a baseline that are new or larger than before."""
    step = BASELINES.get(c.new_path)
    if step is None or c.new is None or step in steps:
        return []
    try:
        new = baseline_entries(json.loads(c.new))
    except ValueError:
        return [Finding(c.new_path, 0, "baseline is not valid JSON")]
    try:
        # A baseline moved to this path from another keeps nothing.
        old = baseline_entries(json.loads(c.old or "{}") if c.old_path == c.new_path else {})
    except ValueError:
        old = Counter()
    return [
        Finding(c.new_path, 0, f"baseline entry added or raised: {short(' '.join(key))}")
        for key, size in new.items()
        if size > old.get(key, 0)
    ]


# ---- Ratchets ----------------------------------------------------------------------


def covers(prefix: str, code: str) -> bool:
    """Whether selecting ruff PREFIX takes in CODE: "S" takes in "S101" but not
    "SIM101"; pylint's "PL" is the one prefix split further by a letter."""
    if prefix == "ALL":
        return True
    rest = code[len(prefix) :]
    return code.startswith(prefix) and (
        not rest or rest[0].isdigit() or (prefix == "PL" and rest[0] in "CERW")
    )


def fixed_prefix(glob: str) -> str:
    return re.split(r"[*?\[]", glob, maxsplit=1)[0]


def glob_regex(glob: str) -> re.Pattern[str]:
    """A glob as the settings files read it: `**/` any folders (none included), `**`
    anything, `*` and `?` within one path part, `[...]` one character."""
    tokens = {"**/": "(?:.*/)?", "**": ".*", "*": "[^/]*", "?": "[^/]"}
    out = []
    for part in re.split(r"(\*\*/|\*\*|\*|\?|\[[^\]]+\])", glob):
        if part.startswith("[") and part.endswith("]"):
            body = part[1:-1]
            out.append("[" + ("^" + body[1:] if body.startswith("!") else body) + "]")
        else:
            out.append(tokens.get(part) or re.escape(part))
    return re.compile("".join(out))


def narrows(new: str, gone: Iterable[str], directories: bool = False) -> bool:
    """Whether glob NEW matches only paths that one of the GONE globs matched: equal;
    a plain path the removed glob matches; the removed glob with fixed text put in
    front of its wildcard (`app/**/*.py` to `app/api/**/*.py`, the text ending at a
    `/` before `**`; `tests/test_*.py` to `tests/test_a*.py`, no `/` before `*`);
    anything under a removed glob ending in `**`; and with DIRECTORIES, anything
    under a removed plain path. Any other shape is refused."""
    for old in gone:
        stem = fixed_prefix(old)
        rest = old[len(stem) :]
        if new == old or (fixed_prefix(new) == new and glob_regex(old).fullmatch(new)):
            return True
        if rest and new.startswith(stem) and new.endswith(rest):
            added = new[len(stem) : len(new) - len(rest)]
            if rest.startswith("**"):
                inside = not added or added.endswith("/")
            else:
                inside = rest.startswith("*") and "/" not in added
            if inside and fixed_prefix(added) == added:
                return True
        if rest == "**" and fixed_prefix(new).startswith(stem):
            return True
        if directories and not rest and new.startswith(old.rstrip("/") + "/"):
            return True
    return False


def in_folder(folder: str, glob: str) -> str:
    glob = glob[2:] if glob.startswith("./") else glob
    return glob if folder == "." else f"{folder}/{glob}"


def ruff_entry(entry: str) -> tuple[str, str]:
    """A ruff exemption as its glob from the top, and its code."""
    folder, rest = entry.split(": ", 1)
    glob, code = rest.rsplit(" ", 1)
    return in_folder(folder, glob), code


def enabled_checks(text: str | None) -> set[str]:
    """The names in the ENABLED list of tools/check.py."""
    try:
        tree = ast.parse(text or "")
    except SyntaxError:
        return set()
    for node in tree.body:
        if isinstance(node, ast.AnnAssign):
            targets = [node.target]
        elif isinstance(node, ast.Assign):
            targets = node.targets
        else:
            continue
        if not any(isinstance(t, ast.Name) and t.id == "ENABLED" for t in targets):
            continue
        if isinstance(node.value, (ast.List, ast.Tuple, ast.Set)):
            items = (e.value for e in node.value.elts if isinstance(e, ast.Constant))
            return {v for v in items if isinstance(v, str)}
    return set()


def ratchets(changes: list[Change]) -> tuple[list[Finding], list[Finding]]:
    """The strict folders the change removes, and what it adds that it may not."""
    kinds = ("ruff", "ignore", "strict", "dart")
    before: dict[str, set[str]] = {k: set() for k in kinds}
    after: dict[str, set[str]] = {k: set() for k in kinds}
    where: dict[str, str] = {}
    selected: dict[str, set[str]] = {}
    dart_on: set[str] = set()
    include_changed = False
    steps: set[str] = set()
    # Whole-file suppressions a file did not have, and those taken out of one.
    file_added: list[tuple[str, int, str]] = []
    file_moved: Counter[str] = Counter()
    for c in changes:
        for side, path, text in ((before, c.old_path, c.old), (after, c.new_path, c.new)):
            name = path.rsplit("/", 1)[-1]
            entries: dict[str, set[str]] = {}
            if name in RUFF_NAMES:
                entries["ruff"] = ruff_exemptions(path, text)
            if name in ("pyproject.toml", "pyrightconfig.json"):
                entries["ignore"], entries["strict"] = pyright_lists(path, text)
            if name == "analysis_options.yaml":
                entries["dart"] = dart_exemptions(path, text)
            for kind, found in entries.items():
                side[kind] |= found
                where.update(dict.fromkeys(found, path))
        if c.new_path.rsplit("/", 1)[-1] in RUFF_NAMES:
            new_codes = ruff_selected(c.new_path, c.new) - ruff_selected(c.old_path, c.old)
            selected[c.new_path] = new_codes
        if c.new_path == APP_ANALYSIS_OPTIONS:
            dart_on |= dart_switched_on(c.new) - dart_switched_on(c.old)
            # A new include brings in rules the file does not list.
            include_changed |= c.new is not None and dart_include(c.old) != dart_include(c.new)
        if c.new_path == CHECK_SCRIPT:
            steps = enabled_checks(c.new) - enabled_checks(c.old)
        if not generated_change(c):
            had = Counter(w for _, w in file_exemptions(c.old_path, c.old))
            for n, what in file_exemptions(c.new_path, c.new):
                if had[what]:
                    had[what] -= 1  # the file had it already
                else:
                    file_added.append((c.new_path, n, what))
            file_moved += had
    gone = {kind: before[kind] - after[kind] for kind in kinds}
    gone_ruff = [ruff_entry(e) for e in gone["ruff"]]
    gone_ignore = [in_folder(*e.split(": ", 1)) for e in gone["ignore"]]
    gone_dart = [e.split(": ", 1) for e in gone["dart"]]

    def code_switched_on(code: str, prefixes: Iterable[str]) -> bool:
        step = "annotations" if code.startswith("ANN") else "lint"
        return any(covers(prefix, code) for prefix in prefixes) or (step in steps and code != "ALL")

    def dart_rule_switched_on(rule: str) -> bool:
        return rule in dart_on or (include_changed and " " not in rule and rule not in STRICT_MODES)

    def allowed(kind: str, entry: str) -> bool:
        if kind == "ruff":
            glob, code = ruff_entry(entry)
            return code_switched_on(code, selected.get(where[entry], ())) or narrows(
                glob, (g for g, was in gone_ruff if covers(was, code))
            )
        place, rest = entry.split(": ", 1)
        if kind == "ignore":
            return "types" in steps or narrows(in_folder(place, rest), gone_ignore, True)
        folders = (os.path.dirname(f) + "/**" for f, rule in gone_dart if rule == rest)
        return dart_rule_switched_on(rest) or narrows(os.path.dirname(place) + "/**", folders)

    def file_allowed(what: str) -> bool:
        tool, rest = what.split(" ", 1)
        code = rest.rsplit(" ", 1)[-1]
        if tool in ("ruff", "isort"):
            newly = set().union(*selected.values())
            return code != "ALL" and code_switched_on(code, newly)
        if tool == "pyright":
            return "types" in steps
        if tool == "ignore_for_file":
            return dart_rule_switched_on(code)
        return "coverage" in steps

    labels = {
        "ruff": "ruff exemption added",
        "ignore": "pyright ignore added",
        "dart": "analyzer exemption added",
    }
    added = [
        Finding(where[e], 0, f"{label}: {e}")
        for kind, label in labels.items()
        for e in sorted(after[kind] - before[kind])
        if not allowed(kind, e)
    ]
    for path, n, what in file_added:
        if file_moved[what]:
            file_moved[what] -= 1  # moved here from another file
        elif not file_allowed(what):
            added.append(Finding(path, n, f"whole-file suppression added: {what}"))
    for c in changes:
        added += baseline_growth(c, steps)
    removed = [
        Finding(where[e], 0, f"pyright strict folder removed: {e}") for e in sorted(gone["strict"])
    ]
    return removed, added


# ---- Reading the change from git ---------------------------------------------------


def git(*args: str, env: dict[str, str] | None = None) -> str:
    proc = subprocess.run(["git", *args], capture_output=True, env=env, check=False)
    if proc.returncode != 0:
        raise RuntimeError(f"git {args[0]} failed: {proc.stderr.decode(errors='replace').strip()}")
    return proc.stdout.decode(errors="replace")


def working_tree() -> str:
    """A tree object of the working tree, untracked files included, built in a copy
    of the index so the real one is left alone."""
    index = os.environ.get("GIT_INDEX_FILE") or git("rev-parse", "--git-path", "index").strip()
    with tempfile.TemporaryDirectory() as tmp:
        copy = os.path.join(tmp, "index")
        if os.path.exists(index):
            # copy2 keeps the index's own time, which git compares with each file's
            # to notice a file changed within the second it was staged
            shutil.copy2(index, copy)
        env = {**os.environ, "GIT_INDEX_FILE": copy}
        git("add", "-A", env=env)
        return git("write-tree", env=env).strip()


def read_blobs(ids: Iterable[str]) -> dict[str, str]:
    wanted = sorted({i for i in ids if i.strip("0")})
    if not wanted:
        return {}
    proc = subprocess.run(
        ["git", "cat-file", "--batch"],
        input=("\n".join(wanted) + "\n").encode(),
        capture_output=True,
        check=True,
    )
    out, data, pos = {}, proc.stdout, 0
    for oid in wanted:
        end = data.index(b"\n", pos)
        header = data[pos:end].split()
        pos = end + 1
        if len(header) == 3:
            size = int(header[2])
            out[oid] = data[pos : pos + size].decode(errors="replace")
            pos += size + 1
    return out


def read_changes(base: str, head: str) -> tuple[list[Change], dict[str, tuple[str, str]]]:
    """Every changed file between two trees, with renames matched, and its blob ids."""
    raw = git("diff", "--raw", "-z", "-M", "--no-abbrev", "--no-ext-diff", base, head)
    tokens = raw.split("\0")
    rows = []
    i = 0
    while i < len(tokens) - 1:
        meta = tokens[i].split()
        status = meta[4][0]
        paths = tokens[i + 1 : i + (3 if status in "RC" else 2)]
        i += 1 + len(paths)
        if "160000" in (meta[0].lstrip(":"), meta[1]):
            continue  # a submodule
        rows.append((paths[0], paths[-1], meta[2], meta[3]))
    blobs = read_blobs(oid for row in rows for oid in row[2:])
    changes = [Change(o, n, blobs.get(a), blobs.get(b)) for o, n, a, b in rows]
    return changes, {n: (a, b) for _, n, a, b in rows}


def hunks(diff: str) -> tuple[set[int], set[int]]:
    """The removed (old numbering) and added (new numbering) lines of a -U0 diff."""
    removed: set[int] = set()
    added: set[int] = set()
    old = new = 0
    started = False
    # not splitlines(): git ends a line at "\n" only
    for line in diff.split("\n"):
        m = re.match(r"^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@", line)
        if m:
            old, new, started = int(m.group(1)), int(m.group(2)), True
        elif started and line.startswith("-"):
            removed.add(old)
            old += 1
        elif started and line.startswith("+"):
            added.add(new)
            new += 1
    return removed, added


def all_lines(text: str | None) -> set[int]:
    text = text or ""
    return set(range(1, text.count("\n") + (0 if text.endswith("\n") or not text else 1) + 1))


def lines_of(c: Change, ids: tuple[str, str]) -> tuple[set[int], set[int]]:
    """The removed and added lines of a Python or Dart file; other files need none."""
    if c.old is None or c.new is None:
        return all_lines(c.old), all_lines(c.new)
    if not lang_of(c.new_path):
        return set(), set()
    # --text: a .gitattributes `-diff` line must not hide the added lines
    options = ("-U0", "--inter-hunk-context=0", "--text", "--no-color")
    return hunks(git("diff", *options, "--no-ext-diff", "--no-textconv", *ids))


def wanted_paths(paths: list[str], top: str, start: str) -> set[str]:
    out = set()
    for path in paths:
        full = os.path.realpath(os.path.join(start, path))
        rel = os.path.relpath(full, os.path.realpath(top))
        if not rel.startswith(".."):
            out.add(rel.replace(os.sep, "/"))
    return out


# ---- Reporting ---------------------------------------------------------------------


def report_attention(flags: list[Finding], ci: bool) -> None:
    """Print each flag's text, such as "bar file tools/check.py"; with CI, add them
    to the job summary too."""
    prefix = "" if ci else "floor_guard: note: "
    sys.stdout.write("".join(f"{prefix}attention: {f.text}\n" for f in flags))
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if ci and flags and summary:
        listed = "".join(f"- `{f.text}`\n" for f in flags)
        with contextlib.suppress(OSError), open(summary, "a", encoding="utf-8") as out:
            out.write(f"### Floor guard: attention\n\n{listed}")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="floor_guard.py")
    parser.add_argument("--base", required=True)
    parser.add_argument("--ci", action="store_true")
    parser.add_argument("paths", nargs="*")
    args = parser.parse_args(argv)
    start = os.getcwd()
    try:
        top = git("rev-parse", "--show-toplevel").strip()
        os.chdir(top)
        keep = wanted_paths(args.paths, top, start) if args.paths else None
        base = git("merge-base", args.base, "HEAD").strip()
        changes, ids = read_changes(base, "HEAD" if args.ci else working_tree())
        spans = [(c, *lines_of(c, ids[c.new_path])) for c in changes]
        messages = git("log", "--format=%B", f"{base}..HEAD")
    except (RuntimeError, OSError, ValueError, subprocess.CalledProcessError) as e:
        sys.stderr.write(f"floor_guard: cannot run: {e}\n")
        return 2
    removed_strict, exempted = ratchets(changes)
    problems = line_rules(spans) + removed_strict
    notes: list[Finding] = []
    attention = [f for c, removed, added in spans for f in bar_flags(c, removed, added)]
    attention += test_flags(changes)
    attention += [f for c in changes for f in measured_flags(c)]
    # Without --ci the change may be one commit of several, and only CI sees it all.
    (problems if args.ci else notes).extend(exempted)
    if not any(words(r) >= MIN_WORDS for r in DEPENDENCY_LINE.findall(messages)):
        missing = "dependencies changed: add a commit message line `Dependency: <why>`"
        # The commit message does not exist yet while a commit is being checked.
        (problems if args.ci else notes).extend(
            Finding(c.new_path, 0, missing) for c in changes if dependency_changed(c)
        )
    if keep is not None:
        problems, notes, attention = (
            [f for f in found if f.path in keep] for found in (problems, notes, attention)
        )
    sys.stdout.write("".join(f"floor_guard: {f}\n" for f in problems))
    sys.stdout.write("".join(f"floor_guard: note: {f}\n" for f in notes))
    report_attention(attention, args.ci)
    return 2 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

"""check.py's two coverage commands for the app."""

from __future__ import annotations

import argparse
import os
import re
from collections.abc import Iterator
from pathlib import Path

from tools.check_git import changed, inside, present
from tools.check_session import Session
from tools.floor_guard import closing, scan

PART_OF = re.compile(r"^part\s+of\b", re.M)


# --- coverage ----------------------------------------------------------------------

# What a coverage run records nothing for. All else, known or not, counts as code that
# can run.
NOTHING_TO_RUN = re.compile(r"(?:import|export|library|part|typedef|const)\b")
TYPE = re.compile(
    r"(?:(?:abstract|base|final|interface|sealed)\s+)*(?:mixin|class|enum|extension)\b"
)
EXTENSION_TYPE = re.compile(r"extension\s+type\b")
TYPE_NAME = re.compile(r"\b(?:class|enum)\s+(\w+)")
ANNOTATIONS = re.compile(r"^(?:@[\w.]+(?:\(\))?\s*)+")


def _declarations(code: str) -> Iterator[tuple[str, str | None]]:
    """Each declaration in a file or in the braces of a type, the code being without
    comments and texts: its words, with nothing left between brackets, and what is in the
    braces it ends with, None without them."""
    words, at = "", 0
    while at < len(code):
        char = code[at]
        end = closing(code, at) if char in "([{" else at
        if char == ";" or (char == "{" and "=" not in words):
            yield ANNOTATIONS.sub("", words.strip()), code[at + 1 : end] if char == "{" else None
            words = ""
        elif char in "([":
            words += "()" if char == "(" else "[]"
        elif char != "{":
            words += char
        at = end + 1
    if words.strip():
        yield ANNOTATIONS.sub("", words.strip()), None


def _is_declared_only(words: str, body: str | None) -> bool:
    """Whether a declaration at the top of a file holds nothing that can run."""
    if NOTHING_TO_RUN.match(words):
        return True
    if not TYPE.match(words) or EXTENSION_TYPE.match(words):
        return False
    if body is None:  # `class A = B with C;`
        return True
    name = TYPE_NAME.search(words)
    is_enum = re.match(r"enum\b", words) is not None
    members = list(_declarations(body))
    # an enum begins with its values, which are constants
    return all(
        _is_member_declared_only(member, inner, name.group(1) if name else "", is_enum)
        for member, inner in (members[1:] if is_enum else members)
    )


def _is_member_declared_only(words: str, body: str | None, type_name: str, is_enum: bool) -> bool:
    if body is not None:
        return False
    # only the compiler runs the constructor of an enum
    if re.match(r"static\s+const\b", words) or (is_enum and re.match(r"const\b", words)):
        return True
    constructor = rf"(?:const\s+)?{type_name}\s*(?:\.\s*\w+\s*)?\("
    if type_name and re.match(constructor, words):
        return False
    return "=" not in words and "external" not in words.split()


def holds_only_declarations(text: str) -> bool:
    """Whether a Dart file holds no code that can run, so that a coverage run records
    nothing for it, even when a test loaded it."""
    code = "\n".join(scan(text, "dart").bare)
    return all(_is_declared_only(words, body) for words, body in _declarations(code))


def library_files(front: Path) -> list[str]:
    """Every library in lib/, from frontend/: generated and part files are not one."""
    found = sorted(p.relative_to(front).as_posix() for p in (front / "lib").rglob("*.dart"))
    return [
        f
        for f in found
        if not f.endswith(".g.dart") and not PART_OF.search((front / f).read_text(errors="replace"))
    ]


def cmd_coverage_imports(session: Session, _args: argparse.Namespace) -> None:
    """A coverage run records only what a test loaded, so without this test a file no
    test imports would be absent from lcov.info instead of uncovered."""
    imports = [
        f"import 'package:frontend/{path[len('lib/') :]}' as lib_{i};"
        for i, path in enumerate(library_files(session.front))
    ]
    # analysis_options.yaml excludes test_shards/, so the unused imports pass
    lines = [
        "// Written by tools/check.py coverage-imports; not committed.",
        "import 'package:flutter_test/flutter_test.dart';",
        *imports,
        "",
        "void main() {",
        "  test('every library in lib/ loads', () {});",
        "}",
    ]
    out = session.front / "test_shards" / "coverage_imports_test.dart"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text("".join(f"{line}\n" for line in lines))


def git_paths(root: Path, lcov: Path) -> set[str]:
    """Rewrites lcov.info's SF: paths as git names them (frontend/lib/...) and returns
    them. A second run changes nothing."""
    real_root = os.path.realpath(root)
    lines = lcov.read_text().splitlines()
    names: set[str] = set()
    for i, line in enumerate(lines):
        if not line.startswith("SF:"):
            continue
        path = line[len("SF:") :]
        if os.path.isabs(path):
            path = "".join(inside(real_root, path)) or path
        elif path.startswith("lib/"):
            path = "frontend/" + path
        names.add(path)
        lines[i] = "SF:" + path
    lcov.write_text("".join(f"{line}\n" for line in lines))
    return names


def cmd_coverage_assert(session: Session, args: argparse.Namespace) -> None:
    root = session.root
    lcov = session.front / "coverage" / "lcov.info"
    if not lcov.is_file():
        session.problem("frontend/coverage/lcov.info is missing; run flutter test --coverage first")
        return
    recorded = git_paths(root, lcov)
    unrecorded = [
        f
        for f in present(root, changed(root, args.base))
        if f.startswith("frontend/lib/")
        and f.endswith(".dart")
        and not f.endswith(".g.dart")
        and f not in recorded
        and not holds_only_declarations((root / f).read_text(errors="replace"))
    ]
    if unrecorded:
        session.problem("these changed files have no record in coverage/lcov.info:", unrecorded)

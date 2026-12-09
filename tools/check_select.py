"""The app's Dart files and the tests that belong to a change."""

from __future__ import annotations

from collections.abc import Sequence
from pathlib import Path
from typing import NamedTuple


def dart_files(files: Sequence[str]) -> list[str]:
    """The app's hand-written Dart files, from frontend/."""
    return [
        f[len("frontend/") :]
        for f in files
        if f.startswith("frontend/") and f.endswith(".dart") and not f.endswith(".g.dart")
    ]


# --- test selection ----------------------------------------------------------------


class Selection(NamedTuple):
    """The test files for a change, from the side's folder; whether the change needs
    that whole suite instead; and the changed files no test is named after."""

    tests: list[str]
    full: bool
    untested: list[str]


def python_test(path: str) -> bool:
    name = Path(path).name
    return path.startswith("tests/") and (
        (name.startswith("test_") and name.endswith(".py")) or name.endswith("_test.py")
    )


def python_selection(root: Path, files: Sequence[str]) -> Selection:
    """The changed server tests, and test_<stem>.py or test_<stem>_*.py for every
    other changed Python file."""
    back = root / "backend"
    ours = [f[len("backend/") :] for f in files if f.startswith("backend/")]
    if any(
        f in ("pyproject.toml", "uv.lock")
        or Path(f).name == "conftest.py"
        or (f.startswith("tests/") and not f.endswith(".py"))
        for f in ours
    ):
        return Selection([], True, [])
    found = (p.relative_to(back).as_posix() for p in (back / "tests").rglob("*.py"))
    tests = [t for t in found if python_test(t)]
    chosen = {t for t in tests if t in ours}
    untested: list[str] = []
    for source in ours:
        stem = Path(source).stem
        if not source.endswith(".py") or python_test(source) or stem == "__init__":
            continue
        named = [
            t
            for t in tests
            if Path(t).name == f"test_{stem}.py" or Path(t).name.startswith(f"test_{stem}_")
        ]
        chosen.update(named)
        if not named:
            untested.append(f"backend/{source}")
    return Selection(sorted(chosen), False, untested)


def dart_selection(root: Path, files: Sequence[str]) -> Selection:
    """The changed app tests, and <stem>_test.dart for every other changed Dart file.
    The architecture tests read lib/ from disk and the database tests hold the schema
    checks, so a change there adds them."""
    front = root / "frontend"
    ours = [f[len("frontend/") :] for f in files if f.startswith("frontend/")]
    if any(
        f in ("pubspec.yaml", "pubspec.lock", "build.yaml")
        or Path(f).name == "flutter_test_config.dart"
        or (f.startswith("test/") and not f.endswith(".dart"))
        for f in ours
    ):
        return Selection([], True, [])
    tests = [p.relative_to(front).as_posix() for p in (front / "test").rglob("*_test.dart")]
    chosen = {t for t in tests if t in ours}
    database: set[str] = set()
    if any(f.startswith("lib/") for f in ours):
        chosen.update(t for t in tests if t.startswith("test/architecture/"))
    if any(f.startswith("lib/database/") for f in ours):
        database = {t for t in tests if t.startswith("test/database/")}
        chosen.update(database)
    untested: list[str] = []
    for source in dart_files(files):
        if source.startswith("test/") and source.endswith("_test.dart"):
            continue
        named = [t for t in tests if Path(t).name == f"{Path(source).stem}_test.dart"]
        chosen.update(named)
        if not named and not (database and source.startswith("lib/database/")):
            untested.append(f"frontend/{source}")
    return Selection(sorted(chosen), False, untested)

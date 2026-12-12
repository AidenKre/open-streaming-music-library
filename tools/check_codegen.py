"""The app's generated Dart code: when it is stale, building it, and its lock."""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import os
import re
import sys
import time
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

from tools.check_session import OUT_OF_TIME, OUT_OF_TIME_LINE, USAGE, Session, Stop

# What build_runner builds from, in frontend/, besides the sources below: the
# builder's settings and the package versions. A missing file counts as an input too;
# a folder ends in "/".
CODEGEN_INPUTS = (
    "lib/database/",
    "build.yaml",
    "pubspec.yaml",
    "pubspec.lock",
    "pubspec_overrides.yaml",
    "analysis_options.yaml",
    # the folders build.yaml names for drift's schema files and migration tests
    "drift_schemas/",
    "test/drift/",
)
GENERATED = "lib/database/database.g.dart"
STAMP = ".dart_tool/osml-codegen-stamp"
CODEGEN_LOCK = ".dart_tool/osml-codegen.lock"
LOCK_POLL = 0.2
# Bumped when what the CI cache key covers changes.
KEY_FORMAT = "1"

# A library drift generates code for, and every library it reaches through import,
# export and part directives, conditional ones included, is an input. A directive
# this cannot read makes every source file an input.
DRIFT_SOURCE = re.compile(
    r"""\bDrift(?:Database|Accessor)\b|^\s*part\s+r?['"][^'"\n]+\.g\.dart['"]""", re.MULTILINE
)
DRIFT_FILES = (".drift", ".moor")
SKIPPED_DIRS = frozenset({"build", "coverage", "test_shards", "Pods", "ephemeral"})
DIRECTIVE_START = re.compile(r"^\s*(?:import|export|part)\b(?!\s+of\b)", re.MULTILINE)
DIRECTIVE = re.compile(
    r"""^\s*(?:import|export|part)\s+r?(['"])([^'"\n]+)\1"""
    r"""((?:\s+if\s*\([^)]*\)\s*r?(['"])[^'"\n]+\4)*)""",
    re.MULTILINE,
)
CONDITIONAL_URI = re.compile(r"""\bif\s*\([^)]*\)\s*r?(['"])([^'"\n]+)\1""")
PACKAGE_NAME = re.compile(r"^name:\s*([A-Za-z0-9_]+)\s*$", re.MULTILINE)
# Pub sources whose content pubspec.lock does not pin.
UNPINNED_SOURCE = re.compile(r"^\s*source:\s*path\s*$", re.MULTILINE)


# --- generated Dart code -----------------------------------------------------------


class Unreadable(Exception):
    """A source the input search cannot follow."""


def _sources(front: Path) -> list[Path]:
    """The package's Dart and drift files, without generated code and what tools and
    builds write."""
    found: list[Path] = []
    for folder, dirs, files in os.walk(front):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d not in SKIPPED_DIRS]
        for name in files:
            if name.endswith(".g.dart"):
                continue
            if name.endswith(".dart") or name.endswith(DRIFT_FILES):
                found.append(Path(folder, name))
    return sorted(found)


def _references(path: Path, text: str, front: Path, package: str) -> list[Path]:
    starts = len(DIRECTIVE_START.findall(text))
    directives = DIRECTIVE.findall(text)
    if len(directives) != starts:
        raise Unreadable(path.relative_to(front).as_posix())
    uris: list[str] = []
    for _quote, uri, conditions, _cond_quote in directives:
        uris.append(uri)
        uris.extend(found for _q, found in CONDITIONAL_URI.findall(conditions))
    own = f"package:{package}/"
    refs: list[Path] = []
    for uri in uris:
        if uri.startswith(own):
            refs.append(front / "lib" / uri[len(own) :])
        elif ":" not in uri:
            refs.append(path.parent / uri)
    return refs


def codegen_sources(front: Path) -> list[Path]:
    """Every source file build_runner's output can depend on: the libraries drift
    generates code for and all they reach, or every source when a file cannot be
    followed."""
    sources = _sources(front)
    try:
        pubspec = (front / "pubspec.yaml").read_text(encoding="utf-8")
        named = PACKAGE_NAME.search(pubspec)
        if not named:
            raise Unreadable("pubspec.yaml")
        texts = {path: path.read_text(encoding="utf-8") for path in sources}
        todo = [p for p, t in texts.items() if p.suffix in DRIFT_FILES or DRIFT_SOURCE.search(t)]
        reached: set[Path] = set()
        while todo:
            path = todo.pop()
            if path in reached:
                continue
            reached.add(path)
            text = texts.get(path)
            if text is None:
                continue
            refs = _references(path, text, front, named.group(1))
            todo.extend(Path(os.path.normpath(ref)) for ref in refs)
    except (Unreadable, OSError, UnicodeDecodeError):
        return sources
    return sorted(reached)


def _digest(front: Path, sources: list[Path], *extra: bytes) -> str:
    digest = hashlib.sha256()
    files: set[Path] = set(sources)
    for name in CODEGEN_INPUTS:
        base = front / name
        if name.endswith("/"):
            files.update(base.rglob("*"))
        else:
            files.add(base)
    for path in sorted(files):
        if path.is_dir() or path.name.endswith(".g.dart"):
            continue
        digest.update(os.path.relpath(path, front).replace(os.sep, "/").encode() + b"\0")
        digest.update(path.read_bytes() + b"\1" if path.is_file() else b"missing\2")
    for part in extra:
        digest.update(b"\3" + part)
    return digest.hexdigest()


def inputs_hash(front: Path) -> str:
    """A hash of every build_runner input, by path and content."""
    return _digest(front, codegen_sources(front))


def cache_key(front: Path, versions: str) -> str | None:
    """The CI cache key of the generated code: its inputs, and `versions`, the Flutter
    and Dart versions as `flutter --version --machine` prints them. None when a
    package comes from a folder, whose content no input pins."""
    lock = front / "pubspec.lock"
    if not lock.is_file() or UNPINNED_SOURCE.search(lock.read_text(encoding="utf-8")):
        return None
    return _digest(front, codegen_sources(front), KEY_FORMAT.encode(), versions.encode())


GENERATED_PART = re.compile(r"""^\s*part\s+r?(['"])([^'"\n]+\.g\.dart)\1""", re.MULTILINE)


def generated_files(front: Path) -> list[str]:
    """The generated parts the sources name, as paths from frontend/."""
    found = {GENERATED}
    for path in _sources(front):
        if path.suffix == ".dart":
            for _quote, name in GENERATED_PART.findall(path.read_text(encoding="utf-8")):
                part = Path(os.path.normpath(path.parent / name))
                found.add(part.relative_to(front).as_posix())
    return sorted(found)


def cmd_codegen_key(session: Session, args: argparse.Namespace) -> None:
    """Prints key=KEY (empty: do not cache) and paths=FILES, the generated files from
    the checkout's root, one a line, for a GitHub step's outputs."""
    versions = Path(args.versions).read_text(encoding="utf-8")
    if not versions.strip():
        raise Stop(USAGE, f"check: {args.versions} is empty")
    key = cache_key(session.front, versions)
    paths = "\n".join(f"frontend/{name}" for name in generated_files(session.front))
    sys.stdout.write(f"key={'codegen-' + key if key else ''}\npaths<<EOF\n{paths}\nEOF\n")


def codegen_stale(front: Path) -> bool:
    """Contents decide, not dates: a checkout or a branch switch sets those arbitrarily."""
    stamp = front / STAMP
    if not (front / GENERATED).is_file() or not stamp.is_file():
        return True
    return stamp.read_text().strip() != inputs_hash(front)


@contextmanager
def codegen_lock(session: Session, mode: int) -> Iterator[None]:
    """This checkout's lock: fcntl.LOCK_EX while build_runner writes the generated
    code, fcntl.LOCK_SH while a tool reads it."""
    path = session.front / CODEGEN_LOCK
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as lock:
        while True:
            try:
                fcntl.flock(lock, mode | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if session.deadline is not None and time.time() >= session.deadline:
                    raise Stop(OUT_OF_TIME, OUT_OF_TIME_LINE) from None
                time.sleep(LOCK_POLL)
        yield


def generate(session: Session) -> bool:
    """Fetches the packages if they never were, then runs build_runner if the generated
    code is stale. False when that could not be done."""
    front = session.front
    fetch = not (front / ".dart_tool/package_config.json").is_file()
    if not fetch and not codegen_stale(front):
        return True
    if not session.have("dart") or (fetch and not session.have("flutter")):
        return False
    with codegen_lock(session, fcntl.LOCK_EX):
        if fetch and not session.run("flutter pub get", ["flutter", "pub", "get"], front):
            return False
        # another run may have generated it while this one waited for the lock
        if not codegen_stale(front):
            return True
        stamp = front / STAMP
        # taken before the build, so an input edited during it leaves the code stale
        digest = inputs_hash(front)
        # a build that stops halfway must not look current
        stamp.unlink(missing_ok=True)
        build = ["dart", "run", "build_runner", "build", "--delete-conflicting-outputs"]
        if not session.run("build_runner", build, front):
            return False
        stamp.write_text(digest + "\n")
    return True


def generated_code_ready(session: Session, staged_only: bool, what: str) -> bool:
    """True when `what` can read the generated code, regenerating it if stale. A commit
    does not wait for that, so with staged_only the step is skipped with a note."""
    if not codegen_stale(session.front):
        return True
    if staged_only:
        session.say(
            f"check: the generated Dart code is stale, so {what} was skipped; "
            "`python3 tools/check.py codegen` regenerates it"
        )
        session.skipped = True
        return False
    return generate(session)

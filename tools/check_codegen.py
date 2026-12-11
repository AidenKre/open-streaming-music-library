"""The app's generated Dart code: when it is stale, building it, and its lock."""

from __future__ import annotations

import fcntl
import hashlib
import time
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

from tools.check_session import OUT_OF_TIME, OUT_OF_TIME_LINE, Session, Stop

# What build_runner builds from, in frontend/: the database library, the files it
# imports, and the builder's settings and versions.
CODEGEN_INPUTS = (
    "lib/database",
    "lib/models/dto/client_track_dto.dart",
    "lib/models/editable_fields.dart",
    "lib/services/local_resettable.dart",
    "build.yaml",
    "pubspec.lock",
)
GENERATED = "lib/database/database.g.dart"
STAMP = ".dart_tool/osml-codegen-stamp"
CODEGEN_LOCK = ".dart_tool/osml-codegen.lock"
LOCK_POLL = 0.2


# --- generated Dart code -----------------------------------------------------------


def inputs_hash(front: Path) -> str:
    """A hash of every build_runner input, by path and content."""
    digest = hashlib.sha256()
    for name in CODEGEN_INPUTS:
        base = front / name
        found = sorted(base.rglob("*")) if base.is_dir() else [base]
        for path in found:
            if path.is_file() and not path.name.endswith(".g.dart"):
                digest.update(path.relative_to(front).as_posix().encode() + b"\0")
                digest.update(path.read_bytes() + b"\0")
    return digest.hexdigest()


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

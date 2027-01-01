"""Per-user import folders.

``ImportDispatcher`` routes a file under ``USER_IMPORT_DIR/<folder>/`` to the
pipeline of the user whose ``library_folder`` matches ``<folder>``
(case-insensitively). The owner is fixed by which pipeline handles the file,
before any archive extraction. Disabled users' drops are still imported.
"""

import contextlib
import errno
import functools
import logging
import threading
from collections.abc import Callable
from pathlib import Path
from typing import Protocol

from app.core.disk_full import is_disk_full
from app.core.operator_log import operator_logger
from app.database import DatabaseError
from app.database.database import Database
from app.library_folders import FolderChoice, matching_import_dirs
from app.services.file_watcher import under_dot_folder
from app.services.import_outcome import ImportOutcome, tell_operator
from app.services.ingestion import IMPORTED_DIR_NAME, Ingestor
from app.services.organizer import Organizer
from app.services.waiting_work import RoomNeeded, WaitingWork

logger = logging.getLogger(__name__)


class _UserFolders(Protocol):
    def list_user_folders(self) -> list[dict]: ...


class _Executor(Protocol):
    def submit(self, fn: Callable[..., object], /, *args: object) -> object: ...


class _Watcher(Protocol):
    @property
    def executor(self) -> _Executor: ...

    def scan_existing(self, directory: Path | None = None) -> None: ...


def ensure_user_import_folder(user_import_dir: Path, folder: str) -> Path:
    """Return ``user_import_dir/<folder>``, creating it unless a directory
    matching ``folder`` by ``casefold()`` already exists (a pre-staged ``Sam/``
    serves user folder ``sam``)."""
    for entry in matching_import_dirs(user_import_dir, folder):
        if entry.is_dir():
            return entry
    target = user_import_dir / folder
    target.mkdir(parents=True, exist_ok=True)
    return target


def ensure_user_import_folders(user_import_dir: Path, users: list[dict]) -> list[dict]:
    """Make every live user's import folder. A folder that cannot be made is
    told to the operator and skipped, so one user never keeps the server down;
    the users whose failure is a full disk are returned, to be made once room
    returns."""
    disk_full = []
    for user in users:
        if user.get("deleting_at") is not None:
            continue
        try:
            ensure_user_import_folder(user_import_dir, user["library_folder"])
        except OSError as exc:
            operator_logger.warning(
                "The import folder of user %s could not be made (%s); files for that user"
                " are not imported until it exists.",
                user.get("id"),
                type(exc).__name__
                if exc.errno is None
                else errno.errorcode.get(exc.errno, type(exc).__name__),
            )
            if is_disk_full(exc):
                disk_full.append(user)
    return disk_full


# The operator's one line when a user's import folder waits for room.
_FOLDER_WAITS_LINE = (
    "The import folder %s could not be made now (the disk is full); it is tried again later."
)


def prepare_signup_import_folder(
    user_import_dir: Path,
    folder_choice: FolderChoice,
    watcher: _Watcher | None,
    *,
    owner_id: int,
    database: Database,
    waiting_work: WaitingWork,
    floor: int,
) -> None:
    """At signup: create the user's import folder (or adopt the pre-staged
    one), then scan it. The account already exists, so failures are logged
    and swallowed; a full disk (given the user watcher) makes the setup wait
    for ``floor`` bytes free on the user import tree (see ``_prepare_again``)."""
    try:
        folder = folder_choice.adopted_import_dir
        if folder is None:
            folder = ensure_user_import_folder(user_import_dir, folder_choice.folder)
        if watcher is not None:
            _scan_later(watcher, folder, folder_choice.folder)
    except OSError as exc:
        if _waits_for_room(
            exc,
            user_import_dir,
            folder_choice.folder,
            watcher,
            owner_id,
            database,
            waiting_work,
            floor,
        ):
            return
        logger.exception("could not prepare import folder for %s", folder_choice.folder)
    waiting_work.forget(("signup import folder", owner_id), folder_choice.folder)


def _waits_for_room(
    exc: OSError,
    user_import_dir: Path,
    folder: str,
    watcher: _Watcher | None,
    owner_id: int,
    database: Database,
    waiting_work: WaitingWork,
    floor: int,
) -> bool:
    """For a full disk, the setup waits on the list, whose hand-back submits
    ``_prepare_again`` to the user watcher's executor (a restart forgets it: the
    start-up folder creation and scan do the same work). Whether it waits."""
    if watcher is None or not is_disk_full(exc):
        return False
    waiting_work.wait(
        ("signup import folder", owner_id),
        folder,
        _FOLDER_WAITS_LINE % folder,
        functools.partial(
            watcher.executor.submit,
            _prepare_again,
            user_import_dir,
            folder,
            watcher,
            owner_id,
            database,
            waiting_work,
            floor,
        ),
        room=RoomNeeded(user_import_dir, 0, floor),
    )
    return True


def _scan_later(watcher: _Watcher, folder: Path, name: str) -> None:
    """Hand the walk of the folder to the watcher's executor, so the sign-up
    answers at once however many files were pre-staged. An executor already shut
    down skips it: the start-up scan and the minutely look take the folder up."""

    def scan() -> None:
        try:
            watcher.scan_existing(folder)
        except Exception:
            logger.exception("could not prepare import folder for %s", name)

    with contextlib.suppress(RuntimeError):
        watcher.executor.submit(scan)


def _still_owns(database: Database, owner_id: int, folder: str) -> bool:
    user = database.get_user(owner_id)
    return user is not None and user.get("deleting_at") is None and user["library_folder"] == folder


def _prepare_again(
    user_import_dir: Path,
    folder: str,
    watcher: _Watcher,
    owner_id: int,
    database: Database,
    waiting_work: WaitingWork,
    floor: int,
) -> None:
    """What the list hands back, on the user watcher's executor (never on the
    list's thread): the setup again, only for the same owner, still live and
    still owning ``folder``, checked before and after the folder is made; else
    it ends, and a folder this run made and still empty is removed again. A
    failure that is not the disk's waits for the next look."""
    key = ("signup import folder", owner_id)
    try:
        if not _still_owns(database, owner_id, folder):
            waiting_work.forget(key, folder)
            return
        try:
            target = user_import_dir / folder
            existed = target.is_dir()
            made = ensure_user_import_folder(user_import_dir, folder)
            if not _still_owns(database, owner_id, folder):
                if made == target and not existed:
                    with contextlib.suppress(OSError):  # only an empty one is removed
                        made.rmdir()
                waiting_work.forget(key, folder)
                return
            watcher.scan_existing(made)  # already on the watcher's executor
        except OSError as exc:
            if _waits_for_room(
                exc, user_import_dir, folder, watcher, owner_id, database, waiting_work, floor
            ):
                return
            logger.exception("could not prepare import folder for %s", folder)
        waiting_work.forget(key, folder)
    except Exception:
        logger.exception("could not prepare import folder for %s", folder)
        waiting_work.again(key, folder)


# How many misplaced folders one run names to the operator; past it, none more.
WARNED_FOLDERS_MAX = 1024

_ROOT_FILES_LINE = (
    "Files placed directly in the folder of the users' import folders are not imported:"
    " each user's files go in that user's own folder inside it."
)
_UNKNOWN_FOLDER_LINE = (
    "The folder %s in the folder of the users' import folders belongs to no user, so its"
    " files are not imported; `python -m app.cli users list` shows each user's folder."
)
_DELETING_USER_LINE = (
    "Files in the import folder of user %s are not imported: that user is being deleted."
)


class ImportDispatcher:
    def __init__(
        self,
        *,
        user_import_dir: Path,
        database: _UserFolders,
        make_pipeline: Callable[[dict], tuple[Organizer, Ingestor]],
    ) -> None:
        self.user_import_dir = Path(user_import_dir)
        self.database = database
        self.make_pipeline = make_pipeline
        self._pipelines: dict[int, tuple[Organizer, Ingestor]] = {}
        self._lock = threading.Lock()
        self._warned: set[tuple[str | int, ...]] = set()

    def _warn_once(self, key: tuple[str | int, ...], fmt: str, *args: object) -> None:
        """One operator WARNING per ``key`` per run (the per-file INFO stays)."""
        with self._lock:
            if key in self._warned or len(self._warned) >= WARNED_FOLDERS_MAX:
                return
            self._warned.add(key)
        operator_logger.warning(fmt, *args)

    def _relative(self, path: Path) -> Path | None:
        try:
            return path.relative_to(self.user_import_dir)
        except ValueError:
            pass
        try:
            return path.resolve().relative_to(self.user_import_dir.resolve())
        except ValueError:
            return None

    def pipeline_for(self, user: dict) -> tuple[Organizer, Ingestor]:
        """The owner's (organizer, ingestor): built at most once, then cached."""
        with self._lock:
            pipeline = self._pipelines.get(user["id"])
            if pipeline is None:
                pipeline = self.make_pipeline(user)
                self._pipelines[user["id"]] = pipeline
            return pipeline

    def ingest_for(self, user: dict, path: Path, *, imported_dir: Path) -> ImportOutcome:
        """``path`` through ``user``'s pipeline. The pipeline is asked for at each file, so a
        library folder that cannot be used fails that file alone."""
        _, ingestor = self.pipeline_for(user)
        return ingestor.ingest(path, imported_dir=imported_dir)

    def owned_folders(self) -> set[str] | None:
        """The case-folded folder of every user (one being deleted too: ``dispatch`` drops
        its paths), or None when the list cannot be read now."""
        try:
            return {u["library_folder"].casefold() for u in self.database.list_user_folders()}
        except DatabaseError:
            return None

    def dispatch(self, path: Path | str) -> ImportOutcome | None:
        """What ``ingestor.ingest`` answered; DATABASE_ERROR when the owner list
        cannot be read; None for a path ignored here."""
        path = Path(path)
        rel = self._relative(path)
        if rel is None:
            logger.info("Ignoring %s: not under %s", path, self.user_import_dir)
            return None
        if len(rel.parts) < 2:
            logger.info(
                "Ignoring %s: files directly in the user import root are ignored",
                path,
            )
            self._warn_once(("root",), _ROOT_FILES_LINE)
            return None

        if under_dot_folder(self.user_import_dir / rel, self.user_import_dir):
            logger.info("Ignoring %s: under a dot-folder", path)
            return None

        folder = rel.parts[0].casefold()
        try:
            users = self.database.list_user_folders()
        except DatabaseError:
            tell_operator(
                "A file in a user import folder was not imported now (%s); "
                "it is tried again later.",
                ImportOutcome.DATABASE_ERROR.value,
                promise=True,
            )
            return ImportOutcome.DATABASE_ERROR
        user = next(
            (u for u in users if u["library_folder"].casefold() == folder),
            None,
        )
        if user is None:
            logger.info("Ignoring %s: no user owns folder %r", path, rel.parts[0])
            self._warn_once(("unknown", rel.parts[0]), _UNKNOWN_FOLDER_LINE, rel.parts[0])
            return None

        if user.get("deleting_at") is not None:
            logger.info(
                "Ignoring %s: user folder %s is being deleted", path, user["library_folder"]
            )
            self._warn_once(("deleting", user["id"]), _DELETING_USER_LINE, user["id"])
            return None

        imported_dir = self.user_import_dir / rel.parts[0] / IMPORTED_DIR_NAME
        return self.ingest_for(user, path, imported_dir=imported_dir)

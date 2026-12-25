"""Upload commit recovery at restart."""

import errno
import json
import logging
import os
import stat
import time
from collections.abc import Callable
from pathlib import Path
from typing import TYPE_CHECKING, Protocol

from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.core.owner import ANY_OWNER
from app.database import Database
from app.services import audio_identity, metadata, organizer, upload_placement
from app.services.ffmpeg_runner import ToolLane, ToolOptions
from app.services.identity_reasons import is_content_failure, is_stored_data_failure
from app.services.media_input import item_demuxer
from app.services.path_sanitize import PathEscapesRoot, assert_within
from app.services.upload_receipt import (
    ReceiptFiles,
    owner_dir,
    release_staged_source,
    remove_verified,
)

if TYPE_CHECKING:
    from app.services.cover_art_manager import CoverArtAddResult

log = logging.getLogger(__name__)

type _Exact = audio_identity.ExactAudioHash | audio_identity.ExactUnavailable
type _ComputeExact = Callable[..., _Exact]
type _ExtractArt = Callable[..., bytes | None]


class CoverArt(Protocol):
    """What upload recovery and publishing ask of the cover art manager."""

    def add_album_art_with_status(
        self, image_bytes: bytes, /, *, owner_id: int
    ) -> "CoverArtAddResult": ...
    def release_if_unreferenced(self, cover_art_id: int, /) -> bool: ...
    def release_for_commit(
        self, cover_art_id: int, /, *, owner_id: int, operation_uuid: str
    ) -> bool: ...


class _Publisher(Protocol):
    def __call__(self, prepared: dict, /) -> str: ...
    def fail_recovered(self, prepared: dict, /) -> str: ...


# What the publisher's answer means for the user's file, in the operator's words.
_OUTCOME_WORDS = {
    "imported": "imported",
    "duplicate_conflict": "held for the user's choice as a possible duplicate",
    "duplicate": "skipped, the same audio is already in the library",
    "failed": "not imported; the user sees why in the upload",
    "error": "not finished; it is checked again at the next start",
}
_ERRNO_BY_NAME = {name: code for code, name in errno.errorcode.items()}


def _errno_words(reason: str | None) -> str | None:
    """An errno name (``EACCES``) as the system's own text,
    ``file_changed`` in words; any other reason as it is."""
    if reason == "file_changed":
        return "its library file changed during the check"
    code = None if reason is None else _ERRNO_BY_NAME.get(reason)
    return os.strerror(code) if code is not None else reason


def _failure_words(e: Exception) -> str:
    """Why a check did not finish: the system's error text for an OSError, else a fixed phrase."""
    if isinstance(e, OSError) and e.errno:
        return os.strerror(e.errno)
    return "the check did not finish"


def reconcile_upload_commits(
    database: Database,
    *,
    publisher: _Publisher,
    uploads_root: Path,
    music_library_dir: Path,
    cover_art: CoverArt,
    compute_exact: _ComputeExact | None = None,
    extract_art: _ExtractArt | None = None,
) -> int:
    """Startup: resume every ``prepared`` or ``moved`` commit journal a dead
    process left, across owners, through the publisher. ``committing`` journals
    are left to the commit worker, which re-claims dead leases. One row's
    failure is logged and the rest still run. Returns the rows handed over."""
    for row in database.list_upload_commit_journals_to_resume(("committing",)):
        if row["cover_art_id"] is None:
            try:
                _adopt_art(
                    database,
                    row,
                    uploads_root,
                    cover_art,
                    extract_art or metadata.extract_cover_art_bytes,
                )
            # Reason: Failed art recovery is logged; the commit worker resumes it.
            except Exception as e:  # noqa: BLE001
                log.warning("upload commit art recovery failed: %s", type(e).__name__)
    # Read first: a journal this pass fails is cleaned by the next one.
    finished = database.list_finished_upload_commit_journals()
    handed = 0
    compute = compute_exact or audio_identity.compute_exact
    for row in database.list_upload_commit_journals_to_resume():
        handed += 1
        try:
            try:
                audio = _AudioProof.for_row(database, row, compute)
            # Reason: A failed look-up of the item's stored data leaves the audio proof unknown.
            except Exception as e:  # noqa: BLE001
                audio, valid, why = None, None, _failure_words(e)
            else:
                try:
                    # Reason: The row is replaced by its advanced state for the rest of this
                    # iteration.
                    row = advance_if_placed(  # noqa: PLW2901
                        database,
                        row,
                        uploads_root=uploads_root,
                        music_library_dir=music_library_dir,
                        audio=audio,
                    )
                    if audio is not None and audio.matched and row["state"] == "moved":
                        valid, why = True, None  # that decode was the check: one decode at restart
                    else:
                        audio = None
                        valid, why = _valid(database, row, compute, uploads_root, music_library_dir)
                except OSError as e:  # the placement proof could not examine the final name
                    valid, why = (
                        None,
                        (_errno_words(getattr(e, "reason", None)) or _failure_words(e)),
                    )
            if valid is None:
                # Unknown (the tool or the run failed) is never "different": the
                # journal and every file stay as they are for the next start.
                operator_logger.warning(
                    "An upload commit of user %s could not be checked (%s); it is"
                    " left as it is and checked again at the next start.",
                    row["owner_id"],
                    why,
                )
            elif valid:
                outcome = publisher(row)
                if audio is not None:
                    operator_logger.warning(
                        "An upload of user %s interrupted by a crash was recognised at"
                        " start-up by its library file's name and audio: %s.",
                        row["owner_id"],
                        _OUTCOME_WORDS.get(outcome, outcome),
                    )
            else:
                publisher.fail_recovered(row)
        # Reason: One journal's failed recovery must not stop the start-up pass.
        except Exception as e:  # noqa: BLE001
            log.warning("upload commit recovery failed: %s", type(e).__name__)
    for row in finished:
        try:
            clean_finished_journal(
                database,
                row,
                uploads_root=uploads_root,
                music_library_dir=music_library_dir,
                cover_art=cover_art,
            )
        # Reason: A journal not cleaned is cleaned by the next pass.
        except Exception as e:  # noqa: BLE001
            log.warning("upload commit clean-up failed: %s", type(e).__name__)
    return handed


def clean_finished_journal(
    database: Database,
    row: dict,
    *,
    uploads_root: Path,
    music_library_dir: Path,
    cover_art: CoverArt | None,
    clock: Callable[[], float] = time.time,
) -> bool:
    """Finish what a finished (imported, duplicate_conflict, failed) commit journal
    left behind, then delete the journal row (the receipt stays). Every removal
    is proven the operation's own first. True when the row was deleted; False
    keeps it for the next pass, also when a folder that held its files is not
    there: the disk may not be mounted."""
    owner = row["owner_id"]
    op = row["operation_uuid"]
    state = row["state"]
    if state not in ("imported", "duplicate_conflict", "failed"):
        return False
    stage = owner_dir(uploads_root, owner)
    if not os.path.isdir(stage):
        return False
    files = ReceiptFiles()
    clean = True
    if row.get("work_path"):
        work = Path(row["work_path"])
        try:
            assert_within(work, stage)
        except ValueError:
            return False  # not ours: never removed; the row and its reservation stay
        if not remove_verified(files, work):
            clean = False
    if clean:
        database.release_upload_work(owner_id=owner, operation_uuid=op)
    else:
        return False
    if state == "imported":
        clean = _release_source(database, row, stage, files, clock)
        if clean and row["cover_art_created"] == 1 and row["cover_art_id"] is not None:
            # Art the published track uses is refused; a rerun that found none leaks it.
            not_none(cover_art, "the cover art").release_if_unreferenced(row["cover_art_id"])
    # What is left lies in the library: a folder the server refuses keeps the row.
    try:
        root = upload_placement.owner_library_root(music_library_dir, database.get_user(owner))
    except PathEscapesRoot as e:
        log.warning("finished upload journal kept: %s", type(e).__name__)
        return False
    if state != "imported":
        clean = _remove_placed_final(database, row, root, files)
        if row["cover_art_created"] == 1 and row["cover_art_id"] is not None:
            # refusing is final
            not_none(cover_art, "the cover art").release_if_unreferenced(row["cover_art_id"])
    # A fallback's leftovers (temp, then placement record) go before the row.
    if not clean or not upload_placement.clear_leftovers(
        row, uploads_root=uploads_root, library_root=root
    ):
        return False
    return database.delete_finished_upload_commit_journal(
        owner_id=owner, operation_uuid=op, state=state
    )


def _release_source(
    database: Database, row: dict, stage: Path, files: ReceiptFiles, clock: Callable[[], float]
) -> bool:
    """The staged source goes only while the imported item still records it."""
    owner = row["owner_id"]
    recorded = database.get_upload_item_source_path(row["item_uuid"], owner_id=owner)
    item = database.get_upload_item(row["item_uuid"], owner_id=owner)
    if (
        recorded is None
        or recorded != row["source_path"]
        or item is None
        or item["state"] != "imported"
    ):
        return True  # not ours any more
    released = release_staged_source(
        database,
        item_uuid=row["item_uuid"],
        path=Path(recorded),
        files=files,
        within=stage,
        now=int(clock()),
        from_states=("imported",),
        owner_id=owner,
        remove=remove_verified,
    )
    return released is not None  # None: the file is not known to be gone


def _remove_placed_final(database: Database, row: dict, root: Path, files: ReceiptFiles) -> bool:
    """``final_path`` is set only when this operation placed it; it goes unless a
    track of any owner names it. ``root`` is the owner's library root."""
    if not row.get("final_path"):
        return True
    final = Path(row["final_path"])
    upload_placement.assert_final_within(final, root)
    if database.track_path_in_use(str(final), owner_id=ANY_OWNER):
        return True
    if not os.path.isdir(root) or not remove_verified(files, final):
        return False
    organizer.prune_empty_dirs(final.parent, root)
    return True


def _folders_are_there(
    database: Database, row: dict, uploads_root: Path, music_library_dir: Path
) -> bool:
    """Is every folder there that can hold the file the publisher would publish?
    A prepared row's file may already lie in the library: a crash can come between
    its move and the journal's. A library folder may be a link."""
    owner = row["owner_id"]
    user = not_none(database.get_user(owner), "the user")
    if not os.path.isdir(music_library_dir / user["library_folder"]):
        return False
    return row["state"] == "moved" or os.path.isdir(owner_dir(uploads_root, owner))


def _valid(
    database: Database,
    row: dict,
    compute_exact: _ComputeExact,
    uploads_root: Path,
    music_library_dir: Path,
) -> tuple[bool | None, str | None]:
    """``(verdict, reason)``. The file the publisher would publish (work when
    prepared, final when moved) is a non-empty regular file and, with a current
    verified digest, still hashes to it. False: missing, empty, not regular, or a
    digest that differs or cannot be computed because of the file's content, or the
    journal's own stored data is deterministically unusable (a parse error on values
    already read: ``is_stored_data_failure``). None:
    the check did not finish (an exception, or the tool or the run failed), or
    the file is missing and so is a folder that can hold it (a disk that may not be mounted):
    unknown, not different; the caller leaves everything untouched. ``reason``
    says why for None (a fixed reason or the system's error text), never a path."""
    try:
        path = Path(row["work_path"] if row["state"] == "prepared" else row["final_path"])
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode) or st.st_size <= 0:
            return False, None
        checked = row["digest_check"] in _DIGEST_CHECKED and row["exact_state"] == "current"
        try:
            codec, expected = _stored_facts(row, checked)
        except Exception as e:
            if not is_stored_data_failure(e):
                raise
            log.warning("upload commit journal data unusable: %s", type(e).__name__)
            return False, None
        if checked:
            with open(path, "rb") as f:  # a file that cannot be opened is unknown, not damaged
                f.read(1)
            # The staged bytes open only their input; an unknown container keeps the plain call.
            demuxer = item_demuxer(database, row["owner_id"], row["item_uuid"])
            return _digest_verdict(compute_exact, path, codec, expected, demuxer)
        return True, None
    except (FileNotFoundError, NotADirectoryError):
        if _folders_are_there(database, row, uploads_root, music_library_dir):
            return False, None
        return None, "a folder that can hold its file is not there"
    # Reason: A check that did not finish proves nothing: unknown, never invalid.
    except Exception as e:  # noqa: BLE001
        # A check that did not finish proves nothing: unknown, never invalid.
        log.warning("upload commit validation failed: %s", type(e).__name__)
        return None, _failure_words(e)


def _stored_facts(row: dict, checked: bool) -> tuple[str, _Exact | None]:
    """The journal's own stored data: ``(codec, expected digest or None)``."""
    codec = json.loads(row["final_metadata"])["codec"]
    if not isinstance(codec, str):
        raise TypeError("stored codec is not a str")
    return codec, (audio_identity.identity_from_columns(row).exact if checked else None)


_DIGEST_CHECKED = ("verified", "computed", "changed")


def _digest_verdict(
    compute_exact: _ComputeExact,
    path: Path,
    codec: str,
    expected: _Exact | None,
    demuxer: str | None,
) -> tuple[bool, None] | tuple[None, str]:
    """Decode ``path`` (low priority, the item's demuxer forced when known) and
    compare with the stored exact hash: ``(verdict, reason)`` as in ``_valid``.
    ``unsupported`` (answered from the codec hint alone) and a content failure
    are False; any other failure is unknown (None) with its reason."""
    computed = compute_exact(
        path,
        codec,
        options=ToolOptions(
            low_priority=True,
            input_format=demuxer,
            held=ToolLane.STARTUP,
        ),
    )
    if isinstance(computed, audio_identity.ExactUnavailable):
        if computed.state == "unsupported" or is_content_failure(computed.reason):
            return False, None
        return None, computed.reason or "unknown"
    return audio_identity.exact_match(computed, expected), None


class _AudioProof:
    """Startup's third placement proof for one row: the final's decoded audio
    equals the journaled digest of the prepared work file. ``matched`` says it
    proved the final. Built only when the stored digest describes the work file
    (checked, current, usable) and the item's demuxer is known."""

    def __init__(
        self, compute_exact: _ComputeExact, codec: str, expected: _Exact, demuxer: str
    ) -> None:
        self._args = (codec, expected, demuxer)
        self._compute_exact = compute_exact
        self.matched = False

    @classmethod
    def for_row(
        cls, database: Database, row: dict, compute_exact: _ComputeExact
    ) -> "_AudioProof | None":
        if (
            row["state"] != "prepared"
            or row["digest_check"] not in _DIGEST_CHECKED
            or row["exact_state"] != "current"
        ):
            return None
        try:
            codec, expected = _stored_facts(row, True)
        # Reason: Unusable stored data of any kind leaves the verdict to the full check.
        except Exception:  # noqa: BLE001
            return None
        demuxer = item_demuxer(database, row["owner_id"], row["item_uuid"])
        if expected is None or demuxer is None:
            return None  # an unknown container is never decoded here
        return cls(compute_exact, codec, expected, demuxer)

    def __call__(self, final: Path) -> bool:
        codec, expected, demuxer = self._args
        try:
            answer = _digest_verdict(self._compute_exact, final, codec, expected, demuxer)
        except Exception as e:  # a check that did not finish proves nothing
            raise upload_placement.AudioUnknown(_failure_words(e)) from e
        if answer[0] is None:
            raise upload_placement.AudioUnknown(answer[1])
        self.matched = answer[0]
        return answer[0]


def _adopt_art(
    database: Database, row: dict, uploads_root: Path, cover_art: CoverArt, extract_art: _ExtractArt
) -> None:
    """A crash after the art was registered and before it was journaled: resolve
    it again from the work copy; it is this operation's only when nothing else
    references it (the database checks that in the journaling transaction)."""
    if not row.get("work_path"):
        return
    work = Path(row["work_path"])
    assert_within(work, owner_dir(uploads_root, row["owner_id"]))
    if os.path.islink(work) or not os.path.isfile(work):  # none yet: nothing registered
        return
    demuxer = item_demuxer(database, row["owner_id"], row["item_uuid"])
    try:
        data = extract_art(work, **({} if demuxer is None else {"input_format": demuxer}))
    except metadata.CoverArtTooLarge:
        return
    if not data:
        return
    try:
        result = cover_art.add_album_art_with_status(data, owner_id=row["owner_id"])
    except ValueError:
        return
    try:
        database.adopt_upload_commit_art(
            owner_id=row["owner_id"],
            operation_uuid=row["operation_uuid"],
            cover_art_id=result.cover_art_id,
            now=int(time.time()),
        )
    except Exception:
        if result.was_created:  # nothing names the image this step made: give it back
            try:
                cover_art.release_for_commit(
                    result.cover_art_id,
                    owner_id=row["owner_id"],
                    operation_uuid=row["operation_uuid"],
                )
            # Reason: The original error is re-raised below; a failed release is only logged.
            except Exception as e:  # noqa: BLE001
                log.warning("upload commit art release failed: %s", type(e).__name__)
        raise


def advance_if_placed(
    database: Database,
    row: dict,
    *,
    uploads_root: Path,
    music_library_dir: Path,
    audio: Callable[[Path], bool] | None = None,
) -> dict:
    """A ``prepared`` journal whose final name is already this operation's file
    (crash after the placement: the work file's own link, a moved or copied
    file its placement record proves, or, at startup only (``audio`` given,
    the work file proven absent), a file whose name and audio prove it) is
    ``moved``: the placed file is ours, so the journal says so before anything
    else decides about it. Raises ``LinkUnknown`` when the final name or its
    audio cannot be examined."""
    if row["state"] != "prepared" or not row.get("work_path") or not row.get("final_path"):
        return row
    placed = upload_placement.final_is_placed(
        row,
        uploads_root=uploads_root,
        library_root=upload_placement.owner_library_root(
            music_library_dir, database.get_user(row["owner_id"])
        ),
        audio=audio,
    )
    if placed and database.mark_upload_commit_moved(
        owner_id=row["owner_id"], operation_uuid=row["operation_uuid"], now=int(time.time())
    ):
        return {**row, "state": "moved"}
    return row

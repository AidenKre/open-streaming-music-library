"""Owner binding: a Library exposes owned Database methods with owner_id fixed."""

import functools
import os
import threading
from collections.abc import Callable, Mapping
from pathlib import Path, PurePath, PureWindowsPath
from typing import Any, TypeGuard

from fastapi import Depends, HTTPException, Request
from starlette.datastructures import State

from app.auth.principal import auth_error, current_principal
from app.core.api_errors import api_error
from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.core.permission_refusal import (
    ENTER_FOLDER,
    permission_refused_error,
    report_permission_refusal,
)
from app.database.database import Database
from app.services.path_sanitize import PathEscapesRoot, PathIsLinkLoop, assert_within

OWNED_METHODS = frozenset(
    {
        "add_track",
        "mark_audio_identity_stale",
        "write_conversion_identity",
        "get_audio_identity",
        "set_duplicate_candidate_status",
        "get_identity_coverage_summary",
        "upload_usage_figures",
        "known_uploaded_files",
        # The duplicates API's reads.
        "list_duplicate_candidates",
        "count_duplicate_candidates",
        "insert_conversion_job",
        "insert_journal_entries",
        "insert_history_events",
        "seed_user_setting",
        "get_track_by_uuid",
        "apply_track_metadata_edit",
        "apply_batch_metadata_edit",
        "plan_batch_edit",
        "has_unended_batch_edit",
        "accept_batch_edit",
        "get_batch_edit",
        "unfinished_batch_files",
        "get_track_file_path",
        "get_track_file",
        # Reader-side pending-deletion predicate.
        "is_pending_deletion",
        "get_all_track_uuids",
        "get_changes",
        "get_history_changes",
        "get_conversion_job",
        "list_conversion_jobs_with_status",
        "list_conversion_jobs",
        "mark_conversion_job_running",
        "mark_conversion_job_failed",
        "requeue_conversion_job",
        "mark_conversion_job_cancelled",
        "complete_conversion_job",
        "undo_inplace_conversion",
        "settle_swapped_conversion_job",
        "refresh_track_audio_properties",
        "refresh_same_audio_file",
        "list_journal_entries",
        "get_journal_entry",
        "has_journal_entry_for_uuid",
        "staged_master_copy",
        "track_path_in_use",
        "track_identities_in_folder",
        "live_track_paths",
        "delete_journal_entry",
        "get_tracks_missing_cover_art",
        "update_track_cover_art_id",
        "filter_owned_track_uuids",
        "owns_cover_art",
        "get_owned_cover_art",
        "get_user_setting",
        "set_user_setting",
        # The upload API.
        "allocate_upload_batch",
        "get_upload_batch",
        "upload_batch_exists",
        "list_upload_items",
        "get_upload_item",
        "list_upload_batches",
        # The streamed byte receipt.
        "begin_upload_receipt",
        "complete_upload_receipt",
        "end_upload_receipt",
        "record_upload_progress",
        "cancel_upload_item",
        "get_upload_item_source_path",
        "list_upload_children",
        "list_upload_children_holding_sources",
        "get_upload_preview",
        "upload_page_tracks",
        "upload_page_staged_items",
        "retry_upload_item",
        "accept_upload_commit",
        "resolve_upload_duplicate",
        "release_removed_upload_source",
        # The deletion preview, jobs and receipts API.
        "get_deletion_preview_facts",
        "create_deletion_job",
        "get_deletion_job",
        "list_deletion_jobs",
        # The Last.fm connection and outbox rows behind the routes.
        "get_lastfm_connection",
        "store_lastfm_pending_token",
        "clear_lastfm_pending_token",
        "bind_lastfm_session",
        "enable_lastfm_scrobbling",
        "disconnect_lastfm",
        "get_lastfm_outbox_summary",
    }
)


class Library:
    """Allow-list binding of a Database to one owner.

    Exposes only the owned Database methods named in the allow-list, with
    ``owner_id`` bound; callers cannot pass their own. ``current_library``
    binds the request principal's Library.

    ``tests/test_ownership_inventory.py`` holds the same list from the other
    side: every public Database method classified, and the owned methods a
    Library does not offer, each with its reason.
    """

    def __init__(self, db: Database, owner_id: int, root: Path | None = None) -> None:
        if not isinstance(owner_id, int) or isinstance(owner_id, bool):
            raise TypeError(f"owner_id must be an int, got {owner_id!r}")
        self._db = db
        self.owner_id = owner_id
        self.root = root

    @property
    def unbound_database(self) -> Database:
        """The Database itself, not bound to this owner: every owner's rows are
        within reach of it. Only for the file operations that must look beyond
        the owner (is a path another track's of any owner; the durable point;
        the recovery of a journal row, which names the row's own owner). Every
        use is listed in ``tests/test_ownership_inventory.py``; no route uses it.
        """
        return self._db

    def __getattr__(self, name: str) -> Callable[..., Any]:
        if name not in OWNED_METHODS:
            raise AttributeError(name)
        method = getattr(self._db, name)

        @functools.wraps(method)
        def bound(*args: object, **kwargs: object) -> object:
            if "owner_id" in kwargs:
                raise TypeError("owner_id is bound by the Library and cannot be passed")
            return method(*args, owner_id=self.owner_id, **kwargs)

        return bound


def is_plain_folder_name(folder: object) -> TypeGuard[str]:
    """Whether a stored library folder is one plain path component: a
    non-empty string, not ``.`` or ``..``, with no separator, never absolute."""
    return not (
        not isinstance(folder, str)
        or folder in ("", ".", "..")
        or "/" in folder
        or "\\" in folder
        or PurePath(folder).is_absolute()
        or PureWindowsPath(folder).is_absolute()
    )


def library_root(
    music_library_dir: str | os.PathLike[str], user: Mapping[str, object] | None
) -> Path:
    """The user's library root: music_library_dir / user["library_folder"]."""
    folder = not_none(user, "the user")["library_folder"]
    if not is_plain_folder_name(folder):
        raise PathEscapesRoot(f"library_folder is not a plain component: {folder!r}")
    root = Path(music_library_dir) / folder
    assert_within(root, music_library_dir)
    return root


def unusable_folder_error() -> HTTPException:
    """The one answer for a library folder that leads outside the music folder,
    is not a plain name or loops."""
    return api_error(
        503,
        "library_folder_unusable",
        "This account's music folder on the server is not usable. The server's admin needs"
        " to fix it.",
        retryable=False,
    )


def music_disk_away_error(*, retryable: bool) -> HTTPException:
    """The one answer for what needs the music disk while it was not there at the
    start. A refused change is final, so that the app shows the sentence; a song
    is ``retryable``, so that a failed download can be tried again."""
    return api_error(
        503,
        "music_disk_away",
        "The server's music disk is not there. The server's admin needs to connect it and"
        " start the server again.",
        retryable=retryable,
    )


def permission_folder_error() -> HTTPException:
    """The one answer for a library folder the server may not enter."""
    return permission_refused_error(503, "library_folder_unusable")


def folder_entry_refusal(root: str | os.PathLike[str]) -> PermissionError | None:
    """The refusal when the library folder ``root`` cannot be entered or read,
    for example at mode 000. Only a refusal of access says so: a folder not
    made yet, a file in its place or a passing fault of a mounted folder does
    not, and the route then does what it always did. Only the folder itself is
    looked at, never a name below it."""
    try:
        os.lstat(os.path.join(os.fspath(root), "."))
    except PermissionError as exc:
        return exc
    except OSError:
        return None
    return None


def current_library(request: Request) -> Library:
    principal = current_principal(request)
    folder = (request.scope.get("state") or {}).get("library_folder")
    if folder is None:
        raise auth_error("auth_required")
    try:
        root = library_root(
            request.app.state.settings.music_library_dir, {"library_folder": folder}
        )
    except PathEscapesRoot as exc:
        _report_unusable_folder(
            request.app.state, principal.user_id, folder, loop=isinstance(exc, PathIsLinkLoop)
        )
        raise unusable_folder_error() from None
    refusal = folder_entry_refusal(root)
    if refusal is not None:
        report_permission_refusal(
            user_id=principal.user_id, root=root, path=root, attempt=ENTER_FOLDER, exc=refusal
        )
        raise permission_folder_error()
    return Library(request.app.state.database, principal.user_id, root=root)


def writable_library(request: Request, library: Library = Depends(current_library)) -> Library:
    """``current_library`` for a route whose work changes files below the music
    folder: refused while the music disk was not there at the start."""
    if not request.app.state.music_disk_there:
        raise music_disk_away_error(retryable=False)
    return library


# Guards the per-server set of user and reason pairs already reported for
# unusable library folders.
_reported_lock = threading.Lock()


def _report_unusable_folder(
    state: State, user_id: int, folder: object, *, loop: bool = False
) -> None:
    if loop:
        why = "it runs into a loop of symbolic links"
    else:
        why = "it is not a plain folder name or it leads outside the music folder"
    key = (user_id, why)
    with _reported_lock:
        reported = getattr(state, "reported_unusable_folders", None)
        if reported is None:
            reported = state.reported_unusable_folders = set()
        if key in reported:
            return
        reported.add(key)
    # A stored name that is not a plain folder name could be an absolute path.
    shown = folder if is_plain_folder_name(folder) else "(not a plain folder name)"
    operator_logger.warning(
        "The music library folder of user %s (%s in the music folder) is not usable: %s."
        " That user's library answers 503 until it is fixed.",
        user_id,
        shown,
        why,
    )

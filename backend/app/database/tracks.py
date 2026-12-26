"""Track writes, and the reads by uuid and by path.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part.
"""

import json
import re
import sqlite3
import unicodedata
from collections.abc import Iterable, Iterator, Mapping
from dataclasses import dataclass, field
from sqlite3 import Connection
from typing import Any, NamedTuple

from app.core.invariant import not_none
from app.core.operator_log import operator_logger
from app.core.owner import Owner, _and_owner, _owner_predicate, _require_owner
from app.database.batch_edits import (
    BATCH_EDIT_KIND,
    BatchPlanChanged,
    PreparedCopy,
    SavedBatch,
    SavedTrack,
    batch_result,
    checked_batch,
    end_batch_edit_job,
    rename_fields,
    saved_batch,
)
from app.database.core import (
    TRACK_SELECT_COLUMNS,
    CoverArtGone,
    DatabaseCore,
    TrackNotFound,
    TrackPathTaken,
    _fold_path,
    _row_to_track,
)
from app.database.operation_receipts import Replay
from app.database.track_writes import (
    SIZE_UNCHANGED,
    AudioColumns,
    ConversionJobActive,
    ConversionJobNotRunning,
    JournalRow,
    StagedMaster,
    _SizeUnchanged,
)
from app.models.batch_edit import TrackBatchEditRequest
from app.models.edit_fields import EDIT_FIELD_SPECS
from app.models.track import Track

# Importers take these two from here.
__all__ = ["ConversionJobActive", "ConversionJobNotRunning"]

# Track tag fields a user may edit via Get Info / PATCH — derived from the
# single field-spec table (see app/models/edit_fields.py). Deliberately NOT
# ``ALLOWED_METADATA_COLUMNS`` — that list includes audio-derived columns
# (codec/duration/bitrate_kbps/sample_rate_hz/channels/has_album_art/
# cover_art_id) which must never be hand-edited.
EDITABLE_METADATA_COLUMNS = [spec.key for spec in EDIT_FIELD_SPECS]
_QUOTED_COLUMNS = [f'"{column}"' for column in EDITABLE_METADATA_COLUMNS]
_READ_EDITED_ROW = (
    # Reason: only the column names of the fixed field table are spliced; values are bound.
    f"SELECT track_id, artist_id, album_id, {', '.join(_QUOTED_COLUMNS)} "  # noqa: S608
    "FROM trackmetadata WHERE uuid_id = ?"
)
_WRITE_EDITED_ROW = (
    # Reason: only the column names of the fixed field table are spliced; values are bound.
    f"UPDATE trackmetadata SET {', '.join(f'{c} = ?' for c in _QUOTED_COLUMNS)}, "  # noqa: S608
    "artist_id = ?, album_id = ? WHERE uuid_id = ?"
)

# Rows per read of ``live_track_paths``: each page is its own short read.
TRACK_PATH_PAGE = 2000


class EditApplied(NamedTuple):
    """What ``apply_track_metadata_edit`` wrote: the new revision, and the
    in-place ``edit_journal`` row's id when one was asked for."""

    revision: int
    journal_id: int | None


@dataclass(frozen=True)
class TrackFile:
    path: str
    size: int | None


@dataclass
class _ParentChanges:
    """The albums and artists that edited tracks may have left empty or with
    another year, collected so that each is looked at once per transaction."""

    left_albums: set[int | None] = field(default_factory=set)
    left_artists: set[int | None] = field(default_factory=set)
    recount_albums: set[int | None] = field(default_factory=set)


class EmptyTrackEdit(Exception):
    """Raised when an edit would blank a track's whole identity (title, artist,
    and album all empty). Distinct from ``add_track``'s ``is_empty`` audio-field
    check — this guards the human-meaningful fields."""


class RevisionConflict(Exception):
    """Raised when an edit's ``base_revision`` no longer matches the stored
    revision — the row moved on under the editor (Option A 409)."""

    def __init__(self, uuid_id: str, base_revision: int | None, current_revision: int) -> None:
        self.uuid_id = uuid_id
        self.base_revision = base_revision
        self.current_revision = current_revision
        super().__init__(
            f"revision conflict on {uuid_id}: base={base_revision} current={current_revision}"
        )


# Leading 4-digit year prefix of a `date` string (e.g. "2019-05-01" -> "2019"). Only the
# digits 0-9, which are all the app reads.
_YEAR_PREFIX = re.compile(r"^\s*([0-9]{4})")


def year_from_date(date_val: object) -> int | None:
    """The one rule for the year of a date tag, used by the import and by the
    edit: the leading four digits ("2021", "2021-06-01", "2021/06/01",
    "20210601" and the number 20210601 all give 2021). Anything else, and year
    0000, gives None."""
    if isinstance(date_val, bool):
        return None
    if isinstance(date_val, int):
        date_val = str(date_val)
    m = _YEAR_PREFIX.match(date_val) if isinstance(date_val, str) else None
    year = int(m.group(1)) if m else None
    return year if year else None


def normalize_edit_fields(fields: dict) -> dict:
    """Canonicalize a validated edit-field dict before it is applied or used to
    derive file/tag/path state. Idempotent; returns a new dict; an untouched
    field stays untouched.

    - NFC-normalizes every string value: the identity upsert is keyed on
      ``LOWER(name)`` (which doesn't fold Unicode composition), and the on-disk
      layout must be derived from the same bytes the DB stores.
    - Keeps ``year``/``date`` consistent, with ``date`` canonical: editing
      ``date`` re-derives ``year`` from its leading 4 digits (unparseable /
      cleared -> ``year`` cleared); editing only ``year`` sets ``date`` to the
      year in four digits. Year 0 is no year.

    Applied by the database layer, so every edit gets the invariants without its
    caller knowing about them."""
    out = {
        k: unicodedata.normalize("NFC", v) if isinstance(v, str) else v for k, v in fields.items()
    }
    if "date" in out:
        out["year"] = year_from_date(out["date"])
    elif "year" in out:
        y = out["year"] or None
        out["year"] = y
        out["date"] = None if y is None else f"{y:04d}"
    return out


class TracksPart(DatabaseCore):
    """A track's rows: add, the tag-edit spine, the edit journal, conversion jobs,
    the file-derived fields, delete; and the reads by uuid and by path. The
    change stream is in ``browse.py``."""

    def add_track(
        self,
        track: Track,
        timeout: float = 5,
        *,
        owner_id: int,
        fingerprinter_present: bool = False,
    ) -> bool:
        _require_owner(owner_id)
        if track.metadata.is_empty():
            operator_logger.warning(
                "empty metadata track passed to Database.add_track(): %s",
                track.metadata,
            )
            return False

        try:
            # app.services imports this module
            from app.services.audio_identity import stat_snapshot

            # Stat before taking the write lock.
            stat = stat_snapshot(track.file_path)
            with self._connection(commit=True, timeout=timeout) as conn:
                self._insert_track_in(
                    conn,
                    track,
                    owner_id=owner_id,
                    fingerprinter_present=fingerprinter_present,
                    stat=stat,
                    file_size=None if stat is None else stat[0],
                )

            return True
        except (CoverArtGone, TrackPathTaken):
            # The caller has an answer of its own for each: register the art
            # again; choose another name for the file.
            raise
        # Reason: The two errors with an answer were re-raised above; any other is logged as not
        # added.
        except Exception as e:  # noqa: BLE001
            operator_logger.error(
                "Failed to add track %s: %s",
                track.uuid_id,
                # A database error's own text names no path and holds no values.
                str(e)
                if isinstance(e, sqlite3.Error)
                else (getattr(e, "strerror", None) or type(e).__name__),
            )
            return False

    def _update_track_metadata(
        self,
        conn: Connection,
        uuid_id: str,
        fields: dict[str, str | int | None],
        new_file_path: str | None = None,
        file_size: "int | _SizeUnchanged | None" = SIZE_UNCHANGED,
        *,
        parents: _ParentChanges,
    ) -> int:
        """Pure-DB metadata edit — no file I/O. ``fields`` is the validated,
        present subset of ``EDITABLE_METADATA_COLUMNS`` (an explicit ``None``
        means "clear"). Reassigns artist/album identity and FTS, adds the parents
        to reconcile to ``parents`` (the caller runs ``_reconcile_parents_in``
        after its last track), and bumps the track revision. When ``new_file_path`` is
        given (a master relocation already moved the file), the ``tracks.file_path``
        is updated to match — still pure-DB. ``file_size`` (an int, None for unknown)
        is written with the path; ``SIZE_UNCHANGED`` writes none. Called once by the
        single edit and once per track by the batch edit, inside the caller's txn."""
        cur = conn.execute(_READ_EDITED_ROW, (uuid_id,)).fetchone()
        if cur is None:
            raise TrackNotFound(uuid_id)

        track_db_id = cur["track_id"]
        owner_id = conn.execute(
            "SELECT owner_id FROM tracks WHERE id = ?", (track_db_id,)
        ).fetchone()["owner_id"]
        old_artist_id = cur["artist_id"]
        old_album_id = cur["album_id"]

        # Merge present edits over current values, then NFC-normalize the
        # identity strings before they reach the LOWER()-keyed upsert
        # (otherwise canonically-equivalent spellings won't dedup).
        def pick(col: str) -> object:
            return fields[col] if col in fields else cur[col]

        new: dict[str, Any] = {col: pick(col) for col in EDITABLE_METADATA_COLUMNS}
        for col in ("artist", "album", "album_artist"):
            if isinstance(new[col], str):
                new[col] = unicodedata.normalize("NFC", new[col])

        # Don't let an edit blank the whole track — checked on the *merged*
        # post-edit state so a partial clear (e.g. just the title) is fine as
        # long as some identity survives. album_artist counts: effective_artist
        # prefers it over artist, so a compilation track whose album_artist
        # remains keeps full library identity.
        def _blank(v: object) -> bool:
            return v is None or (isinstance(v, str) and not v.strip())

        if (
            _blank(new["title"])
            and _blank(new["artist"])
            and _blank(new["album"])
            and _blank(new["album_artist"])
        ):
            raise EmptyTrackEdit(uuid_id)

        # No effective artist ⇒ artist cleared; both ids are None (an album row
        # requires a non-null artist).
        new_artist_id, new_album_id = self._upsert_identity(
            conn,
            owner_id,
            new["artist"],
            new["album"],
            new["album_artist"],
            new["year"],
        )
        self._assert_parents_owned(conn, owner_id, new_artist_id, new_album_id)

        # ``new`` has the columns of the statement, in their order.
        conn.execute(_WRITE_EDITED_ROW, (*new.values(), new_artist_id, new_album_id, uuid_id))

        # The old parents may now be empty; a named album's year may move when
        # its membership changed or year/date was itself touched.
        moved = old_album_id != new_album_id
        if moved:
            parents.left_albums.add(old_album_id)
            parents.recount_albums.add(new_album_id)
        if moved or not fields.keys().isdisjoint(("year", "date")):
            parents.recount_albums.add(old_album_id)
        if old_artist_id != new_artist_id:
            parents.left_artists.add(old_artist_id)

        self._fts_delete_track_in(conn, cur)
        self._fts_add_track_in(
            conn,
            track_db_id,
            new["title"],
            new["artist"],
            new["album"],
            new["album_artist"],
        )

        self._record_new_file_in(conn, uuid_id, new_file_path, file_size=file_size)

        return self._bump_track_revision(conn, uuid_id)

    def _reconcile_parents_in(self, conn: Connection, parents: _ParentChanges) -> None:
        """Delete the emptied parents (albums first: an album row references an
        artist), then recompute the year of each surviving named album."""
        for album_id in parents.left_albums:
            self._orphan_gc_album(conn, album_id)
        for artist_id in parents.left_artists:
            self._orphan_gc_artist(conn, artist_id)
        for album_id in parents.recount_albums:
            self._recompute_named_album_year(conn, album_id)

    def apply_track_metadata_edit(
        self,
        uuid_id: str,
        fields: dict,
        base_revision: int | None,
        new_file_path: str | None = None,
        timeout: float = 5,
        *,
        owner_id: int,
        master_rewritten: bool = False,
        file_size: "int | _SizeUnchanged | None",
        journal: tuple[str, str] | None = None,
    ) -> EditApplied:
        """DB orchestration for a track metadata edit. Opens one write txn
        with ``BEGIN IMMEDIATE`` (so the revision check below actually holds
        SQLite's write lock -- a plain read holds none, so without this a
        second concurrent call could pass the same check against the same
        stale revision before either has written), enforces the Option-A 409
        (``base_revision`` vs the stored revision) *before* the bump, runs the
        pure-DB spine, and commits. ``new_file_path`` (set by the
        master-relocation path after it has moved the file) is written to
        ``tracks.file_path`` in the same txn. ``file_size`` is the master's size after the edit
        (None: unknown, ``SIZE_UNCHANGED``: write none). ``journal=(old_path, temp_path)``
        inserts the in-place ``edit_journal`` row in the same transaction.
        ``master_rewritten`` (the master's bytes were rewritten) also marks the
        audio identity stale ('tag_write') in the same txn. Raises
        ``TrackNotFound`` / ``RevisionConflict``; lets
        ``sqlite3.OperationalError`` ("database is locked") propagate so the
        caller can surface a retryable error rather than a silent failure."""
        _require_owner(owner_id)
        if new_file_path is not None and file_size is SIZE_UNCHANGED:
            raise ValueError("a new file path needs the size of the file at it")
        fields = normalize_edit_fields(fields)
        with self._connection(commit=True, timeout=timeout, immediate=True) as conn:
            suffix, params = _and_owner("owner_id", owner_id)
            row = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "SELECT revision FROM tracks WHERE uuid_id = ?" + suffix,  # noqa: S608
                (uuid_id, *params),
            ).fetchone()
            if row is None:
                raise TrackNotFound(uuid_id)
            current_revision = row["revision"]
            if base_revision is None or base_revision != current_revision:
                raise RevisionConflict(uuid_id, base_revision, current_revision)

            parents = _ParentChanges()
            revision = self._update_track_metadata(
                conn, uuid_id, fields, new_file_path, file_size, parents=parents
            )
            self._reconcile_parents_in(conn, parents)
            if master_rewritten:
                self._mark_audio_identity_stale_in(conn, uuid_id, "tag_write")
            if journal is None:
                return EditApplied(revision, None)
            old_path, temp_path = journal
            swap = JournalRow("inplace", uuid_id, old_path, temp_path=temp_path)
            entry = self._insert_journal_row_in(conn, swap, owner_id=owner_id)
            return EditApplied(revision, entry)

    @staticmethod
    def _batch_fields_in(
        conn: Connection, request: TrackBatchEditRequest, owner_id: int
    ) -> dict[str, dict]:
        """The fields the batch gives each of its tracks, by uuid, once it passes the
        checks that come before any write."""
        uuids = checked_batch(conn, request, owner_id)
        if request.new_artist_name is None:
            return dict.fromkeys(uuids, normalize_edit_fields(request.edit_fields()))
        return rename_fields(conn, request, uuids, owner_id)

    def plan_batch_edit(
        self, request: TrackBatchEditRequest, *, owner_id: int
    ) -> SavedBatch | dict[str, dict]:
        """What ``apply_batch_metadata_edit`` stored for this batch, or when it was not
        saved yet the fields it will give each track, by uuid, with the same errors
        before any write. Writes nothing: asked before the files are copied."""
        owner = _require_owner(owner_id)
        with self._connection() as conn:
            replay = self._find_operation_in(
                conn,
                owner_id=owner,
                operation_uuid=request.batch_id,
                kind=BATCH_EDIT_KIND,
                request_model=request.receipt_model(),
            )
            if replay is not None:
                return saved_batch(replay)
            return self._batch_fields_in(conn, request, owner)

    def apply_batch_metadata_edit(
        self,
        request: TrackBatchEditRequest,
        *,
        owner_id: int,
        now: int,
        copies: Mapping[str, PreparedCopy] | None = None,
        planned: Mapping[str, dict] | None = None,
        timeout: float = 5,
    ) -> SavedBatch:
        """One edit on every live track of one album or artist, in one
        ``BEGIN IMMEDIATE`` transaction: every check comes before any write, and
        any error rolls back everything, the receipt included. ``copies`` holds,
        by uuid, the files already written: the save points a moved track at its
        new path and journals each swap that is still to be made. ``planned`` is
        what ``plan_batch_edit`` gave for them.

        The receipt (kind ``BATCH_EDIT_KIND``, operation uuid = the batch id) is
        read first: a replay returns the stored result, also when the target is
        gone by then; another request under the id raises ``OperationConflict``.
        Then the errors of ``checked_batch``, ``UnexpectedArtistMerge``, ``AlbumNameInUse``,
        ``BatchPlanChanged``, and ``EmptyTrackEdit`` and ``TrackPathTaken`` from the edit itself."""
        owner = _require_owner(owner_id)
        copies = copies or {}
        with self._connection(commit=True, timeout=timeout, immediate=True) as conn:
            outcome = self._with_operation_in(
                conn,
                owner_id=owner,
                operation_uuid=request.batch_id,
                kind=BATCH_EDIT_KIND,
                request_model=request.receipt_model(),
                now=now,
            )
            if isinstance(outcome, Replay):
                if copies:
                    raise RuntimeError("the batch was saved while its files were copied")
                return saved_batch(outcome)
            edits = self._batch_fields_in(conn, request, owner)
            if planned is not None and edits != planned:
                raise BatchPlanChanged()
            if request.new_artist_name is not None:
                self._rename_whole_artist_in(conn, *request.renamed_artist(), edits, owner_id=owner)
            renamed = self._change_whole_albums_in(conn, edits, owner_id=owner)
            parents = _ParentChanges()
            tracks = {
                u: self._save_batch_track_in(
                    conn, u, fields, copies.get(u), parents=parents, owner_id=owner
                )
                for u, fields in edits.items()
            }
            self._reconcile_parents_in(conn, parents)
            saved = SavedBatch(tracks, renamed)
            self._set_operation_result_in(
                conn, owner_id=owner, operation_uuid=request.batch_id, result=batch_result(saved)
            )
            end_batch_edit_job(conn, request, owner)
            return saved

    def _save_batch_track_in(
        self,
        conn: Connection,
        uuid_id: str,
        fields: dict,
        copy: PreparedCopy | None,
        *,
        parents: _ParentChanges,
        owner_id: int,
    ) -> SavedTrack:
        if copy is None:
            revision = self._update_track_metadata(conn, uuid_id, fields, parents=parents)
            return SavedTrack(revision, copied=False)
        moved_to = copy.path if copy.staged is None else None
        revision = self._update_track_metadata(
            conn, uuid_id, fields, moved_to, copy.file_size, parents=parents
        )
        if copy.staged is None:
            self._mark_audio_identity_stale_in(conn, uuid_id, "tag_write")
            return SavedTrack(revision, copied=True)
        swap = JournalRow("inplace", uuid_id, copy.path, temp_path=copy.staged)
        entry = self._insert_journal_row_in(conn, swap, owner_id=owner_id)
        return SavedTrack(revision, copied=True, journal_id=entry)

    # ── Edit journal (crash-safety for master-file writes) ──────────────────

    def insert_journal_entries(self, rows: Iterable[JournalRow], *, owner_id: int) -> list[int]:
        """Record pending destructive file steps, all in one commit, *before* performing
        them. The row ids, in the order of ``rows``: each row is deleted once its step
        is durably finished or reverted."""
        _require_owner(owner_id)
        with self._connection(commit=True) as conn:
            return [self._insert_journal_row_in(conn, row, owner_id=owner_id) for row in rows]

    @staticmethod
    def _insert_journal_row_in(conn: Connection, row: JournalRow, *, owner_id: int) -> int:
        """The ``edit_journal`` row's insert, inside the caller's transaction."""
        cursor = conn.execute(
            "INSERT INTO edit_journal "
            "(intent, uuid_id, old_path, new_path, temp_path, conversion_job_id, "
            "created_at, owner_id) VALUES (?, ?, ?, ?, ?, ?, unixepoch(), ?)",
            (*row, owner_id),
        )
        return not_none(cursor.lastrowid, "the journal row's id")

    _JOURNAL_COLUMNS = (
        "id, intent, uuid_id, old_path, new_path, temp_path, "
        "conversion_job_id, created_at, owner_id"
    )

    def list_journal_entries(self, *, owner_id: Owner) -> list[dict]:
        """All outstanding journal rows, oldest first."""
        clause, params = _owner_predicate("owner_id", owner_id)
        with self._connection() as conn:
            rows = conn.execute(
                # Reason: only fixed columns and owner terms are spliced; values are bound.
                f"SELECT {self._JOURNAL_COLUMNS} FROM edit_journal"  # noqa: S608
                + (f" WHERE {clause}" if clause else "")
                + " ORDER BY id",
                params,
            ).fetchall()
            return [dict(row) for row in rows]

    def get_journal_entry(self, entry_id: int, *, owner_id: Owner) -> dict | None:
        """One outstanding journal row, or None when it is finished."""
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection() as conn:
            row = conn.execute(
                # Reason: only fixed columns and owner terms are spliced; values are bound.
                f"SELECT {self._JOURNAL_COLUMNS} FROM edit_journal WHERE id = ?" + suffix,  # noqa: S608
                (entry_id, *params),
            ).fetchone()
            return dict(row) if row is not None else None

    def has_journal_entry_for_uuid(self, uuid_id: str, *, owner_id: Owner) -> bool:
        """Whether a destructive FS step on this track is still awaiting
        reconcile (e.g. a same-path replace that failed in-process)."""
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection() as conn:
            return (
                conn.execute(
                    # Reason: only the fixed owner suffix is spliced; values are bound.
                    "SELECT 1 FROM edit_journal WHERE uuid_id = ?" + suffix + " LIMIT 1",  # noqa: S608
                    (uuid_id, *params),
                ).fetchone()
                is not None
            )

    def staged_master_copy(self, uuid_id: str, *, owner_id: Owner) -> StagedMaster | None:
        """The file that the row already describes but that is not in the master's
        place yet: the copy a same-path replace has still to move there."""
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection() as conn:
            row = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "SELECT temp_path, intent FROM edit_journal WHERE uuid_id = ? "  # noqa: S608
                "AND new_path IS NULL AND temp_path IS NOT NULL"
                + suffix
                + " ORDER BY id DESC LIMIT 1",
                (uuid_id, *params),
            ).fetchone()
        return None if row is None else StagedMaster(row[0], converted=row[1] == "convert")

    def delete_journal_entry(
        self, entry_id: int, *, owner_id: int, late_file: bool = False
    ) -> None:
        """``late_file``: the row's new file came into place after requests may have
        got the old one under its version, so its version goes up in the same commit."""
        _require_owner(owner_id)
        with self._connection(commit=True) as conn:
            if late_file:
                self._count_late_file_in(conn, entry_id, owner_id=owner_id)
            conn.execute(
                "DELETE FROM edit_journal WHERE id = ? AND owner_id = ?",
                (entry_id, owner_id),
            )

    def get_track_by_uuid(self, uuid_id: str, *, owner_id: Owner) -> Track | None:
        """The hydrated track for a uuid, or None. The one lookup shared by
        the editor, the streaming source resolver, and GET /tracks/{uuid}.
        A database error raises; it is never read as "no such track"."""
        owner_clause, owner_values = _and_owner("t.owner_id", owner_id)
        with self._connection(timeout=5) as conn:
            row = conn.execute(
                # Reason: spliced text is a module constant and the owner clause; values are bound.
                f"SELECT {TRACK_SELECT_COLUMNS} "  # noqa: S608
                "FROM trackmetadata AS tm "
                "JOIN tracks AS t ON tm.uuid_id = t.uuid_id "
                f"WHERE t.uuid_id = ?{owner_clause}",
                (uuid_id, *owner_values),
            ).fetchone()
        return _row_to_track(row) if row is not None else None

    def get_track_file(self, uuid_id: str, *, owner_id: Owner) -> TrackFile | None:
        """A track's recorded file path and size in one read, or None if the
        track is gone."""
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection() as conn:
            row = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "SELECT file_path, file_size FROM tracks WHERE uuid_id = ?" + suffix,  # noqa: S608
                (uuid_id, *params),
            ).fetchone()
        return TrackFile(path=row["file_path"], size=row["file_size"]) if row is not None else None

    def get_track_file_path(self, uuid_id: str, *, owner_id: Owner) -> str | None:
        """Current ``tracks.file_path`` for a uuid, or None if the track is gone."""
        track_file = self.get_track_file(uuid_id, owner_id=owner_id)
        return track_file.path if track_file is not None else None

    def track_path_in_use(
        self, path: str, *, owner_id: Owner, exclude_uuid: str | None = None
    ) -> bool:
        """True when a track (of ``owner_id``, or of any owner with ``ANY_OWNER``)
        other than ``exclude_uuid`` has ``path`` as its master file. Paths compare
        by canonical caseless form (NFD, casefold, NFD): APFS folds Unicode case and
        ignores the NFC/NFD difference (SQLite's NOCASE folds ASCII only), and ingest
        paths are not NFC-normalised, so two spellings can be the same file. Answering
        "in use" too often is the safe side. One probe of the unique index on the stored
        folded path (at most one row has it), whatever the size of the library."""
        suffix, params = _and_owner("owner_id", owner_id)
        if exclude_uuid is not None:
            suffix += " AND uuid_id != ?"
            params = (*params, exclude_uuid)
        with self._connection() as conn:
            return (
                conn.execute(
                    # Reason: only the fixed owner suffix is spliced; values are bound.
                    "SELECT 1 FROM tracks WHERE file_path_fold = ?" + suffix + " LIMIT 1",  # noqa: S608
                    (_fold_path(path), *params),
                ).fetchone()
                is not None
            )

    def library_path_claimed(self, path: str, *, owner_id: Owner) -> bool:
        """True when a journal of ``owner_id`` (of any owner with ``ANY_OWNER``)
        names ``path``: an upload commit's ``final_path``, or an edit journal's
        ``old_path``, ``new_path`` or ``temp_path``. Paths compare by the
        canonical caseless form ``track_path_in_use`` compares. Those tables hold
        journals in flight and finished ones not yet cleaned, so their non-null
        paths are read and compared here. Answering "claimed" too often is the
        safe side."""
        suffix, params = _and_owner("owner_id", owner_id)
        wanted = _fold_path(path)
        with self._connection() as conn:
            rows = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "SELECT final_path FROM upload_commit_journal WHERE final_path IS NOT NULL"  # noqa: S608
                + suffix
                + " UNION ALL SELECT old_path FROM edit_journal WHERE old_path IS NOT NULL"
                + suffix
                + " UNION ALL SELECT new_path FROM edit_journal WHERE new_path IS NOT NULL"
                + suffix
                + " UNION ALL SELECT temp_path FROM edit_journal WHERE temp_path IS NOT NULL"
                + suffix,
                (*params, *params, *params, *params),
            ).fetchall()
        return any(_fold_path(row[0]) == wanted for row in rows)

    def track_identities_in_folder(self, folder: str, *, owner_id: Owner) -> list[dict]:
        """Every track (of ``owner_id``, or of any owner with ``ANY_OWNER``) whose
        master file sits directly in ``folder``, with its stored exact audio hash
        (None columns when it has no identity row), and ``live``: 1 unless its
        deletion is in progress (the ``deletion_journal`` row ``live_tracks``
        excludes), 0 then. Folders compare by the same
        canonical caseless form as ``track_path_in_use``. One probe of the index
        on the stored folded folder: only the folder's own tracks are read,
        whatever lies below it and whatever the size of the library."""
        suffix, params = _and_owner("t.owner_id", owner_id)
        with self._connection() as conn:
            rows = conn.execute(
                "SELECT t.file_path, i.exact_state, i.exact_kind, i.exact_digest, "
                "i.sample_rate_hz, i.channels, i.bits_per_sample, d.uuid_id IS NULL AS live "
                "FROM tracks t INDEXED BY idx_tracks_file_folder_fold "
                "LEFT JOIN track_audio_identity i ON i.uuid_id = t.uuid_id "
                "LEFT JOIN deletion_journal d ON d.uuid_id = t.uuid_id "
                "WHERE t.file_folder_fold = ?" + suffix,
                (_fold_path(folder), *params),
            ).fetchall()
            return [dict(row) for row in rows]

    def live_track_paths(self, *, owner_id: Owner) -> Iterator[str]:
        """The master file paths of the owner's tracks (of any owner with
        ``ANY_OWNER``), read from ``live_tracks`` so a track whose deletion is in
        progress is left out. Read in pages of ``TRACK_PATH_PAGE`` by id, each on
        its own connection, closed before its paths are yielded: no transaction
        is held between pages, so a caller's slow work on a path never keeps a
        read snapshot open (it would hold up the server's checkpoints)."""
        suffix, params = _and_owner("owner_id", owner_id)
        after = 0
        while True:
            with self._connection() as conn:
                rows = conn.execute(
                    # Reason: only the fixed owner suffix is spliced; values are bound.
                    "SELECT id, file_path FROM live_tracks"  # noqa: S608
                    " WHERE file_path IS NOT NULL AND id > ?" + suffix + " ORDER BY id LIMIT ?",
                    (after, *params, TRACK_PATH_PAGE),
                ).fetchall()
            if not rows:
                return
            after = rows[-1]["id"]
            for row in rows:
                yield row["file_path"]

    def bump_track_revision(self, uuid_id: str, *, owner_id: int) -> int | None:
        """Bump an owned track to the next revision in one transaction (its file's
        bytes changed with no column change, so clients see the track as
        changed). Returns the new revision, or None when the owner has no such
        track."""
        _require_owner(owner_id)
        with self._connection(commit=True) as conn:
            owned = conn.execute(
                "SELECT 1 FROM tracks WHERE uuid_id = ? AND owner_id = ?",
                (uuid_id, owner_id),
            ).fetchone()
            if owned is None:
                return None
            return self._bump_track_revision(conn, uuid_id)

    def refresh_track_audio_properties(
        self,
        uuid_id: str,
        *,
        codec: str | None,
        bitrate_kbps: float | None,
        sample_rate_hz: int | None,
        channels: int | None,
        duration: float | None,
        owner_id: int,
        file_path: str | None = None,
        file_size: int | None,
    ) -> int | None:
        """Re-write the file-derived fields of an owned track (settle check)
        in one transaction and bump its revision. Unknown stays None;
        ``file_size`` is the size of the file read, None when it cannot be read.
        The audio identity is marked stale ('settle') in the same transaction.
        Returns the new revision, or None when the owner has no such track."""
        _require_owner(owner_id)
        with self._connection(commit=True) as conn:
            owned = conn.execute(
                "SELECT 1 FROM tracks WHERE uuid_id = ? AND owner_id = ?",
                (uuid_id, owner_id),
            ).fetchone()
            if owned is None:
                return None
            audio = AudioColumns(codec, bitrate_kbps, sample_rate_hz, channels, duration)
            revision = self._apply_conversion_result(
                conn, uuid_id, audio, file_path=file_path, file_size=file_size
            )
            # The file changed after import: every identity layer is stale.
            self._mark_audio_identity_stale_in(conn, uuid_id, "settle")
            # The mark says the old file's art was unusable; the new file's is unread.
            conn.execute(
                "UPDATE trackmetadata SET cover_art_unusable = 0 "
                "WHERE uuid_id = ? AND cover_art_unusable = 1",
                (uuid_id,),
            )
            return revision

    def filter_owned_track_uuids(self, uuid_ids: list[str], *, owner_id: int) -> list[str]:
        """The given uuids that are the owner's tracks, in input order
        (duplicates kept); unknown and foreign uuids are dropped."""
        _require_owner(owner_id)
        with self._connection() as conn:
            # One bound value: a batch lists more tracks than a statement takes values.
            found = conn.execute(
                "SELECT uuid_id FROM tracks WHERE owner_id = ?"
                " AND uuid_id IN (SELECT value FROM json_each(?))",
                (owner_id, json.dumps(uuid_ids)),
            )
            owned = {row[0] for row in found}
        return [u for u in uuid_ids if u in owned]

    def get_all_track_uuids(self, *, owner_id: Owner) -> list[str]:
        suffix, params = _and_owner("owner_id", owner_id)
        # A database error raises: an unknown list is not an empty library.
        with self._connection() as conn:
            rows = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "SELECT uuid_id FROM tracks WHERE 1 = 1" + suffix,  # noqa: S608
                params,
            ).fetchall()
            return [row[0] for row in rows]

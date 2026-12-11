"""The conversion jobs: queue a job, read it, move it through its states, and commit
its result with the track's new audio fields.

One part of ``Database`` (``app/database/database.py``). It imports the shared
core and never another part.
"""

from typing import TYPE_CHECKING, Any, Literal

from app.core.invariant import not_none
from app.core.owner import Owner, _and_owner, _owner_predicate, _require_owner
from app.database.core import CONVERSION_JOB_COLUMNS, DatabaseCore
from app.database.track_writes import ConversionJobActive, ConversionJobNotRunning

if TYPE_CHECKING:
    from app.models.identity_types import AudioIdentity


# The status clause of ``mark_conversion_job_failed`` per ``expect``.
_FAILED_FROM = {
    "unfinished": "status IN ('queued', 'running')",
    "running": "status = 'running'",
    "done": "status = 'done'",
}


class ConversionJobsPart(DatabaseCore):
    """A track's conversion jobs."""

    def insert_conversion_job(
        self,
        uuid_id: str,
        target_codec: str,
        target_container: str,
        target_bitrate: int | None,
        base_revision: int | None = None,
        *,
        owner_id: int,
    ) -> int:
        """Persist a new queued conversion job. Returns its id. Raises
        ``ConversionJobActive`` instead if the uuid already has a queued or
        running job -- checked in the same write transaction, so two racing
        POSTs can't both get in."""
        _require_owner(owner_id)
        # TODO(bulk-jobs): a bulk conversion enqueue sets batch_id here (uploads
        # are not jobs: /tracks/uploads).
        with self._connection(commit=True, immediate=True) as conn:
            active = conn.execute(
                "SELECT id FROM conversion_jobs WHERE uuid_id = ? "
                "AND status IN ('queued', 'running') ORDER BY id LIMIT 1",
                (uuid_id,),
            ).fetchone()
            if active is not None:
                raise ConversionJobActive(uuid_id, active["id"])
            cursor = conn.execute(
                "INSERT INTO conversion_jobs "
                "(uuid_id, target_codec, target_container, target_bitrate, "
                "base_revision, status, created_at, updated_at, owner_id) "
                "VALUES (?, ?, ?, ?, ?, 'queued', unixepoch(), unixepoch(), ?)",
                (
                    uuid_id,
                    target_codec,
                    target_container,
                    target_bitrate,
                    base_revision,
                    owner_id,
                ),
            )
            return not_none(cursor.lastrowid, "the conversion job's id")

    def get_conversion_job(self, job_id: int, *, owner_id: Owner) -> dict | None:
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection() as conn:
            row = conn.execute(
                # Reason: spliced text is a module constant and the owner suffix; values are bound.
                f"SELECT {CONVERSION_JOB_COLUMNS} FROM conversion_jobs WHERE id = ?" + suffix,  # noqa: S608
                (job_id, *params),
            ).fetchone()
            return dict(row) if row is not None else None

    def list_conversion_jobs_with_status(self, status: str, *, owner_id: Owner) -> list[dict]:
        """Every job in ``status``, oldest first -- read once at startup to
        fail orphaned ``running`` rows and resubmit ``queued`` ones (no
        worker thread or in-memory queue survives a restart)."""
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection() as conn:
            rows = conn.execute(
                # Reason: spliced text is a module constant and the owner suffix; values are bound.
                f"SELECT {CONVERSION_JOB_COLUMNS} FROM conversion_jobs "  # noqa: S608
                "WHERE status = ?" + suffix + " ORDER BY id",
                (status, *params),
            ).fetchall()
            return [dict(row) for row in rows]

    def list_conversion_jobs(
        self,
        *,
        uuid_id: str | None = None,
        statuses: list[str] | None = None,
        batch_id: str | None = None,
        after_id: int = 0,
        limit: int = 50,
        owner_id: Owner,
    ) -> tuple[list[dict], int | None]:
        """Jobs with id > after_id (ascending), optionally filtered. Returns
        (jobs, next_cursor) -- next_cursor is the highest id consumed when the
        page filled exactly `limit` (more rows may exist), else None. Mirrors
        get_changes' "page-fullness implies more" cursor convention."""
        clauses = ["id > ?"]
        params: list[Any] = [after_id]
        if uuid_id is not None:
            clauses.append("uuid_id = ?")
            params.append(uuid_id)
        if statuses:
            clauses.append(f"status IN ({', '.join('?' for _ in statuses)})")
            params.extend(statuses)
        if batch_id is not None:
            clauses.append("batch_id = ?")
            params.append(batch_id)
        owner_clause, owner_params = _owner_predicate("owner_id", owner_id)
        if owner_clause:
            clauses.append(owner_clause)
            params.extend(owner_params)
        where = " AND ".join(clauses)
        with self._connection() as conn:
            rows = conn.execute(
                # Reason: spliced text is a module constant and where-clauses built from fixed
                # fragments; values are bound.
                f"SELECT {CONVERSION_JOB_COLUMNS} FROM conversion_jobs "  # noqa: S608
                f"WHERE {where} ORDER BY id ASC LIMIT ?",
                (*params, limit),
            ).fetchall()
        jobs = [dict(row) for row in rows]
        next_cursor = jobs[-1]["id"] if len(jobs) == limit else None
        return jobs, next_cursor

    def mark_conversion_job_running(self, job_id: int, *, owner_id: int) -> bool:
        """Transition queued->running. Returns False if the job already lost
        a race (e.g. cancelled while queued) -- the caller should no-op."""
        _require_owner(owner_id)
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection(commit=True) as conn:
            cursor = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "UPDATE conversion_jobs SET status = 'running', "  # noqa: S608
                "updated_at = unixepoch() WHERE id = ? AND status = 'queued'" + suffix,
                (job_id, *params),
            )
            return cursor.rowcount > 0

    def mark_conversion_job_failed(
        self,
        job_id: int,
        error_text: str,
        *,
        owner_id: int,
        expect: Literal["unfinished", "running", "done"] = "unfinished",
        retryable: bool | None = None,
    ) -> bool:
        """Transition the job to failed from the status ``expect`` names.

        ``unfinished``: queued or running (queued: the worker died before it
        could even claim the job). Never touches a terminal job, so one already
        cancelled by an external request is never clobbered.

        ``running``: the worker's own failure of a job it ran, which must never
        undo the stop's ``queued``.

        ``done``: a same-file conversion that committed, whose final file swap
        was refused and could not be taken back (``undo_inplace_conversion``):
        the next start checks the track and settles the job from what it finds,
        or keeps the row."""
        _require_owner(owner_id)
        suffix, params = _and_owner("owner_id", owner_id)
        status_clause = _FAILED_FROM[expect]
        with self._connection(commit=True) as conn:
            cursor = conn.execute(
                # Reason: spliced text is a fixed status clause from a literal table and the
                # owner suffix; values are bound.
                "UPDATE conversion_jobs SET status = 'failed', "  # noqa: S608
                "error_text = ?, retryable = ?, updated_at = unixepoch() "
                "WHERE id = ? AND " + status_clause + suffix,
                (error_text, retryable, job_id, *params),
            )
            return cursor.rowcount > 0

    def undo_inplace_conversion(
        self,
        job_id: int,
        uuid_id: str,
        journal_id: int,
        error_text: str,
        *,
        codec: str | None,
        bitrate_kbps: float | None,
        sample_rate_hz: int | None,
        channels: int | None,
        owner_id: int,
        file_size: int | None,
        retryable: bool | None = None,
    ) -> int | None:
        """One transaction that takes back an in-place ``complete_conversion_job``
        whose final file swap was refused (the original is still the track's
        file): the four intrinsic fields are written back as given (what they
        were before that commit; ``file_path`` never changed), ``file_size`` is
        the original's size (None when it could not be read), the revision is
        bumped (a client that read the committed row reads the track again), the
        journal row is deleted and the job goes done -> failed with
        ``error_text``. The audio identity stays marked stale from the commit:
        the worker hashes the file again.

        Only a conversion still as its commit left it is undone: the owner's
        job ``done`` and its own ``convert`` journal row still there. Otherwise
        nothing changes and None is returned. Returns the new revision."""
        _require_owner(owner_id)
        with self._connection(commit=True, immediate=True) as conn:
            pending = conn.execute(
                "SELECT 1 FROM conversion_jobs j "
                "JOIN tracks t ON t.uuid_id = j.uuid_id AND t.owner_id = j.owner_id "
                "JOIN edit_journal e ON e.uuid_id = j.uuid_id AND e.owner_id = j.owner_id "
                "WHERE j.id = ? AND j.uuid_id = ? AND j.owner_id = ? AND j.status = 'done' "
                "AND e.id = ? AND e.intent = 'convert'",
                (job_id, uuid_id, owner_id, journal_id),
            ).fetchone()
            if pending is None:
                return None
            revision = self._apply_conversion_result(
                conn,
                uuid_id,
                codec,
                bitrate_kbps,
                sample_rate_hz,
                channels,
                file_size=file_size,
            )
            conn.execute("DELETE FROM edit_journal WHERE id = ?", (journal_id,))
            conn.execute(
                "UPDATE conversion_jobs SET status = 'failed', error_text = ?, "
                "retryable = ?, updated_at = unixepoch() WHERE id = ?",
                (error_text, retryable, job_id),
            )
            return revision

    def settle_swapped_conversion_job(
        self,
        job_id: int,
        uuid_id: str,
        *,
        owner_id: int,
        error_text: str | None = None,
        retryable: bool | None = None,
    ) -> bool:
        """Settle a same-file conversion job whose swap startup recovery finished:
        done (text cleared) when ``error_text`` is None, else failed with that
        text. Only a failed or done job of ``uuid_id`` moves. Returns whether a
        row moved."""
        _require_owner(owner_id)
        suffix, params = _and_owner("owner_id", owner_id)
        status = "done" if error_text is None else "failed"
        with self._connection(commit=True) as conn:
            cursor = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "UPDATE conversion_jobs SET status = ?, error_text = ?, retryable = ?, "  # noqa: S608
                "updated_at = unixepoch() "
                "WHERE id = ? AND uuid_id = ? AND status IN ('failed', 'done')" + suffix,
                (
                    status,
                    error_text,
                    None if error_text is None else retryable,
                    job_id,
                    uuid_id,
                    *params,
                ),
            )
            return cursor.rowcount > 0

    def mark_conversion_job_cancelled(self, job_id: int, *, owner_id: int) -> bool:
        """Transition queued or running -> cancelled. Returns False if the
        job was already terminal (done/failed/cancelled)."""
        _require_owner(owner_id)
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection(commit=True) as conn:
            cursor = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "UPDATE conversion_jobs SET status = 'cancelled', "  # noqa: S608
                "updated_at = unixepoch() "
                "WHERE id = ? AND status IN ('queued', 'running')" + suffix,
                (job_id, *params),
            )
            return cursor.rowcount > 0

    def complete_conversion_job(
        self,
        job_id: int,
        uuid_id: str,
        codec: str,
        bitrate_kbps: float | None,
        sample_rate_hz: int | None,
        channels: int | None,
        file_path: str | None = None,
        inplace_journal: tuple[str, str] | None = None,
        *,
        owner_id: int,
        identity: "AudioIdentity | None" = None,
        audio_unchanged: bool = False,
        stat: tuple[int, int, int] | None = None,
        file_size: int | None,
    ) -> tuple[int, int | None]:
        """One transaction: mark the job done and write the probed intrinsic
        fields (+ file_path if the path changed). Raises
        ``ConversionJobNotRunning`` -- rolling back, so the track is untouched
        -- when the job is no longer 'running' (cancelled out-of-band), so a
        cancel the client saw succeed can never be followed by the conversion
        landing anyway.

        ``inplace_journal=(old_path, temp_path)`` also writes the same-path
        "convert" journal row on this commit, so for that case a journal row
        exists iff the DB advanced -- the invariant start-up recovery
        (``journal_settle``) relies on to redo the pending replace. That commit
        also marks the identity stale ('conversion', old digest cleared), so it
        never leaves the old digest ``current``. A non-None ``identity`` is written
        in the same transaction (None leaves it untouched) with ``stat``, the
        new master's snapshot (None stores NULL). ``file_size`` is the size of
        the file that becomes the master (the moved file, or the staged copy
        of an in-place swap), None when it cannot be read. Returns
        ``(revision, journal_id)``."""
        _require_owner(owner_id)
        suffix, params = _and_owner("owner_id", owner_id)
        with self._connection(commit=True) as conn:
            cursor = conn.execute(
                # Reason: only the fixed owner suffix is spliced; values are bound.
                "UPDATE conversion_jobs SET status = 'done', "  # noqa: S608
                "updated_at = unixepoch() WHERE id = ? AND status = 'running'" + suffix,
                (job_id, *params),
            )
            if cursor.rowcount == 0:
                raise ConversionJobNotRunning(job_id)
            revision = self._apply_conversion_result(
                conn,
                uuid_id,
                codec,
                bitrate_kbps,
                sample_rate_hz,
                channels,
                file_path,
                file_size=file_size,
            )
            # The original's bytes are no longer stored: adding that file again uploads it.
            conn.execute(
                "DELETE FROM uploaded_files WHERE owner_id = ? AND track_uuid = ?",
                (owner_id, uuid_id),
            )
            if identity is not None:
                self._write_conversion_identity_in(
                    conn, uuid_id, identity, audio_unchanged=audio_unchanged, stat=stat
                )
            journal_id = None
            if inplace_journal is not None:
                old_path, temp_path = inplace_journal
                journal_id = conn.execute(
                    "INSERT INTO edit_journal "
                    "(intent, uuid_id, old_path, new_path, temp_path, created_at, "
                    "owner_id) "
                    "SELECT 'convert', ?, ?, NULL, ?, unixepoch(), owner_id "
                    "FROM conversion_jobs WHERE id = ?",
                    (uuid_id, old_path, temp_path, job_id),
                ).lastrowid
                self._mark_audio_identity_stale_in(conn, uuid_id, "conversion")
            return revision, journal_id

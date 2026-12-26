"""The audio-identity row writers, inside a caller's transaction.

A base of ``DatabaseCore`` (``app/database/core.py``). It imports no part and
nothing from ``app.services`` at its top.
"""

from collections.abc import Mapping
from sqlite3 import Connection
from typing import TYPE_CHECKING, Any

from app.database.identity_states import (
    EXACT_NOT_COMPARABLE_STATES,
    FINGERPRINT_NOT_COMPARABLE_STATES,
    IDENTITY_COLUMNS,
    STALE_REASONS,
)
from app.database.revisions import FileFacts, Revisions

if TYPE_CHECKING:
    from app.models.identity_types import AudioIdentity


class IdentityWrites:
    """A track's audio-identity and fingerprint rows: transaction primitives of ``DatabaseCore``."""

    @staticmethod
    def _identity_column_values(identity: "AudioIdentity | None") -> dict[str, Any]:
        """Identity -> ``track_audio_identity`` value columns. A computed ``failed``
        hash and a missing identity are both ``exact_state='pending'`` with every
        identity value NULL (unknown, not failed). Only ``IDENTITY_COLUMNS`` are
        returned: a carried fingerprint (fp_* keys) is never an identity-table value."""
        # app.services imports this module
        from app.services.audio_identity import ExactUnavailable, identity_to_columns

        if identity is None or (
            isinstance(identity.exact, ExactUnavailable) and identity.exact.state == "failed"
        ):
            values: dict[str, Any] = dict.fromkeys(IDENTITY_COLUMNS)
            values["exact_state"] = "pending"
            return values
        columns = identity_to_columns(identity)
        return {name: columns[name] for name in IDENTITY_COLUMNS}

    @staticmethod
    def _bit_depth(identity: "AudioIdentity | None") -> int | None:
        """The bit depth an analysis found: None for a lossy file and without a result."""
        return IdentityWrites._identity_column_values(identity)["bits_per_sample"]

    @staticmethod
    def _record_worker_facts_in(conn: Connection, uuid_id: str, values: Mapping[str, Any]) -> None:
        """Record on the track what a worker step's identity ``values`` say of its
        file. An exact step carries the bit depth it found and a fresh stat of the
        file it read: its size heals a writer that missed one. A step without a
        stat heals nothing."""
        facts: FileFacts = {}
        if values.get("stat_size") is not None:
            facts["file_size"] = values["stat_size"]
        if "bits_per_sample" in values:
            facts["bits_per_sample"] = values["bits_per_sample"]
        Revisions._record_file_facts_in(conn, uuid_id, facts)

    @staticmethod
    def _drop_open_pairs_in(conn: Connection, uuid_id: str, kind: str) -> None:
        """Delete the track's ``open`` duplicate pairs of ``kind`` ('exact' or
        'fingerprint'), scoped to the track's owner, on the caller's connection
        (never commits). Dismissed pairs are never touched: they record the
        user's decision."""
        conn.execute(
            "DELETE FROM track_duplicate_candidates WHERE (uuid_a = ? OR uuid_b = ?) "
            "AND kind = ? AND status = 'open' "
            "AND owner_id = (SELECT owner_id FROM tracks WHERE uuid_id = ?)",
            (uuid_id, uuid_id, kind, uuid_id),
        )

    @staticmethod
    def _stat_columns(exact_state: str, stat: tuple[int, int, int] | None) -> dict[str, Any]:
        """The stat columns to store with an identity: the snapshot only when an
        identity value is written (exact state not 'pending'), else all NULL."""
        columns = ("stat_size", "stat_mtime_ns", "stat_inode")
        if stat is None or exact_state == "pending":
            return dict.fromkeys(columns)
        return dict(zip(columns, stat, strict=False))

    @staticmethod
    def _insert_audio_identity_in(
        conn: Connection,
        uuid_id: str,
        identity: "AudioIdentity | None",
        *,
        fingerprinter_present: bool,
        stat: tuple[int, int, int] | None = None,
    ) -> None:
        """Transaction primitive: (re)write a track's audio-identity row on the caller's
        connection (never opens, commits or closes one). A computed ``failed`` hash
        and a missing identity are both stored as ``exact_state='pending'`` with
        every identity value NULL (unknown, not failed); the worker retries. A
        precomputed print (``identity.fingerprint`` is a ``FingerprintIdentity``,
        e.g. an upload's staged identity) is stored in the same transaction through
        ``_write_fingerprint_in``; otherwise fp_state is 'pending' with a
        fingerprinter, else 'unavailable'. match_state is 'pending' either way.
        A track written as exact 'unsupported' loses its open exact pairs in the
        same transaction (it can no longer be compared; dismissed pairs stay).
        ``stat`` (size, mtime_ns, inode of the master the identity describes) is
        stored only when an identity value is written; otherwise, or when None,
        the stat columns are NULL (unknown)."""
        # app.services imports this module
        from app.services.audio_identity import FingerprintIdentity, fingerprint_to_columns

        values = IdentityWrites._identity_column_values(identity)
        values["fp_state"] = "pending" if fingerprinter_present else "unavailable"
        values["fp_algorithm"] = None
        values.update(match_state="pending", priority=0, attempts=0, next_attempt_at=None)
        values.update(IdentityWrites._stat_columns(values["exact_state"], stat))
        names = list(values)
        conn.execute(
            # Reason: Column names are the keys of the identity column dict built in code; values
            # are bound.
            f"INSERT INTO track_audio_identity (uuid_id, generation, {', '.join(names)}) "  # noqa: S608
            f"VALUES (?, 1, {', '.join('?' * len(names))}) "
            f"ON CONFLICT(uuid_id) DO UPDATE SET generation = generation + 1, "
            f"{', '.join(f'{n} = excluded.{n}' for n in names)}",
            (uuid_id, *values.values()),
        )
        if values["exact_state"] in EXACT_NOT_COMPARABLE_STATES:
            IdentityWrites._drop_open_pairs_in(conn, uuid_id, "exact")
        if identity is not None and isinstance(identity.fingerprint, FingerprintIdentity):
            IdentityWrites._write_fingerprint_in(
                conn, uuid_id, fingerprint_to_columns(identity.fingerprint)
            )

    @staticmethod
    def _mark_audio_identity_stale_in(conn: Connection, uuid_id: str, reason: str) -> bool:
        """Transaction primitive: the audio bytes changed, so bump ``generation`` and
        send the exact layer and the match back to pending. The exact digest is
        kept only for 'tag_write' (the audio did not change). For 'conversion'
        / 'settle' the audio changed, so the digest is cleared (unknown until
        recomputed, never a wrong exact match), open exact pairs are dropped,
        and the fingerprint is re-pended unless it is 'unavailable' (a mark
        never claims a fingerprinter exists); the track's bit depth is unknown
        again too. Returns whether a row existed; never inserts one."""
        if reason not in STALE_REASONS:
            raise ValueError(f"unknown audio identity stale reason {reason!r}")
        fp_state = (
            "fp_state"
            if reason == "tag_write"
            else "CASE WHEN fp_state = 'unavailable' THEN fp_state ELSE 'pending' END"
        )
        clear_digest = "" if reason == "tag_write" else "exact_kind = NULL, exact_digest = NULL, "
        cursor = conn.execute(
            # Reason: Both fragments are chosen between literals by the reason, which is checked
            # above.
            "UPDATE track_audio_identity SET generation = generation + 1, "  # noqa: S608
            "exact_state = 'pending', match_state = 'pending', priority = 0, "
            "attempts = 0, next_attempt_at = NULL, failure_reason = NULL, "
            f"{clear_digest}fp_state = {fp_state} WHERE uuid_id = ?",
            (uuid_id,),
        )
        if cursor.rowcount > 0 and reason != "tag_write":
            IdentityWrites._drop_open_pairs_in(conn, uuid_id, "exact")
            Revisions._record_file_facts_in(conn, uuid_id, {"bits_per_sample": None})
        return cursor.rowcount > 0

    @staticmethod
    def _write_conversion_identity_in(
        conn: Connection,
        uuid_id: str,
        identity: "AudioIdentity | None",
        *,
        audio_unchanged: bool,
        stat: tuple[int, int, int] | None = None,
    ) -> bool:
        """Transaction primitive: store the identity a conversion computed. UPDATE only
        (False if there is no row). Bumps ``generation``, keeps the fingerprint
        when the audio is unchanged (except a print failed only with the exact
        hash, which is re-pended), else re-pends it unless 'unavailable'; and
        sends the match back to pending. A fingerprint carried by ``identity`` is
        ignored (``_identity_column_values`` returns identity columns only). When
        the stored exact state is 'unsupported' the track's open exact pairs are
        removed in the same transaction (dismissed pairs stay). The old stat
        snapshot described the old master: it is replaced by ``stat`` (the new
        master's, stored only when an identity value is written), else NULL.
        The track's ``file_size`` is written from ``stat`` too (NULL without one),
        and its bit depth from ``identity``: those of the placed file, never the
        old master's."""
        values = IdentityWrites._identity_column_values(identity)
        Revisions._record_file_facts_in(
            conn,
            uuid_id,
            {
                "file_size": None if stat is None else stat[0],
                "bits_per_sample": values["bits_per_sample"],
            },
        )
        values.update(match_state="pending", priority=0, attempts=0, next_attempt_at=None)
        values.update(IdentityWrites._stat_columns(values["exact_state"], stat))
        sets = [f"{n} = ?" for n in values]
        if not audio_unchanged:
            sets.append(
                "fp_state = CASE WHEN fp_state = 'unavailable' THEN fp_state ELSE 'pending' END"
            )
        else:
            # A print failed only because the exact hash could not be made
            # (stored exact 'failed', or 'pending' again after a tag-edit mark) is retried
            # now that a current exact hash is written, as the worker's own exact compute
            # would (``_fp_after_exact``). SET reads the old row, so exact_state is the
            # stored one. A print that failed on its own (exact 'current') is kept.
            sets.append(
                "fp_state = CASE WHEN fp_state = 'failed' AND exact_state IN ('failed', 'pending') "
                "THEN 'pending' ELSE fp_state END"
            )
        cursor = conn.execute(
            # Reason: Column names are the keys of the identity column dict built in code; values
            # are bound.
            f"UPDATE track_audio_identity SET generation = generation + 1, {', '.join(sets)} "  # noqa: S608
            "WHERE uuid_id = ?",
            (*values.values(), uuid_id),
        )
        if cursor.rowcount > 0 and values["exact_state"] in EXACT_NOT_COMPARABLE_STATES:
            IdentityWrites._drop_open_pairs_in(conn, uuid_id, "exact")
        return cursor.rowcount > 0

    _FINGERPRINT_WRITE_STATES = frozenset({"current", "low_information", "too_short", "failed"})

    @classmethod
    def _check_fingerprint(cls, fp: Mapping[str, Any]) -> None:
        """ValueError unless ``fp`` is a writable fingerprint-layer result."""
        state = fp.get("fp_state")
        if state not in cls._FINGERPRINT_WRITE_STATES:
            raise ValueError(f"fp_state not writable: {state!r}")
        if not fp.get("fp_algorithm"):
            raise ValueError("fingerprint needs fp_algorithm")
        if state in ("current", "low_information"):
            duration = fp.get("fp_duration_s")
            if (
                not fp.get("fp_backend")
                or not isinstance(fp.get("fp_data"), (bytes, bytearray))
                or fp.get("fp_item_count") is None
                or isinstance(duration, bool)
                or not isinstance(duration, (int, float))
                or not duration > 0
            ):
                raise ValueError("malformed fingerprint")

    @classmethod
    def _write_fingerprint_in(cls, conn: Connection, uuid_id: str, fp: Mapping[str, Any]) -> None:
        """Validate, then write the identity row's fp_state/fp_algorithm (and
        match_state = 'pending' when the state is 'current') and the
        track_audio_fingerprint row, on ``conn`` (the caller's transaction). A
        state of too_short or low_information also removes the track's open
        fingerprint pairs; a failed print (unknown) keeps them. Dismissed pairs
        stay, and matching recreates open ones if the print becomes current again."""
        cls._check_fingerprint(fp)
        state = fp["fp_state"]
        conn.execute(
            "UPDATE track_audio_identity SET fp_state = ?, fp_algorithm = ?, "
            "match_state = CASE WHEN ? = 'current' THEN 'pending' ELSE match_state END "
            "WHERE uuid_id = ?",
            (state, fp["fp_algorithm"], state, uuid_id),
        )
        if state in ("current", "low_information"):
            conn.execute(
                "INSERT INTO track_audio_fingerprint "
                "(uuid_id, backend, algorithm, duration_s, item_count, data) "
                "VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(uuid_id) DO UPDATE SET "
                "backend = excluded.backend, "
                "algorithm = excluded.algorithm, duration_s = excluded.duration_s, "
                "item_count = excluded.item_count, data = excluded.data",
                (
                    uuid_id,
                    fp["fp_backend"],
                    fp["fp_algorithm"],
                    float(fp["fp_duration_s"]),
                    fp["fp_item_count"],
                    bytes(fp["fp_data"]),
                ),
            )
        else:
            conn.execute("DELETE FROM track_audio_fingerprint WHERE uuid_id = ?", (uuid_id,))
        if state in FINGERPRINT_NOT_COMPARABLE_STATES:
            cls._drop_open_pairs_in(conn, uuid_id, "fingerprint")

"""Helpers for the deletion recovery tests: crash the real executor at a seam,
then run recovery on a fresh ``Database`` over the same file (an independent
connection, like a restarted process)."""

import shutil
import sqlite3
from collections.abc import Callable
from typing import Unpack

import pytest

from app.database import DatabaseContext
from app.database.database import Database
from app.services import deletion_recovery
from app.services.deletion_recovery import DeletionJanitor
from app.services.deletion_worker import DeletionExecutor
from app.services.track_locks import TrackLocks
from app.services.upload_publish import SimulatedCrash
from tests.deletion_world import (
    MasterKeywords,
    World,
    accept_job,
    add_master,
    files_under,
    journal,
    make_executor,
    revision,
)
from tests.schema_fixtures import INIT_SQL

NEW_BOOT = "boot-after-restart"


def crash_at(point: str) -> Callable[[str], None]:
    def seam(name: str) -> None:
        if name == point:
            raise SimulatedCrash(point)

    return seam


def run_until_crash(world: World, point: str, **overrides: object) -> None:
    with pytest.raises(SimulatedCrash):
        make_executor(world, seam=crash_at(point), **overrides).run_one()


def restarted_db(world: World) -> Database:
    return Database(
        DatabaseContext(database_path=world.db.context.database_path, init_sql_path=INIT_SQL)
    )


def janitor(world: World, seam: Callable[[str], None] | None = None) -> DeletionJanitor:
    """The janitor of a restarted process: its own connection and boot id."""
    database = restarted_db(world)
    executor = DeletionExecutor(
        database,
        music_library_dir=world.music,
        track_locks=world.locks,
        cover_art=world.cover_art,
        cache=world.cache,
        default_cache=world.default_cache,
        boot_id=NEW_BOOT,
        lock_timeout_s=0,
        seam=seam,
    )
    return DeletionJanitor(database, executor=executor, music_library_dir=world.music)


def recover(
    world: World, *, locks: TrackLocks | None = None, database: Database | None = None
) -> None:
    deletion_recovery.reconcile_deletion_journals(
        database or restarted_db(world),
        music_library_dir=world.music,
        track_locks=locks or TrackLocks(),
        boot_id=NEW_BOOT,
    )


def crashed_at(
    world: World,
    point: str,
    rel: str = "Portishead/Dummy/01 Mysterons.flac",
    *,
    owner: int | None = None,
    **kwargs: Unpack[MasterKeywords],
) -> tuple[str, int | None, str]:
    """A one-track job of ``owner`` crashed at ``point``: (uuid, revision, op)."""
    uuid_id = add_master(world, rel, owner=owner, **kwargs)
    rev = revision(world, uuid_id)
    op = accept_job(world, (uuid_id, rev), owner=owner)
    run_until_crash(world, point)
    assert journal(world, uuid_id) is not None
    return uuid_id, rev, op


class DatabaseSnapshot:
    """A power cut that loses the last commits. ``take()`` copies
    the database (SQLite's backup API: every committed row, WAL included) at a
    seam before a commit; ``restore()`` puts that copy back with no WAL, so the
    commits made after ``take()`` are lost while every file operation stays.
    Only files inside the test's own temporary directory are touched."""

    def __init__(self, world: World) -> None:
        self._path = world.db.context.database_path
        # Named like the database so ``disk()`` leaves it out.
        self._copy = self._path.with_name(self._path.name + ".snapshot")
        self.taken = False

    def take(self) -> None:
        source = sqlite3.connect(self._path)
        target = sqlite3.connect(self._copy)
        try:
            source.backup(target)
        finally:
            target.close()
            source.close()
        self.taken = True

    def restore(self) -> None:
        assert self.taken, "the snapshot seam was never reached"
        for suffix in ("-wal", "-shm"):
            sidecar = self._path.with_name(self._path.name + suffix)
            if sidecar.exists():
                sidecar.unlink()
        shutil.copyfile(self._copy, self._path)


def snapshot_then_crash(
    snapshot: DatabaseSnapshot, *, take_at: str, crash_at_point: str | None = None
) -> Callable[[str], None]:
    """A seam that takes ``snapshot`` at ``take_at`` and, if given, stops the
    executor dead at ``crash_at_point`` (a later seam)."""

    def seam(name: str) -> None:
        if name == take_at:
            snapshot.take()
        if name == crash_at_point:
            raise SimulatedCrash(name)

    return seam


def disk(world: World) -> dict[str, bytes]:
    """Every regular file under the test root except the database itself."""
    return {
        name: data
        for name, data in files_under(world.tmp).items()
        if not name.startswith("db.sqlite")
    }

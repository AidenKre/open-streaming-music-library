"""Two importers at once, on two threads, sharing one publisher and one cover
art manager: two files that share cover art and an album folder both arrive,
on a library that takes hard links and on one that refuses them (the copy and
the move fallback); two imports whose final names collide never replace each
other's file; and the operator's fallback line is written once per process.

No sleeps: a thread test waits on an event, a barrier or a join (bounded).
"""

import errno
import hashlib
import logging
import os
import threading
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn, Self, TypedDict, Unpack

import pytest

from app.services import organizer
from app.services.upload_commit import _ClaimState
from app.services.upload_publish import _FALLBACK_LINES
from app.services.work_pool import WorkLevel
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import sql
from tests.rows import must
from tests.upload_commit_fixtures import FakeArt, accept, journal, make_commit_worker, ready_item
from tests.upload_publish_fixtures import make_publisher, track_row
from tests.upload_recovery_fixtures import art_ids, art_manager, png
from tests.upload_validation_fixtures import FakeProbe, ProbeKwargs, detected, item_row

WAIT_S = 10  # an upper bound only; every wait ends on an event
FAILED_MESSAGE = "The import could not be prepared. Try again."


class _AcceptOptions(TypedDict, total=False):
    edits: dict | None
    write_tags: bool
    acks: str
    op: str | None
    track: str | None
    ext: str
    created_at: int
    lease: str | None


# links taken, the copy, the move; named ids, as the errno numbers differ by system
LINK_CASES = [
    pytest.param(None, id="None"),
    pytest.param(errno.EXDEV, id="EXDEV"),
    pytest.param(errno.ENOTSUP, id="ENOTSUP"),
]


def refuse_links(monkeypatch: pytest.MonkeyPatch, err: int | None) -> None:
    if err is None:
        return

    def link(src: object, dst: object, *args: object, **kwargs: object) -> NoReturn:
        raise OSError(err, os.strerror(err))

    monkeypatch.setattr(organizer.os, "link", link)


def sha(path: Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class MeetInProbe(FakeProbe):
    """Both imports wait for each other inside their probe, so they run at once."""

    def __init__(self, barrier: threading.Barrier, result: dict | None) -> None:
        super().__init__(result)
        self._barrier = barrier

    def __call__(self, path: Path, **kwargs: Unpack[ProbeKwargs]) -> dict:
        self._barrier.wait(WAIT_S)
        return super().__call__(path, **kwargs)


class Importers:
    """Two importers (instances 0 and 1), one shared publisher and cover art manager."""

    def __init__(
        self,
        db: OwnedTestDatabase,
        music: Path,
        *,
        seam: Callable[[str], None] | None = None,
        results: list[dict] | None = None,
    ) -> None:
        self.db = db
        self.cover_art = art_manager(db, music.parent / "art")
        self.image = png()
        self.publisher = make_publisher(
            db, music, cover_art=self.cover_art, seam=seam, extract_art=FakeArt(self.image)
        )
        self.outcomes: dict[int, str] = {}
        self.handed = {}  # instance -> operation handed to the publisher
        self.done = {}  # operation -> set when its publish returned
        barrier = threading.Barrier(2)
        results = results or [{**detected(), "has_album_art": True}] * 2
        self.workers = [
            make_commit_worker(
                db,
                music,
                instance=n,
                probe=MeetInProbe(barrier, results[n]),
                art=FakeArt(self.image),
                cover_art=self.cover_art,
                after_prepared=self._hand(n),
            )
            for n in range(2)
        ]

    def _hand(self, n: int) -> Callable[[dict], str]:
        def hand(prepared: dict) -> str:
            self.handed[n] = prepared["operation_uuid"]
            try:
                return self.publisher(prepared)
            finally:
                self.done.setdefault(prepared["operation_uuid"], threading.Event()).set()

        return hand

    def run(self) -> None:
        def one(n: int) -> None:
            # Two claims at once may both find the same journal first; the one
            # that loses it under the lock answers idle and claims again.
            for _ in range(20):
                outcome = self.workers[n].process_one()
                if outcome != "idle":
                    break
            assert isinstance(outcome, str)
            self.outcomes[n] = outcome

        threads = [threading.Thread(target=one, args=(n,)) for n in range(2)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(WAIT_S)
        assert not any(thread.is_alive() for thread in threads), self.outcomes


def committed(
    db: OwnedTestDatabase, music: Path, content: bytes, **kwargs: Unpack[_AcceptOptions]
) -> dict:
    return accept(db, ready_item(db, music / ".uploads", content=content), **kwargs)


@pytest.mark.parametrize("refused", LINK_CASES)
def test_two_importers_sharing_art_and_an_album_folder_both_import(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch, refused: int | None
) -> None:
    refuse_links(monkeypatch, refused)
    first = committed(db, music, b"audio-first")
    second = committed(db, music, b"audio-second-one")
    importers = Importers(db, music)

    importers.run()

    assert importers.outcomes == {0: "imported", 1: "imported"}
    finals = []
    for commit, content in ((first, b"audio-first"), (second, b"audio-second-one")):
        assert item_row(db, commit)["state"] == "imported"
        final = Path(must(track_row(db, commit["track"]))["file_path"])
        assert final.is_file() and sha(final) == hashlib.sha256(content).hexdigest()
        finals.append(final)
    assert finals[0] != finals[1] and finals[0].parent == finals[1].parent
    assert sorted(p.name for p in finals[0].parent.iterdir()) == sorted(p.name for p in finals)
    [art] = art_ids(db)
    assert [
        r["cover_art_id"]
        for r in sql(db, "SELECT cover_art_id FROM trackmetadata ORDER BY uuid_id")
    ] == [art, art]


@pytest.mark.parametrize("refused", LINK_CASES)
def test_two_importers_whose_final_names_collide_never_replace_each_others_file(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch, refused: int | None
) -> None:
    refuse_links(monkeypatch, refused)
    first = committed(db, music, b"audio-first")
    second = committed(db, music, b"audio-second-one", track=first["track"])  # the same final name
    moved = []
    real_moved: Callable[..., bool] = db.mark_upload_commit_moved

    def mark_moved(**kwargs: object) -> bool:
        moved.append(kwargs["operation_uuid"])
        return real_moved(**kwargs)

    db.mark_upload_commit_moved = mark_moved
    holder = {}

    def seam(name: str) -> None:
        # The import that placed its file waits before its insert until the
        # other one has met the taken name and recorded its failure.
        if name == "before_insert_commit":
            other = next(op for op in (first["op"], second["op"]) if op != moved[0])
            holder["waited"] = importers.done.setdefault(other, threading.Event()).wait(WAIT_S)

    importers = Importers(db, music, seam=seam)

    importers.run()

    assert holder["waited"] is True
    assert sorted(importers.outcomes.values()) == ["failed", "imported"]
    [winner_op] = moved
    winner, loser = (first, second) if winner_op == first["op"] else (second, first)
    final = Path(journal(db, winner)["final_path"])
    assert must(track_row(db, winner["track"]))["file_path"] == str(final)
    expected = hashlib.sha256(
        b"audio-first" if winner is first else b"audio-second-one"
    ).hexdigest()
    assert final.is_file() and sha(final) == expected
    # The other ends as the collision it is today: failed, nothing of the first's removed.
    assert journal(db, loser)["state"] == "failed"
    assert (item_row(db, loser)["state"], item_row(db, loser)["error_message"]) == (
        "review_ready",
        FAILED_MESSAGE,
    )
    assert not loser["work"].exists() and loser["source"].is_file()
    assert [p.name for p in final.parent.iterdir() if not p.name.startswith(".")] == [final.name]
    assert len(art_ids(db)) == 1


class FallbackSchedule:
    """The fallback check's own record, owned by this test: each membership
    answer of the logged-modes set, and each time a caller met the real lock
    held, in order. Each is recorded before it signals. The first caller to
    read the set is held after its read until the other caller has met the
    lock held or has read the set itself."""

    def __init__(self) -> None:
        self.events = []  # "contended", or the membership answer (True: found)
        self.gate = threading.Event()
        self.released = None  # the held caller's wait: True when the other caller signalled
        self._signalled = False
        self._guard = threading.Lock()

    def record(self, event: str | bool) -> None:
        with self._guard:
            self.events.append(event)
            held = event != "contended" and self.answers == [event]
            if not held:
                self._signalled = True
                self.gate.set()
        if held:
            self.released = self.gate.wait(WAIT_S) and self._signalled

    @property
    def answers(self) -> list:
        return [event for event in self.events if event != "contended"]


class LoggedModesSpy(set):
    """The publisher's set of fallback modes already logged; records each answer."""

    def __init__(self, schedule: FallbackSchedule) -> None:
        super().__init__()
        self._schedule = schedule

    def __contains__(self, mode: object) -> bool:
        found = super().__contains__(mode)
        self._schedule.record(found)
        return found


class FallbackLockSpy:
    """The publisher's real fallback lock; records a caller that finds it held."""

    def __init__(self, lock: threading.Lock, schedule: FallbackSchedule) -> None:
        self._lock = lock
        self._schedule = schedule

    def __enter__(self) -> Self:
        if not self._lock.acquire(blocking=False):
            self._schedule.record("contended")
            if not self._lock.acquire(timeout=WAIT_S):
                raise RuntimeError("the fallback lock was never released")
        return self

    def __exit__(self, *exc: object) -> bool:
        self._lock.release()
        return False


def test_two_importers_falling_back_at_once_write_the_operator_line_once(
    db: OwnedTestDatabase,
    music: Path,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    refuse_links(monkeypatch, errno.ENOTSUP)
    caplog.set_level(logging.WARNING)
    results = [
        {**detected(), "has_album_art": True, "tags": {**detected()["tags"], "album": album}}
        for album in ("One", "Two")
    ]
    first = committed(db, music, b"audio-first")
    second = committed(db, music, b"audio-second-one")
    importers = Importers(db, music, results=results)
    schedule = FallbackSchedule()
    importers.publisher._fallback_logged = LoggedModesSpy(schedule)
    importers.publisher._fallback_lock = FallbackLockSpy(
        importers.publisher._fallback_lock, schedule
    )
    claims = threading.Lock()  # one claim at a time, so each importer claims its own journal
    for worker in importers.workers:

        def claim(
            level: WorkLevel | None, real: Callable[..., _ClaimState | None] = worker.claim
        ) -> _ClaimState | None:
            with claims:
                return real(level)

        worker.claim = claim

    def one(n: int) -> None:
        outcome = importers.workers[n].process_one()
        assert isinstance(outcome, str)
        importers.outcomes[n] = outcome

    threads = [threading.Thread(target=one, args=(n,)) for n in range(2)]
    try:
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(WAIT_S)
    finally:
        schedule.gate.set()  # a held caller never outlives the test
        for thread in threads:
            thread.join(WAIT_S)
    assert not any(thread.is_alive() for thread in threads), importers.outcomes

    assert importers.outcomes == {0: "imported", 1: "imported"}
    assert (
        Path(must(track_row(db, first["track"]))["file_path"]).parent
        != Path(must(track_row(db, second["track"]))["file_path"]).parent
    )
    lines = [r for r in caplog.records if r.getMessage() == _FALLBACK_LINES["rename"]]
    assert len(lines) == 1, schedule.events
    assert schedule.released is True
    assert schedule.answers == [False, True] and schedule.events.count("contended") == 1


class Cut(Exception):
    """The failure a test hook raises inside the first import."""


class ArtNamedElsewhere:
    """Two importers run one after the other, their order fixed by hooks: the
    first (A) creates the art and fails at one of the three places that give
    art back; with ``other_journal`` the second (B) has journalled the same
    art before A fails, and B is published only after A's failure."""

    def __init__(
        self,
        db: OwnedTestDatabase,
        music: Path,
        monkeypatch: pytest.MonkeyPatch,
        *,
        site: str,
        other_journal: bool,
    ) -> None:
        self.db = db
        self.cover_art = art_manager(db, music.parent / "art")
        image = png()
        self.publish_reads = FakeArt(image)  # the publisher's read of the cover from the final file
        self.fail_publish = False

        def publisher_seam(name: str) -> None:
            if name == "before_link" and self.fail_publish:
                raise Cut()

        self.publisher = make_publisher(
            db, music, cover_art=self.cover_art, extract_art=self.publish_reads, seam=publisher_seam
        )
        self.second_prepared: dict | None = None
        self.other_journal = other_journal
        result = {**detected(), "has_album_art": True}

        def stash(prepared: dict) -> str:
            self.second_prepared = prepared
            return "prepared"

        self.second = make_commit_worker(
            db,
            music,
            instance=1,
            probe=FakeProbe(result),
            art=FakeArt(image),
            cover_art=self.cover_art,
            after_prepared=stash,
        )
        self.unrecorded_op = None
        record: Callable[..., bool] = db.record_upload_commit_art

        def record_art(**kwargs: object) -> bool:
            if kwargs["operation_uuid"] == self.unrecorded_op:
                return False
            return record(**kwargs)

        monkeypatch.setattr(db, "record_upload_commit_art", record_art)

        def seam(name: str) -> None:
            if site == "fail" and name == "before_prepared_journal":
                self._second_journals()
                raise Cut()
            if site == "unrecorded" and name == "after_art_registered":
                self._second_journals()
                [row] = sql(
                    db,
                    "SELECT operation_uuid FROM upload_commit_journal"
                    " WHERE state = 'committing' AND cover_art_id IS NULL",
                )
                self.unrecorded_op = row["operation_uuid"]

        def publish_failing(prepared: dict) -> str:
            self._second_journals()
            self.fail_publish = True
            try:
                return self.publisher(prepared)
            finally:
                self.fail_publish = False

        self.first = make_commit_worker(
            db,
            music,
            instance=0,
            probe=FakeProbe(result),
            art=FakeArt(image),
            cover_art=self.cover_art,
            seam=seam,
            after_prepared=publish_failing if site == "publish" else None,
        )

    def _second_journals(self) -> None:
        if self.other_journal:
            assert self.second.process_one() == "prepared"


@pytest.mark.parametrize("site", ["fail", "unrecorded", "publish"])
def test_art_another_journal_names_survives_the_first_importer_failing(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch, site: str
) -> None:
    first = committed(db, music, b"audio-first")
    second = committed(db, music, b"audio-second-one")
    run = ArtNamedElsewhere(db, music, monkeypatch, site=site, other_journal=True)

    assert run.first.process_one() in ("failed", "error")
    [art] = art_ids(db)
    assert must(run.cover_art.get_album_art(art)).is_file()

    assert run.publisher(must(run.second_prepared)) == "imported"
    assert run.publish_reads.calls == []  # no second read of the cover from the file
    assert art_ids(db) == [art] and must(run.cover_art.get_album_art(art)).is_file()
    imported = [c for c in (first, second) if item_row(db, c)["state"] == "imported"]
    assert [c["op"] for c in imported] == [must(run.second_prepared)["operation_uuid"]]
    assert [r["cover_art_id"] for r in sql(db, "SELECT cover_art_id FROM trackmetadata")] == [art]


@pytest.mark.parametrize("site", ["fail", "unrecorded", "publish"])
def test_the_failing_imports_own_art_is_removed_when_no_other_journal_names_it(
    db: OwnedTestDatabase, music: Path, monkeypatch: pytest.MonkeyPatch, site: str
) -> None:
    committed(db, music, b"audio-first")
    run = ArtNamedElsewhere(db, music, monkeypatch, site=site, other_journal=False)
    files = music.parent / "art"

    assert run.first.process_one() in ("failed", "error")
    assert art_ids(db) == []
    assert not files.exists() or [p for p in files.rglob("*") if p.is_file()] == []


def test_a_prune_between_the_placement_check_and_its_folder_creation_does_not_fail_the_import(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Another importer's prune removes the artist folder the placement has just
    made, before the album folder below it is made."""
    root = tmp_path / "library"
    root.mkdir()
    source = tmp_path / "work.flac"
    source.write_bytes(b"audio")
    artist = root / "Artist"
    final = artist / "Album" / "01 Song.flac"
    real_mkdir: Callable[..., None] = os.mkdir
    pruned = []

    def mkdir(path: str | os.PathLike[str], *args: object, **kwargs: object) -> None:
        # The album folder is about to be made and its artist folder is still
        # empty: the other importer's prune of that folder runs now.
        if (
            Path(path) == final.parent
            and not pruned
            and artist.is_dir()
            and not any(artist.iterdir())
        ):
            organizer.prune_empty_dirs(artist, root)
            pruned.append(artist)
        return real_mkdir(path, *args, **kwargs)

    monkeypatch.setattr(os, "mkdir", mkdir)

    placed = organizer.place_no_replace(source, final, in_use=lambda p: False)

    assert pruned == [artist]
    assert placed == "linked"
    assert final.is_file() and final.read_bytes() == b"audio"

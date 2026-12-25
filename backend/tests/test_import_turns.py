"""The threads of the personal import folders' watcher go to the folders in turn, and
archives never hold more than half of them. The real watcher runs on its real threads;
each import is held until the test lets it go, so every order here is exact."""

import random
import threading
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest
from watchdog.events import FileCreatedEvent

from app.services import file_watcher
from app.services.file_watcher import FileWatcher
from app.services.import_outcome import ImportOutcome

pytestmark = pytest.mark.usefixtures("virtual_stability")

type MakeWatcher = Callable[..., tuple[FileWatcher, "_HeldImports"]]


class _HeldImports:
    """The watcher's ``on_file``: notes each start, and ends an import when told to."""

    def __init__(self) -> None:
        self.started: list[str] = []
        self.archives_at_once = 0
        self._archives = 0
        self._let_go: set[str] = set()
        self._all = False
        self._changed = threading.Condition()

    def __call__(self, path: Path) -> ImportOutcome:
        name, archive = path.name, path.suffix == ".zip"
        with self._changed:
            self.started.append(name)
            self._archives += archive
            self.archives_at_once = max(self.archives_at_once, self._archives)
            self._changed.notify_all()
            self._changed.wait_for(lambda: self._all or name in self._let_go, 10)
            self._archives -= archive
        path.unlink()
        return ImportOutcome.IMPORTED

    def wait_started(self, count: int) -> list[str]:
        """The files started so far, once there are ``count``."""
        with self._changed:
            assert self._changed.wait_for(lambda: len(self.started) >= count, 5), self.started
            return list(self.started)

    def next_after(self, name: str) -> str:
        """End the import of ``name``; the file that starts then."""
        with self._changed:
            count = len(self.started)
            self._let_go.add(name)
            self._changed.notify_all()
        return self.wait_started(count + 1)[count]

    def let_all_go(self) -> None:
        with self._changed:
            self._all = True
            self._changed.notify_all()


@pytest.fixture
def make_watcher(tmp_path: Path) -> Iterator[MakeWatcher]:
    made: list[tuple[FileWatcher, _HeldImports]] = []

    def make(*, threads: int, personal: bool = True) -> tuple[FileWatcher, _HeldImports]:
        imports = _HeldImports()
        watcher = FileWatcher(
            tmp_path,
            imports,
            pool=None,
            threads=threads,
            quiet_window_s=file_watcher.STABILITY_QUIET_WINDOW_S,
            poll_s=0.2,
            follow_folder_links=personal,
        )
        made.append((watcher, imports))
        return watcher, imports

    yield make
    for watcher, imports in made:
        imports.let_all_go()
        watcher.executor.shutdown(wait=True, cancel_futures=True)


def _drop(watcher: FileWatcher, folder: str, *names: str) -> None:
    """The files appear in ``folder``, one after the other."""
    for name in names:
        path = watcher.import_dir / folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"audio")
        watcher.on_created(FileCreatedEvent(str(path)))


def test_a_file_of_another_person_is_next_after_the_files_that_run(
    make_watcher: MakeWatcher,
) -> None:
    watcher, imports = make_watcher(threads=2)
    songs = [f"a{i:02d}.flac" for i in range(20)]
    _drop(watcher, "zoe", *songs)
    assert sorted(imports.wait_started(2)) == songs[:2]
    _drop(watcher, "adam", "b.flac")

    assert imports.next_after(songs[0]) == "b.flac"
    assert imports.next_after("b.flac") == songs[2]
    assert [imports.next_after(song) for song in songs[2:19]] == songs[3:]


def test_a_person_who_drops_files_one_at_a_time_passes_nobody_twice(
    make_watcher: MakeWatcher,
) -> None:
    """A folder that was empty for a moment has not forgotten its last turn; the same folder
    written in capitals is the same person's."""
    watcher, imports = make_watcher(threads=1)
    _drop(watcher, "sam", "s1.flac")
    imports.wait_started(1)
    _drop(watcher, "alex", "x1.flac", "x2.flac")
    _drop(watcher, "kim", "k1.flac", "k2.flac")

    _drop(watcher, "SAM", "s2.flac")
    order = [imports.next_after("s1.flac")]
    for _ in range(4):
        order.append(imports.next_after(order[-1]))

    assert order == ["x1.flac", "k1.flac", "s2.flac", "x2.flac", "k2.flac"]


def test_over_many_drops_the_folder_that_waited_longest_for_a_turn_is_next(
    make_watcher: MakeWatcher,
) -> None:
    watcher, imports = make_watcher(threads=1)
    chance = random.Random(58)
    folders = ["ann", "bob", "cat", "dan"]
    waiting: dict[str, list[str]] = {folder: [] for folder in folders}
    last_turn = dict.fromkeys(folders, 0)
    _drop(watcher, "ann", "ann-first.flac")
    [running] = imports.wait_started(1)
    last_turn["ann"] = 1

    for turn in range(2, 120):
        for number in range(chance.randint(1, 2)):
            [folder] = chance.choices(folders, weights=[5, 3, 1, 1])  # the last two are often empty
            waiting[folder].append(f"{folder}-{turn}-{number}.flac")
            _drop(watcher, folder, waiting[folder][-1])
        running = imports.next_after(running)
        folder = running.split("-")[0]
        assert running == waiting[folder].pop(0), "the files of one folder keep their order"
        others = [last_turn[other] for other in folders if waiting[other]]
        assert last_turn[folder] <= min(others, default=turn)
        last_turn[folder] = turn


def test_waiting_archives_leave_half_of_the_threads_to_songs(make_watcher: MakeWatcher) -> None:
    watcher, imports = make_watcher(threads=8)
    archives = [f"a{i:02d}.zip" for i in range(10)]
    _drop(watcher, "zoe", *archives)
    assert sorted(imports.wait_started(4)) == archives[:4]
    _drop(watcher, "adam", "b.flac")

    assert imports.wait_started(5)[4] == "b.flac"
    assert imports.next_after(archives[0]) == archives[4]
    imports.let_all_go()
    assert sorted(imports.wait_started(11)) == [*archives, "b.flac"]
    assert imports.archives_at_once == 4


def test_the_shared_folder_is_one_line_in_which_songs_pass_only_archives_that_must_wait(
    make_watcher: MakeWatcher,
) -> None:
    watcher, imports = make_watcher(threads=2, personal=False)
    _drop(watcher, "x", "1.zip", "2.zip", "3.flac", "4.flac")
    _drop(watcher, "y", "5.flac")
    assert sorted(imports.wait_started(2)) == ["1.zip", "3.flac"]

    assert imports.next_after("3.flac") == "4.flac"
    assert imports.next_after("1.zip") == "2.zip"
    assert imports.next_after("4.flac") == "5.flac"


def test_the_only_thread_unpacks_archives_too_and_they_take_turns(
    make_watcher: MakeWatcher,
) -> None:
    watcher, imports = make_watcher(threads=1)
    _drop(watcher, "zoe", "a1.zip", "a2.zip")
    _drop(watcher, "adam", "b1.zip")
    imports.wait_started(1)

    assert imports.next_after("a1.zip") == "b1.zip"
    assert imports.next_after("b1.zip") == "a2.zip"


def test_a_folder_scan_has_a_turn_of_its_own_and_its_failure_stops_nothing(
    make_watcher: MakeWatcher,
) -> None:
    watcher, imports = make_watcher(threads=1)
    _drop(watcher, "zoe", "a1.flac", "a2.flac", "a3.flac")
    imports.wait_started(1)
    started_before_the_scan: list[str] = []

    def scan() -> None:
        started_before_the_scan.extend(imports.started)
        raise OSError("the folder is gone")

    scanned = watcher.executor.submit(scan)

    assert imports.next_after("a1.flac") == "a2.flac"
    assert started_before_the_scan == ["a1.flac"]
    with pytest.raises(OSError, match="the folder is gone"):
        scanned.result(5)
    assert imports.next_after("a2.flac") == "a3.flac"


def test_a_stop_starts_no_waiting_file_and_the_next_start_takes_them_all_up(
    make_watcher: MakeWatcher,
) -> None:
    watcher, imports = make_watcher(threads=2)
    songs = [f"a{i:02d}.flac" for i in range(20)]
    _drop(watcher, "adam", *songs)
    _drop(watcher, "zoe", "b1.flac", "b2.flac", "b3.flac")
    imports.wait_started(2)
    assert imports.next_after("a00.flac") == "b1.flac"

    ended = threading.Semaphore(0)
    waiting = [future for future in watcher._futures if not future.running()]
    for future in waiting:
        future.add_done_callback(lambda _: ended.release())
    stopper = threading.Thread(target=watcher.stop_file_watcher)
    stopper.start()
    for _ in waiting:
        assert ended.acquire(timeout=5)  # ended while the running imports are still held
    imports.let_all_go()
    stopper.join(5)

    assert not stopper.is_alive()
    assert sorted(imports.started) == ["a00.flac", "a01.flac", "b1.flac"]

    restarted, taken_up = make_watcher(threads=2)
    restarted.scan_existing()
    taken_up.let_all_go()
    assert sorted(taken_up.wait_started(20)) == [*songs[2:], "b2.flac", "b3.flac"]

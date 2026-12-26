"""The rigs of the batch edit tests: the admin's catalog behind a running app
(``Rig``), and the same with a real file per track and a stand-in for the tag
writer (``FileRig``)."""

import errno
import json
import os
import sqlite3
import threading
import uuid
from collections.abc import Callable, Iterator
from contextlib import AbstractContextManager, contextmanager
from pathlib import Path
from types import SimpleNamespace
from typing import Any, NoReturn, cast

import httpx
import pytest

from app.database.database import Database
from app.database.track_rows import tag_match_key
from app.models.track import Track
from app.services import track_editor
from app.services.ffmpeg_runner import NO_OPTIONS, ToolOptions
from app.services.metadata import write_metadata_tags
from tests.conftest import AppClient
from tests.rows import must, track_of
from tests.tool_call_capture import tool_call

URL = "/tracks/batch-edit"
TABLES = (
    "tracks",
    "trackmetadata",
    "artists",
    "albums",
    "operation_receipts",
    "edit_journal",
    "storage_reservations",
)
Body = dict[str, Any]


class Rig:
    """The admin's catalog behind a running app, and the requests made on it."""

    def __init__(self, client: AppClient, tmp_path: Path) -> None:
        self.client = client
        self.db: Database = client.app.state.database
        self.owner: int = client.app.state.admin_library.owner_id
        self.folder = tmp_path / "music" / "admin"

    def add(
        self,
        name: str,
        *,
        artist: str | None = "Radiohead",
        album: str | None = "OK Computer",
        album_artist: str | None = None,
        year: int | None = None,
        owner_id: int | None = None,
    ) -> Track:
        owner = self.owner if owner_id is None else owner_id
        track = track_of(
            self.folder / str(owner) / f"{name}.flac",
            name,
            artist=artist,
            album=album,
            album_artist=album_artist,
            year=year,
        )
        assert self.db.add_track(track, owner_id=owner)
        return self.track(track.uuid_id, owner)

    def track(self, uuid_id: str, owner_id: int | None = None) -> Track:
        owner = self.owner if owner_id is None else owner_id
        return must(self.db.get_track_by_uuid(uuid_id, owner_id=owner))

    def body(self, tracks: list[Track], **parts: object) -> Body:
        """A batch listing ``tracks`` as they are now; with no target in
        ``parts``, the target is the first track's album."""
        body: Body = {
            "batch_id": str(uuid.uuid4()),
            "tracks": [{"uuid_id": t.uuid_id, "base_revision": t.revision} for t in tracks],
        }
        if "album_id" not in parts and "artist_id" not in parts:
            body["album_id"] = tracks[0].metadata.album_id
        return body | parts

    def rename(self, tracks: list[Track], new_name: str, **parts: object) -> Body:
        """The batch that renames the first track's artist, listing ``tracks``. The person
        agreed to the merge it is now, if it is one."""
        artist_id = tracks[0].metadata.artist_id
        agreed = self.other_artist(new_name, artist_id)
        parts = {"artist_id": artist_id, "expected_merge_artist_id": agreed} | parts
        return self.body(tracks, new_artist_name=new_name, **parts)

    def other_artist(self, name: str, artist_id: int | None) -> int | None:
        """The id of the admin's artist with this name, other than ``artist_id``."""
        artists = self.sql(f"SELECT id, name FROM artists WHERE owner_id = {self.owner}")
        ids = [i for i, n in artists if i != artist_id and tag_match_key(n) == tag_match_key(name)]
        return ids[0] if ids else None

    def post(self, body: Body) -> httpx.Response:
        return self.client.post(URL, json=body)

    def sql(self, statement: str) -> list[tuple[Any, ...]]:
        conn = sqlite3.connect(self.db.context.database_path)
        try:
            rows = conn.execute(statement).fetchall()
            conn.commit()
            return rows
        finally:
            conn.close()

    def snapshot(self) -> dict[str, list[tuple[Any, ...]]]:
        return {table: self.sql(f"SELECT * FROM {table} ORDER BY 1, 2") for table in TABLES} | {
            "revision_counter": self.sql("SELECT * FROM revision_counter")
        }


class TagWriter:
    """Stands in for ``write_metadata_tags``: a file is ``<audio>|<tags as JSON>``,
    and the copy has the source's audio and its tags with the given ones written."""

    def __init__(self) -> None:
        self.sources: list[Path] = []
        self.slots: list[Any] = []
        self.fails: dict[Path, BaseException] = {}

    def __call__(
        self, source: Path, dest: Path, tags: dict[str, str | None], **kwargs: object
    ) -> None:
        options = tool_call(write_metadata_tags, source, dest, tags, **kwargs)["options"]
        self.sources.append(source)
        self.slots.append(options.held)
        if source in self.fails:
            raise self.fails[source]
        audio, old = source.read_bytes().split(b"|", 1)
        dest.write_bytes(audio + b"|" + json.dumps(json.loads(old) | tags).encode())


def fake_encode(source: Path, dest: Path, bitrate: int, options: ToolOptions = NO_OPTIONS) -> bool:
    """Stands in for the encoder's tool: the encode names the bytes it was made from."""
    dest.write_bytes(b"encoded:" + source.read_bytes())
    return True


class FileRig(Rig):
    """Every track of ``add_file`` lies where the library puts it, so an edit of
    its artist or album moves it and any other edit does not."""

    def __init__(self, client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        super().__init__(client, tmp_path)
        self.music = tmp_path / "music"
        self.patch = monkeypatch
        self.writer = TagWriter()
        self.waits: list[float] = []
        monkeypatch.setattr(track_editor, "write_metadata_tags", self.writer)

    def add_file(
        self,
        name: str,
        *,
        artist: str = "Radiohead",
        album: str | None = "OK Computer",
        album_artist: str | None = None,
        suffix: str = ".flac",
        missing: bool = False,
    ) -> Track:
        """A track titled ``name``; its file's audio is the name."""
        track = track_of(
            self.folder / (album_artist or artist) / (album or "") / f"{name}{suffix}",
            name,
            artist=artist,
            album=album,
            album_artist=album_artist,
            write=None if missing else f"{name}|{{}}".encode(),
        )
        assert self.db.add_track(track, owner_id=self.owner)
        return self.track(track.uuid_id)

    def write(self, tracks: list[Track], **parts: object) -> httpx.Response:
        """A batch that also writes the files."""
        return self.post(self.body(tracks, write_mode="db_and_master", **parts))

    def path(self, track: Track) -> Path:
        """Where the track's row says its file is now."""
        return Path(self.track(track.uuid_id).file_path)

    def add_album(self, count: int = 3) -> list[Track]:
        """``count`` tracks of one album, in the order a batch takes them."""
        names = ("Airbag", "Lucky", "Electioneering", "Karma", "Climbing", "Tourist", "Exit")
        return sorted((self.add_file(name) for name in names[:count]), key=lambda t: t.uuid_id)

    def reservations(self) -> list[tuple[Any, ...]]:
        return self.sql("SELECT purpose, bytes FROM storage_reservations")

    def held_at_each_copy(self) -> list[object]:
        """Filled with the reservations there are each time a copy begins."""
        held: list[object] = []
        copy = cast("Callable[..., None]", self.writer)

        def watched(*args: object, **kwargs: object) -> None:
            held.append(self.reservations())
            copy(*args, **kwargs)

        self.patch.setattr(track_editor, "write_metadata_tags", watched)
        return held

    def note_held_at_the_save(self, held: list[object]) -> None:
        """The save adds the reservations there are when it begins to ``held``."""
        save = cast("Callable[..., object]", self.db.apply_batch_metadata_edit)

        def watched(*args: object, **kwargs: object) -> object:
            held.append(self.reservations())
            return save(*args, **kwargs)

        self.patch.setattr(self.db, "apply_batch_metadata_edit", watched)

    def tags(self, track: Track) -> dict[str, str | None]:
        """The tags in the track's file, which must hold the track's own audio."""
        audio, tags = self.path(track).read_bytes().split(b"|", 1)
        assert audio.decode() == track.metadata.title
        return json.loads(tags)

    def files(self) -> dict[str, bytes | None]:
        """Everything in the music folder (None: a folder), staged copies included."""
        return {
            path.relative_to(self.music).as_posix(): None if path.is_dir() else path.read_bytes()
            for path in self.music.rglob("*")
            if path.name != ".staging"
        }

    def staged(self) -> list[str]:
        return [name for name in self.files() if name.startswith(".staging/")]

    def state(self) -> tuple[object, object]:
        return self.snapshot(), self.files()

    def set_free_space(self, free: int) -> None:
        ledger = self.client.app.state.storage_ledger
        self.patch.setattr(ledger, "_floor", 0)
        self.patch.setattr(ledger, "_disk_usage", lambda _path: SimpleNamespace(free=free))

    @contextmanager
    def refused_replaces(self) -> Iterator[None]:
        """No file can be put in place of another meanwhile."""

        def refuse(*_paths: object) -> NoReturn:
            raise OSError(errno.EIO, "refused")

        with self.patch.context() as patch:
            patch.setattr(os, "replace", refuse)
            yield

    @contextmanager
    def held_replace(
        self, track: Track, change: Callable[[], object]
    ) -> Iterator[Callable[[], None]]:
        """``change`` runs in its own thread and is saved, and the track's new file is
        held back until the function this gives is called, or the block ends."""
        saved, go = threading.Event(), threading.Event()
        replace = os.replace
        master = self.path(track)

        def held(source: str | Path, dest: str | Path) -> None:
            if Path(dest) == master:
                saved.set()
                assert go.wait(30)
            replace(source, dest)

        worker = threading.Thread(target=change)
        with self.patch.context() as patch:
            patch.setattr(os, "replace", held)
            worker.start()
            try:
                assert saved.wait(30)
                yield go.set
            finally:
                go.set()
                worker.join(30)

    def on_wait(self, action: Callable[[], None], *, for_real_s: float) -> None:
        """At a request's wait for the track, note its limit in ``waits`` and do
        ``action``; the wait then ends after ``for_real_s`` at the latest."""
        locks = self.client.app.state.track_locks
        lock_all = type(locks).lock_all

        def noted(keys: tuple[str, ...], timeout_s: float) -> AbstractContextManager[None]:
            self.waits.append(timeout_s)
            action()
            return lock_all(locks, keys, for_real_s)

        self.patch.setattr(locks, "lock_all", noted)

    def recover(self) -> None:
        """The running server's own pass over the kept journal rows."""
        self.client.app.state.journal_finisher.run_step()


def written(response: httpx.Response) -> dict[str, bool]:
    """Per track of a saved batch, whether its file was written."""
    assert response.status_code == 200, response.text
    return {t["uuid_id"]: t["master_written"] for t in response.json()["tracks"]}

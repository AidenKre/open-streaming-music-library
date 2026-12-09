"""Files under ``USER_IMPORT_DIR/<folder>/`` are ingested by that folder's owner.

- The first path component is compared by ``casefold()`` with
  ``users.library_folder``; the owner's pipeline is built lazily and cached.
- Files directly in ``USER_IMPORT_DIR`` or under an unknown folder are logged
  and ignored.
- The owner is fixed by which pipeline handles the file, before any archive
  extraction (a zip under ``sam/`` lands only in sam's library).
- A disabled user's drops are still imported.
- The master admin's folder is mapped like any other.
"""

import logging
import sqlite3
import zipfile
from functools import partial

import pytest

from app.services.cover_art_manager import CoverArtContext, CoverArtManager
from app.services.import_folders import ImportDispatcher
from app.services.import_outcome import AttemptNote, ImportOutcome, attempt_note
from app.services.pipeline import make_pipeline
from tests.import_stand_ins import mp3_import_exact, mp3_import_probes, write_import_mp3  # noqa: F401  (fixtures)
from tests.owned_database import add_test_user


class _FakeIngestor:
    def __init__(self, owner_id, seen):
        self.owner_id = owner_id
        self.seen = seen
        self.imported_dirs: list = []

    def ingest(self, path, *, imported_dir=None):
        self.seen.append((self.owner_id, path))
        self.imported_dirs.append(imported_dir)
        return ImportOutcome.IMPORTED


@pytest.fixture
def ingestors():
    """Every ``_FakeIngestor`` the test's dispatcher built, in order."""
    return []


@pytest.fixture
def env(tmp_path, db, ingestors):
    root = tmp_path / "import-users"
    root.mkdir()
    seen, built = [], []

    def factory(user):
        built.append(user["id"])
        ingestor = _FakeIngestor(user["id"], seen)
        ingestors.append(ingestor)
        return None, ingestor

    dispatcher = ImportDispatcher(user_import_dir=root, database=db, make_pipeline=factory)
    return db, root, dispatcher, seen, built


def _drop(root, relative, data=b"audio"):
    path = root / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return path


def test_a_file_under_a_users_folder_goes_to_that_users_pipeline(env):
    db, root, dispatcher, seen, _ = env
    sam = add_test_user(db, "sam")
    alex = add_test_user(db, "alex")
    song = _drop(root, "sam/album/song.mp3")

    assert dispatcher.dispatch(song) is ImportOutcome.IMPORTED

    assert seen == [(sam, song)]
    assert alex not in {owner for owner, _ in seen}


def test_a_handled_archive_is_set_aside_in_its_own_import_folder(env, ingestors):
    """The dispatcher hands the ingestor the
    ``.imported/`` of the folder the file was dropped in (its on-disk name)."""
    db, root, dispatcher, seen, _ = env
    add_test_user(db, "sam")
    drop = _drop(root, "Sam/Albums/album.zip")

    dispatcher.dispatch(drop)

    assert [d for ingestor in ingestors for d in ingestor.imported_dirs] == [
        root / "Sam" / ".imported"
    ]


def test_folders_match_by_casefold(env):
    db, root, dispatcher, seen, _ = env
    sam = add_test_user(db, "sam")  # library_folder "sam"
    song = _drop(root, "SAM/song.mp3")

    dispatcher.dispatch(song)

    assert seen == [(sam, song)]


def test_the_pipeline_is_built_once_per_owner(env):
    db, root, dispatcher, _, built = env
    sam = add_test_user(db, "sam")
    alex = add_test_user(db, "alex")

    for relative in ("sam/a.mp3", "Sam/b.mp3", "alex/c.mp3", "sam/d/e.mp3"):
        dispatcher.dispatch(_drop(root, relative))

    assert sorted(built) == sorted([sam, alex])


@pytest.mark.parametrize("relative", ["loose.mp3", "nobody/song.mp3"])
def test_root_and_unknown_folder_files_are_logged_and_ignored(env, caplog, relative):
    db, root, dispatcher, seen, built = env
    add_test_user(db, "sam")
    path = _drop(root, relative)

    with caplog.at_level(logging.INFO, logger="app.services.import_folders"):
        assert dispatcher.dispatch(path) is None

    assert seen == [] and built == []
    assert str(path) in caplog.text
    assert path.exists()  # ignored, not deleted


def test_a_path_outside_the_user_import_dir_is_ignored(env, tmp_path):
    db, _, dispatcher, seen, _ = env
    add_test_user(db, "sam")
    outside = _drop(tmp_path / "elsewhere", "sam/song.mp3")

    assert dispatcher.dispatch(outside) is None
    assert seen == []


def test_a_disabled_users_drops_are_still_imported(env):
    db, root, dispatcher, seen, _ = env
    sam = add_test_user(db, "sam")
    conn = sqlite3.connect(db.context.database_path)
    conn.execute("UPDATE users SET disabled_at = 1 WHERE id = ?", (sam,))
    conn.commit()
    conn.close()
    song = _drop(root, "sam/song.mp3")

    assert dispatcher.dispatch(song) is ImportOutcome.IMPORTED
    assert seen == [(sam, song)]


def test_the_master_admins_folder_is_mapped_too(env):
    """No special case for the admin."""
    db, root, dispatcher, seen, _ = env
    admin_folder = db.get_user(db.owner_id)["library_folder"]
    song = _drop(root, f"{admin_folder}/song.mp3")

    dispatcher.dispatch(song)

    assert seen == [(db.owner_id, song)]


def test_a_user_created_after_the_dispatcher_is_mapped(env):
    db, root, dispatcher, seen, _ = env
    dispatcher.dispatch(_drop(root, "late/early.mp3"))  # unknown yet: ignored
    late = add_test_user(db, "late")
    song = _drop(root, "late/song.mp3")

    dispatcher.dispatch(song)

    assert seen == [(late, song)]


# ── real pipeline: the owner is fixed before extraction ──────────────────────


def test_a_zip_under_sams_folder_lands_only_in_sams_library(
    tmp_path, db, mp3_import_probes, mp3_import_exact
):
    sam = add_test_user(db, "sam")
    alex = add_test_user(db, "alex")
    manager = CoverArtManager(CoverArtContext(cover_art_dir=tmp_path / "art", database=db))
    music = tmp_path / "music"
    workspace = tmp_path / "data" / "workspace"
    root = tmp_path / "import-users"
    sources = tmp_path / "sources"
    sources.mkdir()
    for name in ("Airbag", "Lucky"):
        write_import_mp3(sources / f"{name}.mp3")
    archive = root / "Sam" / "ok-computer.zip"
    archive.parent.mkdir(parents=True)
    with zipfile.ZipFile(archive, "w") as z:
        for name in ("Airbag", "Lucky"):
            z.write(sources / f"{name}.mp3", arcname=f"OK Computer/{name}.mp3")
    dispatcher = ImportDispatcher(
        user_import_dir=root,
        database=db,
        make_pipeline=partial(
            make_pipeline,
            database=db,
            cover_art_manager=manager,
            music_library_dir=music,
            workspace_root=workspace,
        ),
    )

    assert dispatcher.dispatch(archive) is ImportOutcome.IMPORTED

    sams = db.get_tracks(owner_id=sam)
    assert sorted(t.metadata.title for t in sams) == ["Airbag", "Lucky"]
    assert all(t.file_path.is_relative_to(music / "sam") for t in sams)
    assert db.get_tracks(owner_id=alex) == []
    assert db.get_tracks(owner_id=db.owner_id) == []
    # Extracted under sam's numeric workspace, never another owner's.
    assert [p.name for p in workspace.iterdir()] == [f"u{sam}"]


def test_a_user_being_deleted_gets_no_imports(env, caplog):
    """After ``users delete`` step 1 captured the user's art, no
    new track (or art) may be added for them. A disabled user still imports."""
    db, root, dispatcher, seen, built = env
    sam = add_test_user(db, "sam")
    conn = sqlite3.connect(db.context.database_path)
    conn.execute("UPDATE users SET deleting_at = 1, disabled_at = 1 WHERE id = ?", (sam,))
    conn.commit()
    conn.close()
    song = _drop(root, "sam/song.mp3")
    caplog.set_level(logging.INFO)

    assert dispatcher.dispatch(song) is None
    assert seen == [] and built == []
    assert "being deleted" in caplog.text


def test_a_file_under_a_dot_folder_is_never_dispatched(env):
    """Archives already set aside in ``.imported/`` are not imported again."""
    db, root, dispatcher, seen, _ = env
    add_test_user(db, "sam")

    for relative in ("sam/.imported/album.zip", "sam/Albums/.imported/x.mp3"):
        assert dispatcher.dispatch(_drop(root, relative)) is None

    assert seen == []


class _LookupFails:
    """A database stand-in whose owner lookup raises ``error``."""

    def __init__(self, error):
        self.error = error

    def list_user_folders(self):
        raise self.error


def _dispatcher_with_failing_lookup(tmp_path, error):
    root = tmp_path / "import-users"
    root.mkdir()
    dispatcher = ImportDispatcher(
        user_import_dir=root,
        database=_LookupFails(error),
        make_pipeline=lambda user: pytest.fail("no pipeline is built without an owner"),
    )
    return root, dispatcher


def test_owned_folders_are_the_case_folded_folders_of_the_users(tmp_path):
    class _Users:
        def list_user_folders(self):
            return [
                {"library_folder": "Sam", "deleting_at": None},
                {"library_folder": "ALEX", "deleting_at": 5},
            ]

    dispatcher = ImportDispatcher(
        user_import_dir=tmp_path,
        database=_Users(),
        make_pipeline=lambda user: pytest.fail("no pipeline"),
    )

    assert dispatcher.owned_folders() == {"sam", "alex"}


def test_owned_folders_are_unknown_when_the_lookup_fails(tmp_path):
    _, dispatcher = _dispatcher_with_failing_lookup(
        tmp_path, sqlite3.OperationalError("database is locked")
    )

    assert dispatcher.owned_folders() is None


def test_a_failed_owner_lookup_waits_on_the_list(tmp_path):
    """A locked database while looking for the folder's owner is the same
    "tried again later" outcome as the ingest's own database errors."""
    root, dispatcher = _dispatcher_with_failing_lookup(
        tmp_path, sqlite3.OperationalError("database is locked")
    )
    song = _drop(root, "sam/song.mp3")
    note = AttemptNote()
    token = attempt_note.set(note)
    try:
        outcome = dispatcher.dispatch(song)
    finally:
        attempt_note.reset(token)

    assert outcome is ImportOutcome.DATABASE_ERROR
    assert note.promises == [
        "A file in a user import folder was not imported now (database_error); it is tried again later."
    ]
    assert note.lines == note.promises


def test_an_owner_lookup_failing_for_another_reason_still_raises(tmp_path):
    root, dispatcher = _dispatcher_with_failing_lookup(tmp_path, RuntimeError("bug"))
    song = _drop(root, "sam/song.mp3")

    with pytest.raises(RuntimeError):
        dispatcher.dispatch(song)

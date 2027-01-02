"""A deletion never takes a file that another track's row names.

Two rows naming one file is the state the unique index refuses and the writers
never make (``tests/test_move_to_named_path.py``). A deletion that meets it
anyway removes only its own catalog entry: the rows here are planted.
"""

import os
import unicodedata
from pathlib import Path

import pytest

from tests import deletion_world as deletion
from tests.track_paths import allow_two_tracks_on_one_path, set_track_path


@pytest.fixture
def library(tmp_path: Path) -> deletion.World:
    return deletion.build_world(tmp_path)


REL = "Beyoncé/Lemonade/01 Formation.flac"  # NFC, as the import stores it


def _spelled(path: Path, spelling: str) -> str:
    """The same file under another spelling a caseless disk reads as one name."""
    if spelling == "another letter case":
        return str(path).replace("Beyoncé", "BEYONCÉ")
    if spelling == "another Unicode form":
        return unicodedata.normalize("NFD", str(path))
    return str(path)


@pytest.mark.parametrize("sharer", ["the owner's track", "another user's track"])
@pytest.mark.parametrize(
    "spelling", ["the same spelling", "another letter case", "another Unicode form"]
)
def test_a_deletion_never_moves_a_file_another_tracks_row_names(
    library: deletion.World, spelling: str, sharer: str
) -> None:
    """Two rows name one file: A's own file is gone and B's file lies at the
    path A's row names (B's row spells it the same, in another letter case or
    in another Unicode form). Deleting A removes A's catalog entry, as for a
    missing master, and leaves the file alone: not moved, not unlinked."""
    world = library
    a = deletion.add_master(world, REL, create_file=False)
    path = world.root(world.owner) / REL
    # Two rows naming one file: the state the unique index refuses.
    allow_two_tracks_on_one_path(world.db)
    b = deletion.add_master(
        world,
        REL,
        title="B",
        data=b"track B's audio",
        owner=world.owner if sharer == "the owner's track" else world.sam,
    )
    if sharer == "another user's track":  # its row names the owner's path
        os.replace(world.root(world.sam) / REL, _made(path))
    set_track_path(world.db, b, _spelled(path, spelling))
    before = os.lstat(path)
    op = deletion.accept_job(world, (a, deletion.revision(world, a)))
    seen = {}

    deletion.make_executor(
        world, seam=lambda name: seen.setdefault(name, deletion.journal(world, a))
    ).run_one()

    # The steps of a catalog-only deletion: nothing was moved or unlinked.
    assert list(seen) == ["after_claim", "after_journal", "after_commit", "after_evict"]
    row = seen["after_journal"]
    assert (row["master_missing"], row["quarantine_path"], row["src_size"]) == (1, None, None)
    after = os.lstat(path)
    assert (after.st_ino, after.st_size, after.st_mtime_ns) == (
        before.st_ino,
        before.st_size,
        before.st_mtime_ns,
    )
    assert path.read_bytes() == b"track B's audio"
    assert deletion.files_under(world.music / ".deleting") == {}
    assert deletion.item(world, op, a)["status"] == "deleted"
    assert deletion.item(world, op, a)["details"] == ["master_missing"]
    assert deletion.tombstone(world, a) is not None and deletion.journal(world, a) is None
    assert deletion.live(world, b)
    assert str(deletion.path_of(world, b)) == _spelled(path, spelling)


def _made(path: Path) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    return path


def test_a_track_alone_at_its_path_is_still_deleted_with_its_file(library: deletion.World) -> None:
    """The control: the same library without the second row. The file goes."""
    world = library
    a = deletion.add_master(world, REL, data=b"track A's audio")
    deletion.add_master(world, "Beyoncé/Lemonade/02 Sorry.flac", title="B")
    op = deletion.accept_job(world, (a, deletion.revision(world, a)))

    deletion.drain(deletion.make_executor(world))

    assert deletion.item(world, op, a) | {"tombstone_revision": None, "lease": None} == {
        "status": "deleted",
        "error": None,
        "details": [],
        "tombstone_revision": None,
        "lease": None,
    }
    assert sorted(deletion.files_under(world.music)) == ["owner/Beyoncé/Lemonade/02 Sorry.flac"]

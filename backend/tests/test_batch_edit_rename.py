"""``POST /tracks/batch-edit``: an artist gets another name or is merged into the
artist who has it, and the rows of artists and albums that keep their ids.

``tests/contracts/artist_merges.json`` says which names merge and what one merge
does. The app's tests read the same file for what it announces before the edit."""

import json
import random
import re
import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import Any, cast

import httpx
import pytest

from app.models.track import Track
from app.services import track_editor
from tests.batch_edit_rig import Body, FileRig, Rig, written
from tests.conftest import AppClient
from tests.owned_database import add_test_user
from tests.pending_deletion import mark_pending_deletion

ARTIST_MERGES = json.loads(
    (Path(__file__).parent / "contracts" / "artist_merges.json").read_text(encoding="utf-8")
)


# The field that names the artist the person agreed to merge with.
MERGE_WITH = "expected_merge_artist_id"


@pytest.fixture
def rig(app_client: AppClient, tmp_path: Path) -> Rig:
    return Rig(app_client, tmp_path)


@pytest.fixture
def files(app_client: AppClient, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> FileRig:
    return FileRig(app_client, tmp_path, monkeypatch)


def _saved(response: httpx.Response) -> Body:
    assert response.status_code == 200, response.text
    return response.json()


def _artists(rig: Rig) -> dict[int, str]:
    return dict(rig.sql("SELECT id, name FROM artists"))


def _albums(rig: Rig) -> dict[int, tuple[str | None, int]]:
    """Each album's name and artist id, by its id."""
    return {i: (n, a) for i, n, a in rig.sql("SELECT id, name, artist_id FROM albums")}


def _tags(rig: Rig, track: Track) -> tuple[str | None, str | None, str | None]:
    now = rig.track(track.uuid_id).metadata
    return now.artist, now.album_artist, now.album


def _found(rig: Rig, kind: str, word: str) -> set[int]:
    """The ids of the ``kind`` (artists, albums, tracks) the search index has for ``word``."""
    table = f"fts_{kind}"
    return {i for (i,) in rig.sql(f"SELECT rowid FROM {table} WHERE {table} MATCH '{word}'")}


def _row_ids(track: Track) -> tuple[int, int]:
    meta = track.metadata
    assert meta.artist_id is not None and meta.album_id is not None
    return meta.artist_id, meta.album_id


# --- a name no other artist has ----------------------------------------------------


def test_a_rename_changes_both_artist_tags_wherever_the_old_name_is(rig: Rig) -> None:
    own = rig.add("Airbag")
    guest = rig.add("Rabbit", artist="Thom Yorke", album_artist="Radiohead", album="Duets")
    compilation = rig.add("Lucky", album_artist="Various Artists", album="Help")
    both = rig.add("Creep", album_artist="Radiohead", album="Pablo Honey")
    spelled = rig.add("Bones", artist=" radiohead ", album="The Bends")
    longer = rig.add("Tribute", artist="Radiohead Tribute", album="Covers")
    sam = add_test_user(rig.db, "sam")
    sams = rig.add("Airbag", owner_id=sam)
    listed = [own, guest, compilation, both, spelled]

    answer = _saved(rig.post(rig.rename(listed, "  On a Friday ")))

    assert [_tags(rig, t) for t in listed] == [
        ("On a Friday", None, "OK Computer"),
        ("Thom Yorke", "On a Friday", "Duets"),
        ("On a Friday", "Various Artists", "Help"),
        ("On a Friday", "On a Friday", "Pablo Honey"),
        ("On a Friday", None, "The Bends"),
    ]
    assert (answer["changed_count"], answer["renamed_albums"]) == (5, [])
    assert _row_ids(rig.track(compilation.uuid_id)) == _row_ids(compilation)
    assert rig.track(longer.uuid_id) == longer
    assert rig.track(sams.uuid_id, sam) == sams
    assert sorted(_artists(rig).values()) == [
        "On a Friday",
        "Radiohead",  # sam's
        "Radiohead Tribute",
        "Various Artists",
    ]


def test_a_rename_keeps_every_id_and_the_search_finds_the_new_name_only(rig: Rig) -> None:
    tracks = [rig.add("Airbag"), rig.add("Creep", album="Pablo Honey"), rig.add("Pop", album=None)]
    ids = [_row_ids(t) for t in tracks]
    artist_id = ids[0][0]
    row_ids = {i for (i,) in rig.sql("SELECT id FROM tracks")}

    _saved(rig.post(rig.rename(tracks, "Friday")))

    assert [_row_ids(rig.track(t.uuid_id)) for t in tracks] == ids
    assert _artists(rig) == {artist_id: "Friday"}
    assert {i: name for i, (name, _) in _albums(rig).items()} == {
        ids[0][1]: "OK Computer",
        ids[1][1]: "Pablo Honey",
        ids[2][1]: None,
    }
    assert _found(rig, "artists", "friday") == {artist_id}
    assert _found(rig, "albums", "friday") == {album_id for _, album_id in ids}
    assert _found(rig, "tracks", "friday") == row_ids
    for kind in ("artists", "albums", "tracks"):
        assert _found(rig, kind, "radiohead") == set(), kind


def test_a_change_of_case_is_no_merge(rig: Rig) -> None:
    tracks = [rig.add("Airbag", artist="radiohead"), rig.add("Lucky", artist="RADIOHEAD")]
    artist_id, album_id = _row_ids(tracks[0])

    answer = _saved(rig.post(rig.rename(tracks, " Radiohead")))

    assert answer["renamed_albums"] == []
    assert _artists(rig) == {artist_id: "Radiohead"}
    assert _albums(rig) == {album_id: ("OK Computer", artist_id)}
    assert [_tags(rig, t)[0] for t in tracks] == ["Radiohead", "Radiohead"]


# --- a name another artist has -----------------------------------------------------


@pytest.mark.parametrize(
    ("there", "new_name", "after"),
    [(case["there"], case["new_name"], case["after"]) for case in ARTIST_MERGES["names"]],
    ids=[case["id"] for case in ARTIST_MERGES["names"]],
)
def test_which_names_merge(rig: Rig, there: str, new_name: str, after: list[str]) -> None:
    rig.add("Theirs", artist=there, album="Theirs")
    renamed = rig.add("Mine", artist="Zoot", album="Mine")

    _saved(rig.post(rig.rename([renamed], new_name)))

    assert sorted(_artists(rig).values()) == after
    # The tag of a merged track is spelled as the artist it went to.
    assert _tags(rig, renamed)[0] == after[-1]


@pytest.mark.parametrize("tag", ["artist", "album_artist"])
def test_a_merge_takes_the_name_the_tracks_have_now_and_not_the_first_one(
    rig: Rig, tag: str
) -> None:
    def add(title: str, name: str, album: str) -> Track:
        if tag == "artist":
            return rig.add(title, artist=name, album=album)
        return rig.add(title, artist="Guest", album_artist=name, album=album)

    def corrected(track: Track, name: str) -> Track:
        edit = {"base_revision": track.revision, tag: name}
        assert rig.client.patch(f"/tracks/{track.uuid_id}", json=edit).status_code == 200
        return rig.track(track.uuid_id)

    first = add("Airbag", "radiohead", "Hits")
    add("Lucky", "RadioHead", "Hits")
    corrected(first, "Radiohead")  # changed last, though it was added first
    deleting = add("Creep", "RADIOHEAD", "Pablo Honey")
    mark_pending_deletion(rig.db.context.database_path, deleting.uuid_id)
    merged = corrected(add("Bones", "on a friday", "hits"), "On a Friday")

    answer = _saved(rig.post(rig.rename([merged], "rADIOHEAD")))

    now = rig.track(merged.uuid_id).metadata
    assert getattr(now, tag) == "Radiohead"
    assert now.artist_id == first.metadata.artist_id
    # The album both have gets the renamed artist's name as its track has it.
    assert [album["new_name"] for album in answer["renamed_albums"]] == ["hits (On a Friday)"]


def test_a_merge_keeps_the_spelling_an_album_was_corrected_to(rig: Rig) -> None:
    rig.add("One", artist="New", album="Greatest Hits")
    listed = [rig.add(title, artist="Old", album="greatest hits") for title in ("Two", "Three")]
    edit = {"base_revision": listed[0].revision, "album": "Greatest Hits"}
    assert rig.client.patch(f"/tracks/{listed[0].uuid_id}", json=edit).status_code == 200
    # Saved after the correction, but not a track anyone still sees.
    gone = rig.add("Four", artist="Old", album="GREATEST HITS")
    mark_pending_deletion(rig.db.context.database_path, gone.uuid_id)
    now = [rig.track(t.uuid_id) for t in listed]

    _saved(rig.post(rig.rename(now, "New")))

    assert [_tags(rig, t)[2] for t in listed] == ["Greatest Hits (Old)"] * 2


def test_a_merge_moves_the_albums_in_place_and_removes_the_old_artist(rig: Rig) -> None:
    moved = rig.add("Creep", artist="Old", album="Pablo Honey", year=1993)
    # On the same album, spelled otherwise.
    spelled = rig.add("You", artist="Old", album="pablo honey", year=1993)
    single = rig.add("Pop", artist="Old", album=None, year=1994)
    same_year = rig.add("Drill", artist="Old", album=None, year=1992)
    compilation = rig.add("Lucky", artist="Old", album_artist="Various Artists", album="Help")
    theirs = rig.add("Airbag", artist="Guest", album_artist="New", album="OK Computer")
    their_single = rig.add("Cuttooth", artist="New", album=None, year=1992)
    old_id, new_id = moved.metadata.artist_id, theirs.metadata.artist_id
    listed = [moved, spelled, single, same_year, compilation]

    answer = _saved(rig.post(rig.rename(listed, "new")))

    assert (answer["changed_count"], answer["renamed_albums"]) == (5, [])
    assert old_id not in _artists(rig)
    kept = [moved.metadata.album_id, single.metadata.album_id, their_single.metadata.album_id]
    assert [_row_ids(rig.track(t.uuid_id)) for t in (moved, single, same_year)] == [
        (new_id, album_id) for album_id in kept
    ]
    album_id = _row_ids(moved)[1]
    assert rig.track(spelled.uuid_id).metadata.album_id == album_id
    assert _albums(rig)[album_id] == ("Pablo Honey", new_id)
    assert same_year.metadata.album_id not in _albums(rig)
    assert _row_ids(rig.track(compilation.uuid_id)) == _row_ids(compilation)
    assert [_tags(rig, t)[:2] for t in (moved, compilation)] == [
        ("New", None),
        ("New", "Various Artists"),
    ]
    assert [rig.track(t.uuid_id) for t in (theirs, their_single)] == [theirs, their_single]
    assert _found(rig, "albums", "old") == set()
    assert _found(rig, "albums", "new") == {*kept, theirs.metadata.album_id}


def test_a_merge_renames_the_albums_both_artists_have(rig: Rig) -> None:
    case = ARTIST_MERGES["merge"]
    tracks = {
        t["title"]: rig.add(
            t["title"],
            artist=t["artist"],
            album=t.get("album"),
            album_artist=t.get("album_artist"),
        )
        for t in case["library"]
    }
    listed = [tracks[title] for title in case["changed_tracks"]]
    theirs = [tracks["One"], tracks["Two"]]
    hits, live = tracks["Three"].metadata.album_id, tracks["Five"].metadata.album_id
    body = rig.rename(listed, case["new_name"])

    response = rig.post(body)

    answer = _saved(response)
    assert answer["changed_count"] == len(listed)
    # The row of an album keeps the first spelling it had, which the answer gives as
    # the old name. The new one is spelled as the track saved last has it.
    assert answer["renamed_albums"] == [
        {"album_id": album_id, "old_name": old_name, "new_name": new_name}
        for album_id, old_name, (_, new_name) in zip(
            (hits, live), ("greatest hits", "Live"), case["renamed_albums"], strict=True
        )
    ]
    # "greatest hits" is one album in two spellings, as the tags of its tracks have it.
    # "Live" stays where the track is on another artist's album.
    assert [_tags(rig, t)[2] for t in listed] == [
        "Greatest Hits (Old)",
        "Greatest Hits (Old)",
        "Live (Old)",
        "Demos",
        "Live",
        None,
        "Duets",
        "Live",
    ]
    old_id, new_id = listed[0].metadata.artist_id, theirs[0].metadata.artist_id
    moved = [t for t in listed if t.metadata.artist_id == old_id]
    assert [_row_ids(rig.track(t.uuid_id)) for t in moved] == [
        (new_id, t.metadata.album_id) for t in moved
    ]
    assert len({t.metadata.album_id for t in moved if t.metadata.album}) == case["moved_albums"]
    assert len([t for t in moved if t.metadata.album is None]) == case["moved_singles"]
    assert rig.sql(f"SELECT COUNT(*) FROM trackmetadata WHERE artist_id = {new_id}") == [
        (case["tracks_afterwards"],)
    ]
    assert [rig.track(t.uuid_id) for t in theirs] == theirs
    assert _found(rig, "albums", "old") == {hits, live}
    # A lost answer is given again from the receipt.
    before = rig.snapshot()
    assert rig.post(body).json() == answer
    assert rig.snapshot() == before


@pytest.mark.parametrize(
    "case",
    ARTIST_MERGES["queued_edits"],
    ids=[case["id"] for case in ARTIST_MERGES["queued_edits"]],
)
def test_a_merge_takes_the_spellings_of_the_tracks_saved_last(rig: Rig, case: Body) -> None:
    tracks = {
        t["title"]: rig.add(t["title"], artist=t["artist"], album=t["album"])
        for t in case["library"]
    }
    for queued in case["edits"]:
        track = tracks[queued["title"]]
        edit = {"base_revision": track.revision, **queued["fields"]}
        assert rig.client.patch(f"/tracks/{track.uuid_id}", json=edit).status_code == 200
    listed = [
        rig.track(tracks[t["title"]].uuid_id)
        for t in case["library"]
        if t["artist"].lower() == case["renamed"].lower()
    ]

    answer = _saved(rig.post(rig.rename(listed, case["new_name"])))

    assert [album["new_name"] for album in answer["renamed_albums"]] == case["renamed_albums"]
    assert {_tags(rig, t)[0] for t in listed} == {case["name"]}


@pytest.mark.parametrize("taker", ["New", "Old"], ids=["target", "merged_in"])
def test_a_merge_whose_renamed_album_has_a_taken_name_is_refused(rig: Rig, taker: str) -> None:
    rig.add("One", artist="New", album="Greatest Hits")
    listed = [rig.add("Two", artist="Old", album="Greatest Hits")]
    taken = rig.add("Three", artist=taker, album="GREATEST HITS (old)")
    if taker == "Old":
        listed.append(taken)
    before = rig.snapshot()

    response = rig.post(rig.rename(listed, "New"))

    assert response.status_code == 409, response.text
    assert response.json()["detail"] == {
        "error": "album_name_in_use",
        "message": 'The album name "Greatest Hits (Old)" is already in use. Nothing was changed.',
        "retryable": False,
    }
    assert rig.snapshot() == before


def _every_table(rig: Rig) -> dict[str, list[tuple[Any, ...]]]:
    names = rig.sql("SELECT name FROM sqlite_master WHERE type = 'table'")
    return {name: rig.sql(f"SELECT * FROM {name}") for (name,) in names}


def test_a_merge_that_fails_on_its_last_write_leaves_every_table_as_it_was(rig: Rig) -> None:
    rig.add("One", artist="New", album="Greatest Hits")
    listed = [
        rig.add("Two", artist="Old", album="Greatest Hits"),
        rig.add("Three", artist="Old", album="Demos"),
    ]
    old_id = listed[0].metadata.artist_id
    rig.sql(
        "CREATE TRIGGER forced_failure BEFORE UPDATE OF result ON operation_receipts"
        f" WHEN NOT EXISTS (SELECT 1 FROM artists WHERE id = {old_id})"
        " BEGIN SELECT RAISE(ABORT, 'the old artist was gone'); END"
    )
    before = _every_table(rig)

    with pytest.raises(sqlite3.IntegrityError, match="the old artist was gone"):
        rig.post(rig.rename(listed, "New"))

    assert _every_table(rig) == before


@pytest.mark.parametrize("agreed", ["none", "another", "itself"])
def test_a_merge_the_request_does_not_expect_changes_nothing(rig: Rig, agreed: str) -> None:
    theirs = rig.add("Airbag", artist="Nonet", album="Drill")
    renamed = rig.add("Creep", artist="The Band")
    third = rig.add("Lucky", artist="Quintet")
    expected = {"none": None, "another": third, "itself": renamed}[agreed]
    merge_with = expected.metadata.artist_id if expected else None
    body = rig.rename([renamed], "nonet", **{MERGE_WITH: merge_with})
    before = rig.snapshot()

    response = rig.post(body)

    assert response.status_code == 409, response.text
    assert response.json()["detail"] == {
        "error": "unexpected_artist_merge",
        "message": "Another artist is now called Nonet. Renaming would merge the two. "
        "Nothing was changed.",
        "retryable": False,
        "artist_id": theirs.metadata.artist_id,
        "artist_name": "Nonet",
    }
    assert rig.snapshot() == before
    # The person agrees: the same batch now expects the merge.
    _saved(rig.post(body | {MERGE_WITH: theirs.metadata.artist_id}))
    assert _artists(rig) == {
        theirs.metadata.artist_id: "Nonet",
        third.metadata.artist_id: "Quintet",
    }


def test_a_rename_to_a_name_that_got_free_needs_no_merge(rig: Rig) -> None:
    theirs = rig.add("Airbag", artist="Nonet", album="Drill")
    renamed = rig.add("Creep", artist="The Band")
    body = rig.rename([renamed], "Nonet")
    assert body[MERGE_WITH] == theirs.metadata.artist_id
    _saved(rig.post(rig.rename([theirs], "Octet")))

    _saved(rig.post(body))

    assert _artists(rig) == {
        theirs.metadata.artist_id: "Octet",
        renamed.metadata.artist_id: "Nonet",
    }


# --- which tracks a rename covers --------------------------------------------------


def test_a_rename_that_leaves_out_a_track_under_another_artist_is_a_conflict(rig: Rig) -> None:
    own = rig.add("Airbag")
    compilation = rig.add("Lucky", artist="radiohead", album_artist="Various Artists")
    before = rig.snapshot()

    response = rig.post(rig.rename([own], "On a Friday"))

    assert response.status_code == 409, response.text
    assert response.json()["detail"] == {
        "error": "revision_conflict",
        "conflicts": [{"uuid_id": compilation.uuid_id, "current_revision": compilation.revision}],
    }
    assert rig.snapshot() == before


def test_a_rename_that_lists_a_track_being_deleted_is_refused(rig: Rig) -> None:
    tracks = [rig.add("Airbag"), rig.add("Lucky")]
    mark_pending_deletion(rig.db.context.database_path, tracks[1].uuid_id)
    before = rig.snapshot()

    response = rig.post(rig.rename(tracks, "On a Friday"))

    assert response.status_code == 409, response.text
    assert response.json()["detail"]["error"] == "track_pending_deletion"
    assert rig.snapshot() == before


def test_an_unlisted_track_being_deleted_keeps_its_artist_and_album(rig: Rig) -> None:
    listed = [rig.add("Airbag"), rig.add("Creep", album="Pablo Honey")]
    pending = rig.add("Lucky")
    mark_pending_deletion(rig.db.context.database_path, pending.uuid_id)

    _saved(rig.post(rig.rename(listed, "On a Friday")))

    # A deletion can be taken back: the track must still fit its rows then.
    assert rig.track(pending.uuid_id) == pending
    old_id, old_album = _row_ids(pending)
    assert _artists(rig)[old_id] == "Radiohead"
    assert _albums(rig)[old_album] == ("OK Computer", old_id)
    left, whole = [_row_ids(rig.track(t.uuid_id)) for t in listed]
    assert left[0] == whole[0] != old_id
    assert left[1] != old_album
    assert whole[1] == listed[1].metadata.album_id


@pytest.mark.parametrize(
    "spoil",
    [
        lambda body: body | {"new_artist_name": " \t"},
        lambda body: body | {"artist": "On a Friday"},
        lambda body: body | {"album_artist": None},
        lambda body: body | {"genre": "Rock"},
        lambda body: {k: v for k, v in body.items() if k != "artist_id"} | {"album_id": 1},
        lambda body: body | {"new_artist_name": None, "genre": "Rock", MERGE_WITH: 1},
    ],
    ids=["blank", "artist", "album_artist", "genre", "album", "merge_without_a_name"],
)
def test_a_rename_stands_alone_and_needs_a_name_and_an_artist(
    rig: Rig, spoil: Callable[[Body], Body]
) -> None:
    body = rig.rename([rig.add("Airbag")], "On a Friday")
    before = rig.snapshot()

    response = rig.post(spoil(body))

    assert response.status_code == 422, response.text
    assert rig.snapshot() == before
    _saved(rig.post(body))


# --- with the files ----------------------------------------------------------------


def test_a_merge_writes_the_new_names_to_the_files(files: FileRig) -> None:
    files.add_file("One", artist="New", album="Hits")
    hits = files.add_file("Two", artist="Old", album="Hits")
    demos = files.add_file("Three", artist="Old", album="Demos")
    compilation = files.add_file("Four", artist="Old", album_artist="Various", album="Hits")
    listed = [hits, demos, compilation]

    response = files.post(files.rename(listed, "new", write_mode="db_and_master"))

    assert written(response) == {t.uuid_id: True for t in listed}
    tags = [files.tags(t) for t in listed]
    assert [(t["artist"], t.get("album_artist"), t["album"]) for t in tags] == [
        ("New", None, "Hits (Old)"),
        ("New", None, "Demos"),
        ("New", "Various", "Hits"),
    ]
    assert [files.path(t).relative_to(files.folder).as_posix() for t in listed] == [
        "New/Hits (Old)/Two.flac",
        "New/Demos/Three.flac",
        "Various/Hits/Four.flac",
    ]
    assert not (files.folder / "Old").exists()


def test_a_merge_that_gives_two_files_one_path_is_refused(files: FileRig) -> None:
    files.add_file("Intro", artist="New", album=None)
    listed = [
        files.add_file("intro", artist="Old", album=None),
        files.add_file("Outro", artist="Old", album=None),
    ]
    before = files.state()

    response = files.post(files.rename(listed, "New", write_mode="db_and_master"))

    assert response.status_code == 409, response.text
    assert response.json()["detail"]["error"] == "name_in_use"
    assert files.writer.sources == []
    assert files.state() == before


def test_an_album_that_appears_while_the_files_are_copied_refuses_the_merge(
    files: FileRig,
) -> None:
    files.add_file("One", artist="New", album="Demos")
    hits = files.add_file("Two", artist="Old", album="Hits")
    body = files.rename([hits], "New", write_mode="db_and_master")
    writer = cast("Callable[..., None]", files.writer)
    on_disk = files.files()

    def import_meanwhile(*args: object, **kwargs: object) -> None:
        writer(*args, **kwargs)
        files.add("Three", artist="New", album="Hits")

    files.patch.setattr(track_editor, "write_metadata_tags", import_meanwhile)

    response = files.post(body)

    assert response.status_code == 503, response.text
    assert response.json()["detail"]["error"] == "server_busy"
    assert files.track(hits.uuid_id) == hits
    assert files.files() == on_disk
    files.patch.setattr(track_editor, "write_metadata_tags", writer)
    [renamed] = _saved(files.post(body))["renamed_albums"]
    assert renamed["new_name"] == "Hits (Old)"


def test_an_artist_who_gets_the_name_while_the_files_are_copied_refuses_the_rename(
    files: FileRig,
) -> None:
    band = files.add_file("Two", artist="Old", album="Hits")
    body = files.rename([band], "New", write_mode="db_and_master")
    writer = cast("Callable[..., None]", files.writer)
    on_disk = files.files()

    def import_meanwhile(*args: object, **kwargs: object) -> None:
        writer(*args, **kwargs)
        files.add("Three", artist="New", album="Demos")

    files.patch.setattr(track_editor, "write_metadata_tags", import_meanwhile)

    response = files.post(body)

    assert response.status_code == 409, response.text
    assert response.json()["detail"]["error"] == "unexpected_artist_merge"
    assert files.track(band.uuid_id) == band
    assert files.files() == on_disk


# --- an album's own row ------------------------------------------------------------


@pytest.mark.parametrize(
    ("edit", "name", "artist", "renamed"),
    [
        ({"album": "OKNOTOK"}, "OKNOTOK", "Radiohead", True),
        ({"album": "ok computer"}, "ok computer", "Radiohead", True),
        ({"album_artist": "On a Friday"}, "OK Computer", "On a Friday", False),
        ({"album": "Drill", "artist": "On a Friday"}, "Drill", "On a Friday", True),
    ],
    ids=["name", "case", "artist", "both"],
)
def test_an_album_edited_as_a_whole_keeps_its_id(
    rig: Rig, edit: dict[str, str], name: str, artist: str, renamed: bool
) -> None:
    # The same name under another artist is another album.
    rig.add("Cover", artist="Easy Star", album="OKNOTOK")
    album = [rig.add("Airbag"), rig.add("Lucky")]
    album_id = album[0].metadata.album_id
    assert album_id is not None

    answer = _saved(rig.post(rig.body(album, **edit)))

    assert {rig.track(t.uuid_id).metadata.album_id for t in album} == {album_id}
    row_name, artist_id = _albums(rig)[album_id]
    assert (row_name, _artists(rig)[artist_id]) == (name, artist)
    assert answer["renamed_albums"] == (
        [{"album_id": album_id, "old_name": "OK Computer", "new_name": name}] if renamed else []
    )
    words = re.findall(r"\w+", f"{name} {artist}".lower())
    assert all(album_id in _found(rig, "albums", word) for word in words)
    gone = {"ok", "computer", "radiohead"} - set(words)
    assert not any(_found(rig, "albums", word) for word in gone)


def test_an_album_moved_into_an_existing_one_leaves_no_row(rig: Rig) -> None:
    there = rig.add("I Promise", album="OKNOTOK")
    first = rig.add("Airbag")
    second = rig.add("Creep", album="Pablo Honey")
    old = first.metadata

    answer = _saved(rig.post(rig.body([first], album="oknotok")))

    assert (answer["changed_count"], answer["renamed_albums"]) == (1, [])
    assert rig.track(first.uuid_id).metadata.album_id == there.metadata.album_id
    assert old.album_id not in _albums(rig)

    # Of an artist's albums that all get one new name, the first keeps its row.
    all_tracks = [rig.track(t.uuid_id) for t in (there, first, second)]
    answer = _saved(rig.post(rig.body(all_tracks, artist_id=old.artist_id, album="Box")))

    assert _albums(rig) == {there.metadata.album_id: ("Box", old.artist_id)}
    assert answer["renamed_albums"] == [
        {"album_id": there.metadata.album_id, "old_name": "OKNOTOK", "new_name": "Box"}
    ]


def test_singles_given_another_artist_and_year_keep_their_id(rig: Rig) -> None:
    singles = [rig.add(name, album=None, year=1992) for name in ("Pop", "Drill")]
    _, album_id = _row_ids(singles[0])

    answer = _saved(rig.post(rig.body(singles, artist="On a Friday", year=1991)))

    assert answer["renamed_albums"] == []
    assert {rig.track(t.uuid_id).metadata.album_id for t in singles} == {album_id}
    [(row_id, name, year, artist)] = rig.sql(
        "SELECT al.id, al.name, al.year, ar.name FROM albums al JOIN artists ar"
        " ON ar.id = al.artist_id"
    )
    assert (row_id, name, year, artist) == (album_id, None, 1991, "On a Friday")


def test_an_album_split_between_two_artists_is_not_renamed(rig: Rig) -> None:
    own = rig.add("Airbag")
    guest = rig.add("Rabbit", artist="Thom Yorke", album_artist="Radiohead")
    old_artist, old_album = _row_ids(own)
    assert _row_ids(guest) == (old_artist, old_album)

    answer = _saved(rig.post(rig.body([own, guest], artist="On a Friday", album="Drill")))

    # The guest's track stays with its album artist, so neither part is the whole album.
    assert (answer["changed_count"], answer["renamed_albums"]) == (2, [])
    assert old_album not in _albums(rig)
    own_row, guest_row = [_row_ids(rig.track(t.uuid_id)) for t in (own, guest)]
    assert guest_row[0] == old_artist != own_row[0]
    assert _albums(rig) == {
        own_row[1]: ("Drill", own_row[0]),
        guest_row[1]: ("Drill", old_artist),
    }


# --- many edits in a row -----------------------------------------------------------


def _words(*names: str | None) -> set[str]:
    return set(re.findall(r"[a-z]+", " ".join(n or "" for n in names).lower()))


def _check_catalog(rig: Rig, titles: list[str]) -> None:
    """Every track is there and fits its album and artist, every artist and album has
    a track, and the search index holds the names of the rows and nothing else."""
    tracks = rig.sql(
        "SELECT m.track_id, m.title, COALESCE(m.album_artist, m.artist), m.album,"
        " ar.id, ar.name, al.id, al.name, al.artist_id FROM trackmetadata m"
        " JOIN artists ar ON ar.id = m.artist_id JOIN albums al ON al.id = m.album_id"
    )
    assert sorted(t[1] for t in tracks) == titles
    for _, title, artist, album, artist_id, artist_row, _, album_row, album_artist_id in tracks:
        assert artist.strip().lower() == artist_row.lower(), title
        assert (album or "").lower() == (album_row or "").lower(), title
        assert album_artist_id == artist_id, title
    artists, albums = _artists(rig), _albums(rig)
    assert set(artists) == {t[4] for t in tracks}
    assert set(albums) == {t[6] for t in tracks}
    indexed = {
        "artists": {i: _words(name) for i, name in artists.items()},
        "albums": {i: _words(name, artists[a]) for i, (name, a) in albums.items()},
        "tracks": {t[0]: _words(t[1], t[2], t[3]) for t in tracks},
    }
    for word in _words("Alpha Beta Gamma One Two"):
        for kind, rows in indexed.items():
            assert _found(rig, kind, word) == {i for i, has in rows.items() if word in has}, word


def test_the_catalog_stays_whole_through_many_renames_and_merges(rig: Rig) -> None:
    dice = random.Random(4)
    names = ["Alpha", "alpha ", "Beta", "BETA", "Gamma"]
    added = [
        rig.add(
            f"T{n}",
            artist=names[n % 5],
            album_artist="Gamma" if n % 7 == 3 else None,
            album=["One", "Two", None][n % 3],
        )
        for n in range(14)
    ]
    titles = sorted(f"T{n}" for n in range(14))
    outcomes: set[str] = set()

    for _ in range(40):
        tracks = [rig.track(t.uuid_id) for t in added]
        one = dice.choice(tracks).metadata
        if dice.random() < 0.6:
            old = (one.album_artist or one.artist or "").strip().lower()
            tagged = [
                t
                for t in tracks
                if old
                in [(v or "").strip().lower() for v in (t.metadata.artist, t.metadata.album_artist)]
            ]
            body = rig.rename(tagged, dice.choice(names), artist_id=one.artist_id)
        else:
            album = [t for t in tracks if t.metadata.album_id == one.album_id]
            split = {
                "album": dice.choice(["One", "Two"]),
                "album_artist": dice.choice(names),
            }
            body = rig.body(album, **split)
        before = rig.snapshot()

        response = rig.post(body)

        if response.status_code == 409:
            assert response.json()["detail"]["error"] == "album_name_in_use"
            assert rig.snapshot() == before
            outcomes.add("refused")
        elif _saved(response)["renamed_albums"] and "new_artist_name" in body:
            outcomes.add("renamed")
        _check_catalog(rig, titles)

    assert outcomes == {"refused", "renamed"}

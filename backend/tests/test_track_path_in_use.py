"""Which track holds a name: ``Database.track_path_in_use`` and
``Database.track_identities_in_folder``.

The server asks before it deletes, moves or names a file, so both must find a
track under every spelling the filesystem treats as the same name. APFS (macOS) folds Unicode case
and ignores the difference between composed and decomposed letters, and ingest
paths are not normalised, so ``Élan`` and ``élan`` name the same file. On a
case-sensitive filesystem the answer is then more careful than it needs to be,
which is the safe direction.
"""

from pathlib import Path

import pytest

from app.database import ANY_OWNER
from app.models.track import Track
from app.models.track_meta_data import TrackMetaData
from tests.owned_database import OwnedTestDatabase, add_test_user
from tests.track_editor_fixtures import _add_track, _db

# (the name as a track stores it, the name as it is asked for). Escapes stand
# where two spellings look alike on the screen.
SAME_NAME = {
    "case of ASCII letters": ("Art", "ART"),
    "case of an accented letter": ("Élan", "élan"),
    "accent stored composed": ("Caf\u00e9", "Cafe\u0301"),
    "accent stored decomposed": ("Cafe\u0301", "Caf\u00e9"),
    "sharp s stored": ("Straße", "STRASSE"),
    "sharp s asked": ("STRASSE", "straße"),
    "n after an apostrophe": ("\u0149", "\u02bcN"),
    "j with caron": ("\u01f0", "J\u030c"),
    "ffi ligature": ("\ufb03", "FFI"),
    "dotted capital I": ("\u0130", "i\u0307"),
    "Greek letter with two marks": ("\u0390", "\u0399\u0308\u0301"),
    "Greek two marks as one sign": ("\u0390", "\u0399\u0344"),
    "Hangul syllables and their letters": (
        "\ud55c\uae00",
        "\u1112\u1161\u11ab\u1100\u1173\u11af",
    ),
    "two marks in the other order": ("a\u0323\u0302", "a\u0302\u0323"),
    "iota below typed before the accent": ("\u03b1\u0345\u0301", "\u0391\u0301\u0345"),
    "letter with two marks stored composed": ("\u1ead", "A\u0302\u0323"),
    "a mark at the start": ("\u0301rt", "\u0301RT"),
    "full-width letter": ("\uff21", "\uff41"),
    "spaces at the edges": (" lead ", " LEAD "),
    "dots at the edges": ("..x.", "..X."),
}

DIFFERENT_NAME = {
    "an accent is not a case": ("Caf\u00e9", "Cafe"),
    "an accent on the first letter": ("Élan", "Elan"),
    "an accent on the last letter": ("Arte", "Art\u00e9"),
    "one character more": ("Art", "Art2"),
    "a mark at the start": ("\u0301rt", "rt"),
    "a full-width letter is not ASCII": ("\uff21", "A"),
    "a space at the start": (" lead", "lead"),
    "a space at the end": ("trail ", "trail"),
    "dots at the start": ("..x", "x"),
    "a dot inside": ("a.b", "ab"),
}


def _folder(name: str) -> str:
    return f"/music/owner/{name}"


def _song(name: str) -> str:
    """A file called ``name`` in a folder called ``name``."""
    return f"{_folder(name)}/{name}.flac"


def _tracks_in(db: OwnedTestDatabase, name: str) -> list[str]:
    rows = db.track_identities_in_folder(_folder(name), owner_id=ANY_OWNER)
    return [row["uuid_id"] for row in rows]


@pytest.mark.parametrize("stored,asked", SAME_NAME.values(), ids=SAME_NAME.keys())
def test_both_questions_find_a_track_under_another_spelling(
    db: OwnedTestDatabase, stored: str, asked: str
) -> None:
    track = _add_track(db, _song(stored), "B", "Art")

    assert db.track_path_in_use(_song(asked), owner_id=ANY_OWNER)
    assert _tracks_in(db, asked) == [track.uuid_id]


@pytest.mark.parametrize("stored,asked", DIFFERENT_NAME.values(), ids=DIFFERENT_NAME.keys())
def test_neither_question_takes_a_different_name_for_a_tracks(
    db: OwnedTestDatabase, stored: str, asked: str
) -> None:
    _add_track(db, _song(stored), "B", "Art")

    assert not db.track_path_in_use(_song(asked), owner_id=ANY_OWNER)
    assert _tracks_in(db, asked) == []


def test_the_excluded_track_is_excluded_under_every_spelling(tmp_path: Path) -> None:
    db = _db(tmp_path)
    track = _add_track(db, tmp_path / "owner" / "Élan" / "song.m4a", "A", "Art")
    variant = str(tmp_path / "owner" / "élan" / "song.m4a")

    assert db.track_path_in_use(variant, owner_id=ANY_OWNER)
    assert not db.track_path_in_use(variant, owner_id=ANY_OWNER, exclude_uuid=track.uuid_id)
    other = _add_track(db, tmp_path / "owner" / "Art" / "song.m4a", "B", "Art")
    assert db.track_path_in_use(variant, owner_id=ANY_OWNER, exclude_uuid=other.uuid_id)


# --- the owner clause --------------------------------------------------------------


def test_a_named_owner_sees_only_its_own_tracks(tmp_path: Path) -> None:
    db = _db(tmp_path)
    other = add_test_user(db, "other")
    mine = str(tmp_path / "owner" / "Art" / "song.m4a")
    theirs = str(tmp_path / "other" / "Art" / "song.m4a")
    _add_track(db, Path(mine), "A", "Art")
    assert db.add_track(
        Track(
            file_path=theirs,
            metadata=TrackMetaData(
                codec="aac",
                duration=1.0,
                bitrate_kbps=128.0,
                sample_rate_hz=44100,
                channels=2,
                title="B",
                artist="Art",
            ),
        ),
        owner_id=other,
    )

    assert db.track_path_in_use(mine, owner_id=db.owner_id)
    assert not db.track_path_in_use(mine, owner_id=other)
    assert db.track_path_in_use(theirs, owner_id=other)
    assert not db.track_path_in_use(theirs, owner_id=db.owner_id)
    assert db.track_path_in_use(mine, owner_id=ANY_OWNER)
    assert db.track_path_in_use(theirs, owner_id=ANY_OWNER)
    folder = str(Path(theirs).parent)
    assert db.track_identities_in_folder(folder, owner_id=db.owner_id) == []
    assert len(db.track_identities_in_folder(folder, owner_id=other)) == 1

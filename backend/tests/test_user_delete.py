"""The offline hard delete.

Steps (each idempotent; a rerun starts again from step 1):
1. mark (``deleting_at``, sessions, art capture);
2. remove the user's files; 3. delete the rows (FTS by the shared derivations,
registry order, captured unreferenced art); 4. sweep orphaned art files;
5. delete the ``users`` row and the capture.

All data lives under ``tmp_path``.
"""

import shutil
from collections.abc import Callable
from pathlib import Path
from typing import NoReturn

import pytest

from app.database.database import Database
from app.database.table_registry import owner_predicate
from app.services import user_delete
from app.services.user_delete import (
    DeletePaths,
    DeleteRefused,
    check_delete_guards,
    run_user_delete,
)
from tests.cli_fixtures import add_user, cli_settings, sql
from tests.crash import Crash
from tests.rows import must
from tests.user_delete_world import (
    FTS_TABLES,
    SERVER_WIDE_TABLES,
    USER_ROWS,
    BareUser,
    World,
    build_marked_world,
    dump,
    exists,
    fts_snapshot,
    owned_ids,
    table_names,
    user_rows,
)

_Step = Callable[[Database, dict, DeletePaths], None]


def _crash_after(monkeypatch: pytest.MonkeyPatch, step_number: int) -> list[_Step]:
    original: list[_Step] = list(user_delete.STEPS)

    def crashing(db: Database, user: dict, paths: DeletePaths) -> NoReturn:
        original[step_number - 1](db, user, paths)
        raise Crash(f"after step {step_number}")

    patched = list(original)
    patched[step_number - 1] = crashing
    monkeypatch.setattr(user_delete, "STEPS", patched)
    return original


def _sam(world: World) -> dict:
    return must(world.db.get_user(world.sam))


def _import_folder_note(world: World) -> tuple[str, str]:
    """The one setting step 2 writes: this user's import folder is done."""
    return (f"import_folder_removed:{world.sam}", "1")


def _sam_files(world: World) -> list[Path]:
    return [p for k, p in world.files.items() if k.startswith("sam_")]


def _alex_files(world: World) -> list[Path]:
    return [p for k, p in world.files.items() if k.startswith("alex_")]


# --- the world itself is what the tests assume ------------------------------------------


def test_the_world_covers_every_table(user_delete_world: World) -> None:
    tables = table_names(user_delete_world.db)
    assert tables == set(USER_ROWS) | SERVER_WIDE_TABLES | FTS_TABLES
    sam, alex = (
        user_rows(user_delete_world.db, user_delete_world.sam),
        user_rows(user_delete_world.db, user_delete_world.alex),
    )
    for table in USER_ROWS:
        if table == "user_delete_art_capture":
            continue  # written by step 1
        assert sam[table], f"no row of Sam's in {table}"
        assert alex[table], f"no row of Alex's in {table}"


def test_each_registry_owner_predicate_selects_exactly_that_users_rows(
    user_delete_world: World,
) -> None:
    """The purge deletes each table by its registry predicate. A
    uuid-keyed child whose predicate matched on ``tracks.id`` would select
    nothing (FK cascades would hide that in the purge itself), so check the
    predicate directly against the independent ``USER_ROWS``."""
    for uid in (user_delete_world.sam, user_delete_world.alex):
        expected = user_rows(user_delete_world.db, uid)
        for table in set(USER_ROWS) - {"users"}:
            selected = set(
                sql(
                    user_delete_world.db,
                    f'SELECT * FROM "{table}" WHERE {owner_predicate(table)}',
                    (uid,),
                )
            )
            assert selected == expected[table], table


def test_there_are_exactly_five_steps() -> None:
    assert len(user_delete.STEPS) == 5


# --- guards (before anything changes) -----------------------------------------------


def _bare_sam(bare: BareUser) -> dict:
    return must(bare.db.get_user(bare.sam))


def test_guards_pass_for_an_ordinary_user(bare_user: BareUser) -> None:
    settings = bare_user.settings
    (settings.music_library_dir / "Sam").mkdir(parents=True)
    (settings.user_import_dir / "Sam").mkdir(parents=True)
    (settings.music_library_dir / ".import-unpack" / f"u{bare_user.sam}").mkdir(parents=True)

    check_delete_guards(bare_user.db, _bare_sam(bare_user), bare_user.paths)


def test_guards_pass_when_the_user_has_no_folders_yet(bare_user: BareUser) -> None:
    assert not (bare_user.settings.music_library_dir / "Sam").exists()
    assert not (bare_user.settings.user_import_dir / "Sam").exists()

    check_delete_guards(bare_user.db, _bare_sam(bare_user), bare_user.paths)


@pytest.mark.parametrize("folder", ["", ".", "..", "a/b", "..\\x", ".staging", "/tmp"])
def test_guards_refuse_a_folder_that_is_not_one_plain_component(
    bare_user: BareUser, folder: str
) -> None:
    sql(bare_user.db, "UPDATE users SET library_folder = ? WHERE id = ?", (folder, bare_user.sam))

    with pytest.raises(DeleteRefused):
        check_delete_guards(bare_user.db, _bare_sam(bare_user), bare_user.paths)


def test_guards_refuse_a_folder_that_holds_another_users(bare_user: BareUser) -> None:
    alex = add_user(bare_user.db, "alex")
    sql(bare_user.db, "UPDATE users SET library_folder = 'Sam/inside' WHERE id = ?", (alex,))

    with pytest.raises(DeleteRefused, match="refusing to delete it"):
        check_delete_guards(bare_user.db, _bare_sam(bare_user), bare_user.paths)


def _replace_with_symlink(path: Path, target: Path) -> None:
    shutil.rmtree(path)
    path.symlink_to(target, target_is_directory=True)


@pytest.mark.parametrize("root", ["music", "import", "workspace"])
def test_guards_refuse_a_symlinked_user_root(
    user_delete_world: World, paths: DeletePaths, root: str
) -> None:
    target = {
        "music": user_delete_world.files["sam_music"],
        "import": user_delete_world.settings.user_import_dir / "Sam",
        "workspace": user_delete_world.settings.music_library_dir
        / ".import-unpack"
        / f"u{user_delete_world.sam}",
    }[root]
    _replace_with_symlink(target, user_delete_world.files["alex_music"])
    before = dump(user_delete_world.db)

    with pytest.raises(DeleteRefused):
        check_delete_guards(user_delete_world.db, _sam(user_delete_world), paths)
    with pytest.raises(DeleteRefused):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert dump(user_delete_world.db) == before  # not even marked
    assert all(exists(p) for p in _alex_files(user_delete_world))
    assert user_delete_world.files["alex_master"].exists()


# --- step 1: mark ---------------------------------------------------------------------


def test_step_1_marks_revokes_and_captures_the_users_art(
    user_delete_world: World, paths: DeletePaths, monkeypatch: pytest.MonkeyPatch
) -> None:
    _crash_after(monkeypatch, 1)
    before = dump(user_delete_world.db)

    with pytest.raises(Crash):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert _sam(user_delete_world)["deleting_at"] is not None
    assert sql(
        user_delete_world.db,
        "SELECT count(*) FROM auth_sessions WHERE user_id = ?",
        (user_delete_world.sam,),
    ) == [(0,)]
    assert sql(
        user_delete_world.db,
        "SELECT count(*) FROM auth_sessions WHERE user_id = ?",
        (user_delete_world.alex,),
    ) == [(1,)]
    captured = {
        r[0]
        for r in sql(
            user_delete_world.db,
            "SELECT cover_art_id FROM user_delete_art_capture WHERE user_id = ?",
            (user_delete_world.sam,),
        )
    }
    assert captured == {user_delete_world.art["a"][0], user_delete_world.art["b"][0]}
    after = dump(user_delete_world.db)
    for table in set(before) - {"users", "auth_sessions", "user_delete_art_capture"}:
        assert after[table] == before[table], table
    assert all(exists(p) for p in _sam_files(user_delete_world))


def test_a_rerun_keeps_the_first_deleting_at(
    user_delete_world: World, paths: DeletePaths, monkeypatch: pytest.MonkeyPatch
) -> None:
    sql(
        user_delete_world.db,
        "UPDATE users SET deleting_at = 1234 WHERE id = ?",
        (user_delete_world.sam,),
    )
    _crash_after(monkeypatch, 1)

    with pytest.raises(Crash):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert _sam(user_delete_world)["deleting_at"] == 1234


# --- step 2: files ----------------------------------------------------------------------


def test_step_2_removes_only_the_users_files_and_follows_no_symlink(
    user_delete_world: World, paths: DeletePaths, monkeypatch: pytest.MonkeyPatch
) -> None:
    _crash_after(monkeypatch, 2)
    rows = dump(user_delete_world.db)

    with pytest.raises(Crash):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert not exists(user_delete_world.files["sam_music"])
    assert not exists(user_delete_world.settings.user_import_dir / "Sam")
    assert not exists(
        user_delete_world.settings.music_library_dir
        / ".import-unpack"
        / f"u{user_delete_world.sam}"
    )
    for path in _sam_files(user_delete_world):
        assert not exists(path), path
    for path in _alex_files(user_delete_world):
        assert exists(path), path
    assert user_delete_world.files["alex_master"].read_bytes().startswith(b"not really flac")
    assert sorted(p.name for p in user_delete_world.files["alex_music"].rglob("*.flac")) == [
        "01 Lucky.flac",
        "08 Idioteque.flac",
    ]
    assert user_delete_world.settings.music_library_dir.is_dir()
    assert (user_delete_world.settings.music_library_dir / ".staging").is_dir()
    assert user_delete_world.files["orphan_art"].exists()  # step 4's job
    after = dump(user_delete_world.db)
    for table in set(rows) - {"users", "auth_sessions", "user_delete_art_capture", "app_settings"}:
        assert after[table] == rows[table], table  # step 2 touches no other row
    assert after["app_settings"] == rows["app_settings"] | {_import_folder_note(user_delete_world)}


# --- step 3: rows ---------------------------------------------------------------------


def test_step_3_deletes_every_row_of_the_user_and_nothing_else(
    user_delete_world: World, paths: DeletePaths, monkeypatch: pytest.MonkeyPatch
) -> None:
    before = dump(user_delete_world.db)
    sam_before = user_rows(user_delete_world.db, user_delete_world.sam)
    _crash_after(monkeypatch, 3)

    with pytest.raises(Crash):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    after = dump(user_delete_world.db)
    sam_after = user_rows(user_delete_world.db, user_delete_world.sam)
    for table in USER_ROWS:
        if table in ("users", "user_delete_art_capture"):
            assert sam_after[table], f"{table} must survive until step 5"
            continue
        assert sam_after[table] == set(), table
        assert after[table] == before[table] - sam_before[table], table
    art_b = user_delete_world.art["b"][0]
    assert {r[0] for r in after["cover_arts"]} == {
        user_delete_world.art["a"][0],
        user_delete_world.art["c"][0],
        user_delete_world.art["d"][0],
    }
    assert art_b not in {r[0] for r in after["cover_arts"]}
    assert after["revision_counter"] == before["revision_counter"]
    assert after["app_settings"] == before["app_settings"] | {
        _import_folder_note(user_delete_world)
    }
    assert user_delete_world.art["b"][1].exists()  # files go in step 4


def test_step_3_leaves_no_fts_ghost_of_the_user(
    user_delete_world: World, paths: DeletePaths, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam_ids = owned_ids(user_delete_world.db, user_delete_world.sam)
    alex_ids = owned_ids(user_delete_world.db, user_delete_world.alex)
    before = fts_snapshot(user_delete_world.db)
    # The fixture really put Sam's tokens in every FTS table.
    zebra = sql(
        user_delete_world.db,
        "SELECT id FROM tracks WHERE uuid_id = ?",
        (user_delete_world.sam_uuids[1],),
    )[0][0]
    assert before[("fts_tracks", "renamedtitle")] == {zebra}
    assert before[("fts_tracks", "zebrafish")] == set()  # edited away
    # Zebrafish has album artist " Samvarious ": it names the
    # artist row and the track's FTS artist.
    assert before[("fts_artists", "samvarious")] and before[("fts_albums", "samonly")]
    assert before[("fts_tracks", "samvarious")] == {zebra}
    assert before[("fts_tracks", "radiohead")] & sam_ids["fts_tracks"]
    assert before[("fts_tracks", "radiohead")] & alex_ids["fts_tracks"]
    _crash_after(monkeypatch, 3)

    with pytest.raises(Crash):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    after = fts_snapshot(user_delete_world.db)
    for (table, token), rowids in after.items():
        assert not rowids & sam_ids[table], (table, token, rowids)
        assert rowids == before[(table, token)] - sam_ids[table], (table, token)
    for token in ("zebrafish", "renamedtitle", "uniquesam", "samonly", "samvarious"):
        for table in FTS_TABLES:
            assert after[(table, token)] == set(), (table, token)
    assert (
        after[("fts_tracks", "lucky")] == before[("fts_tracks", "lucky")] & alex_ids["fts_tracks"]
    )
    assert after[("fts_tracks", "lucky")]


# --- steps 4 and 5 ----------------------------------------------------------------------


def _assert_fully_deleted(
    world: World,
    before: dict[str, set],
    sam_before: dict[str, set],
    sam_fts_ids: dict[str, set[int]],
) -> None:
    after = dump(world.db)
    for table in USER_ROWS:
        assert after[table] == before[table] - sam_before[table], table
    assert {r[0] for r in after["cover_arts"]} == {
        world.art["a"][0],
        world.art["c"][0],
        world.art["d"][0],
    }
    assert world.db.get_user(world.sam) is None
    assert world.db.get_user(world.alex) is not None
    assert after["app_settings"] == before["app_settings"]  # the note went with the row
    assert not world.art["b"][1].exists()
    assert not world.files["orphan_art"].exists()
    for name in ("a", "c", "d"):
        assert world.art[name][1].exists(), name
    for path in _sam_files(world):
        assert not exists(path), path
    for path in _alex_files(world):
        assert exists(path), path
    assert world.files["alex_master"].exists()
    for (table, token), rowids in fts_snapshot(world.db).items():
        assert not rowids & sam_fts_ids[table], (table, token)


@pytest.fixture
def baseline(
    user_delete_world: World,
) -> tuple[dict[str, set], dict[str, set], dict[str, set[int]]]:
    return (
        dump(user_delete_world.db),
        user_rows(user_delete_world.db, user_delete_world.sam),
        owned_ids(user_delete_world.db, user_delete_world.sam),
    )


def test_a_full_run_deletes_the_user_last_and_only_their_unreferenced_art(
    user_delete_world: World,
    paths: DeletePaths,
    baseline: tuple[dict[str, set], dict[str, set], dict[str, set[int]]],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    seen = []
    original: list[_Step] = list(user_delete.STEPS)

    def spy(index: int) -> _Step:
        def step(db: Database, user: dict, paths: DeletePaths) -> None:
            seen.append((index, user_delete_world.db.get_user(user_delete_world.sam) is not None))
            return original[index](db, user, paths)

        return step

    monkeypatch.setattr(user_delete, "STEPS", [spy(i) for i in range(5)])

    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert seen == [(0, True), (1, True), (2, True), (3, True), (4, True)]
    _assert_fully_deleted(user_delete_world, *baseline)


def test_step_4_removes_art_files_no_row_references(
    user_delete_world: World, paths: DeletePaths, monkeypatch: pytest.MonkeyPatch
) -> None:
    _crash_after(monkeypatch, 4)

    with pytest.raises(Crash):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert not user_delete_world.art["b"][1].exists()
    assert not user_delete_world.files["orphan_art"].exists()
    for name in ("a", "c", "d"):
        assert user_delete_world.art[name][1].exists(), name
    assert user_delete_world.db.get_user(user_delete_world.sam) is not None


# --- a crash after each step, then a rerun, converges ------------------------------------


@pytest.mark.parametrize("step", [1, 2, 3, 4, 5])
def test_a_crash_after_any_step_then_a_rerun_converges(
    user_delete_world: World,
    paths: DeletePaths,
    baseline: tuple[dict[str, set], dict[str, set], dict[str, set[int]]],
    monkeypatch: pytest.MonkeyPatch,
    step: int,
) -> None:
    original = _crash_after(monkeypatch, step)

    with pytest.raises(Crash):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)
    monkeypatch.setattr(user_delete, "STEPS", original)
    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)
    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)  # and again: still a no-op

    _assert_fully_deleted(user_delete_world, *baseline)


def test_a_failure_inside_step_3_rolls_the_whole_transaction_back(
    user_delete_world: World, paths: DeletePaths, monkeypatch: pytest.MonkeyPatch
) -> None:
    before = dump(user_delete_world.db)
    real_order = user_delete.delete_order

    def failing_order() -> list[str]:
        order = list(real_order())
        return [*order, "__no_such_table__"]

    _crash_after(monkeypatch, 2)
    with pytest.raises(Crash):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)
    marked = dump(user_delete_world.db)
    monkeypatch.setattr(user_delete, "delete_order", failing_order)

    with pytest.raises(KeyError, match="__no_such_table__"):
        user_delete.STEPS[2](
            user_delete_world.db, _sam(user_delete_world), paths
        )  # step 3, unpatched

    assert dump(user_delete_world.db) == marked
    assert before["tracks"] == marked["tracks"]


# --- the art sweep and misconfigured directories ----------------------------------------


def test_the_art_sweep_matches_by_name_not_by_stored_directory(
    user_delete_world: World,
    paths: DeletePaths,
    baseline: tuple[dict[str, set], dict[str, set], dict[str, set[int]]],
) -> None:
    """A data dir reached by another spelling (APFS case, a moved or restored
    backup) must not make every referenced art file look orphaned."""
    for name in ("a", "c", "d"):
        art_id, path = user_delete_world.art[name]
        sql(
            user_delete_world.db,
            "UPDATE cover_arts SET file_path = ? WHERE id = ?",
            (f"/somewhere/else/cover_art/{path.name}", art_id),
        )

    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    for name in ("a", "c", "d"):
        assert user_delete_world.art[name][1].exists(), name
    assert not user_delete_world.art["b"][1].exists()
    assert not user_delete_world.files["orphan_art"].exists()


def test_the_art_sweep_removes_only_art_named_files(
    user_delete_world: World, paths: DeletePaths
) -> None:
    """Anything in cover_art/ that is not ``<sha256>.<ext>`` is not ours."""
    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert user_delete_world.files["not_art_photo"].exists()
    assert user_delete_world.files["not_art_notes"].exists()


def test_a_symlinked_cover_art_dir_is_refused(
    user_delete_world: World, paths: DeletePaths, tmp_path: Path
) -> None:
    pictures = tmp_path / "pictures"
    pictures.mkdir()
    (pictures / ("f" * 64 + ".jpg")).write_bytes(b"a picture")
    cover = user_delete_world.settings.app_data_dir / "cover_art"
    cover.rename(tmp_path / "real_cover_art")
    cover.symlink_to(pictures, target_is_directory=True)
    before = dump(user_delete_world.db)

    with pytest.raises(DeleteRefused):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert dump(user_delete_world.db) == before
    assert (pictures / ("f" * 64 + ".jpg")).exists()


def _overlapping_world(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, **overrides: object
) -> tuple[World, DeletePaths]:
    monkeypatch.chdir(tmp_path)
    world = build_marked_world(cli_settings(tmp_path, **overrides))
    return world, DeletePaths.from_settings(world.settings)


@pytest.mark.parametrize("folder", ["music", "data", "import"])
def test_a_user_root_that_is_a_configured_directory_is_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, folder: str
) -> None:
    """USER_IMPORT_DIR misconfigured as the parent of the other dirs: a user
    whose folder is named like one of them must not take it down."""
    world, paths = _overlapping_world(tmp_path, monkeypatch, user_import_dir=tmp_path)
    victim = add_user(world.db, folder)
    before = dump(world.db)

    with pytest.raises(DeleteRefused):
        run_user_delete(world.db, victim, paths)

    assert dump(world.db) == before
    assert world.files["alex_master"].exists()
    assert world.settings.app_data_dir.is_dir()
    assert world.settings.music_library_dir.is_dir()


def test_a_user_root_containing_another_users_root_is_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """With USER_IMPORT_DIR = MUSIC_LIBRARY_DIR/.import-unpack (misconfigured),
    a user whose folder is named u<alex's id> has an import root that is Alex's
    unpack folder."""
    world, paths = _overlapping_world(
        tmp_path, monkeypatch, user_import_dir=tmp_path / "music" / ".import-unpack"
    )
    victim = add_user(world.db, f"u{world.alex}")
    before = dump(world.db)

    with pytest.raises(DeleteRefused):
        run_user_delete(world.db, victim, paths)

    assert dump(world.db) == before
    assert world.files["alex_workspace"].exists()


# --- the user's deletion quarantine (.deleting/<id>) ----------------------------------


def _quarantine(world: World, uid: int) -> Path:
    path = world.settings.music_library_dir / ".deleting" / str(uid) / "op" / "track.flac"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"quarantined master")
    return path


def test_step_2_removes_only_the_users_quarantine_folder(
    user_delete_world: World, paths: DeletePaths, monkeypatch: pytest.MonkeyPatch
) -> None:
    sam_q, alex_q = (
        _quarantine(user_delete_world, user_delete_world.sam),
        _quarantine(user_delete_world, user_delete_world.alex),
    )
    _crash_after(monkeypatch, 2)

    with pytest.raises(Crash):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    deleting = user_delete_world.settings.music_library_dir / ".deleting"
    assert not exists(deleting / str(user_delete_world.sam))
    assert alex_q.read_bytes() == b"quarantined master"
    assert deleting.is_dir()
    assert not exists(sam_q)


def test_a_symlinked_quarantine_folder_is_refused(
    user_delete_world: World, paths: DeletePaths
) -> None:
    alex_q = _quarantine(user_delete_world, user_delete_world.alex)
    deleting = user_delete_world.settings.music_library_dir / ".deleting"
    (deleting / str(user_delete_world.sam)).symlink_to(
        deleting / str(user_delete_world.alex), target_is_directory=True
    )
    before = dump(user_delete_world.db)

    with pytest.raises(DeleteRefused):
        run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    assert dump(user_delete_world.db) == before
    assert alex_q.read_bytes() == b"quarantined master"


# --- import-folder archive unpacks ------------------------------------------------------


def test_a_users_import_unpack_reservations_and_unpack_folders_go_with_the_user(
    user_delete_world: World, paths: DeletePaths
) -> None:
    """The unpack folders live in the user's ``workspace/u<id>/`` and the
    reservations are owned rows of ``storage_reservations`` of purpose
    ``import_unpack``: both go with the user, the other user's stay."""
    from app.services.storage_ledger import IMPORT_UNPACK

    workspace = user_delete_world.settings.music_library_dir / ".import-unpack"
    for uid in (user_delete_world.sam, user_delete_world.alex):
        sql(
            user_delete_world.db,
            "INSERT INTO storage_reservations (owner_id, purpose, subject_ref, bytes, "
            "lease_boot_id, created_at) VALUES (?, ?, NULL, 500, 'boot', 0)",
            (uid, IMPORT_UNPACK),
        )
        folder = workspace / f"u{uid}" / ("unpack-" + "a" * 32) / "Album"
        folder.mkdir(parents=True)
        (folder / "a.mp3").write_bytes(b"a")

    run_user_delete(user_delete_world.db, user_delete_world.sam, paths)

    rows = sql(
        user_delete_world.db,
        "SELECT owner_id FROM storage_reservations WHERE purpose = ?",
        (IMPORT_UNPACK,),
    )
    assert [tuple(r) for r in rows] == [(user_delete_world.alex,)]
    assert not exists(workspace / f"u{user_delete_world.sam}")
    assert (
        workspace / f"u{user_delete_world.alex}" / ("unpack-" + "a" * 32) / "Album" / "a.mp3"
    ).exists()

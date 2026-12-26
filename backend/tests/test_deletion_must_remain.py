"""A deletion may name the copy that must remain. The worker deletes a target
only while that copy is in the owner's library with its file and no accepted
deletion of it waits or runs; else the target ends ``failed`` with ``other_copy_gone`` and
nothing of it changes.
"""

from collections.abc import Callable

import pytest

from tests.chmod_denial import without_access
from tests.deletion_world import (
    NOW,
    World,
    accept_job,
    add_master,
    drain,
    files_under,
    item,
    journal,
    live,
    make_executor,
    path_of,
    revision,
)

FIRST_OP = "00000000-0000-4000-8000-000000000001"
LAST_OP = "ffffffff-ffff-4fff-8fff-ffffffffffff"
UNKNOWN = "00000000-0000-4000-8000-0000000000ee"


def _pair(world: World) -> tuple[str, str]:
    return add_master(world, "a.flac"), add_master(world, "k.flac")


def _target(world: World, uuid_id: str) -> tuple[str, int | None]:
    return uuid_id, revision(world, uuid_id)


def _outcome(world: World, op: str, uuid_id: str) -> tuple[str, str | None]:
    row = item(world, op, uuid_id)
    return row["status"], row["error"]


def test_of_two_deletions_that_keep_each_others_track_one_runs(world: World) -> None:
    a, k = _pair(world)
    delete_a = accept_job(world, _target(world, a), must_remain=k, now=NOW)
    delete_k = accept_job(world, _target(world, k), must_remain=a, now=NOW + 1)

    drain(make_executor(world))

    assert _outcome(world, delete_a, a) == ("failed", "other_copy_gone")
    assert _outcome(world, delete_k, k) == ("deleted", None)
    assert live(world, a)
    assert files_under(world.music) == {"owner/a.flac": b"master a.flac"}


def test_a_waiting_deletion_of_the_kept_copy_counts_although_it_runs_later(world: World) -> None:
    a, k = _pair(world)
    accept_job(world, _target(world, k), op=LAST_OP)
    accept_job(world, _target(world, a), must_remain=k, op=FIRST_OP)

    drain(make_executor(world))

    assert _outcome(world, FIRST_OP, a) == ("failed", "other_copy_gone")
    assert (live(world, a), live(world, k)) == (True, False)


def test_a_deletion_whose_kept_copy_is_deleted_by_then_changes_nothing(world: World) -> None:
    a, k = _pair(world)
    accept_job(world, _target(world, k))
    drain(make_executor(world))
    at_revision = revision(world, a)

    op = accept_job(world, _target(world, a), must_remain=k)
    drain(make_executor(world))

    assert _outcome(world, op, a) == ("failed", "other_copy_gone")
    assert (live(world, a), revision(world, a), journal(world, a)) == (True, at_revision, None)
    assert files_under(world.music) == {"owner/a.flac": b"master a.flac"}


def test_a_refused_deletion_of_the_kept_copy_does_not_count(world: World) -> None:
    a, k = _pair(world)
    c = add_master(world, "c.flac")
    # k's deletion is refused; c still waits, so that job stays unfinished.
    accept_job(world, (k, 999), (c, 999), op=LAST_OP)
    assert make_executor(world).run_one()
    accept_job(world, _target(world, a), must_remain=k, op=FIRST_OP)

    drain(make_executor(world))

    assert _outcome(world, FIRST_OP, a) == ("deleted", None)
    assert live(world, k)


@pytest.mark.parametrize(
    "kept_copy",
    [lambda world: add_master(world, "s.flac", owner=world.sam), lambda _: UNKNOWN],
    ids=["another-users", "unknown"],
)
def test_a_track_that_is_not_the_owners_is_no_kept_copy(
    world: World, kept_copy: Callable[[World], str]
) -> None:
    a = add_master(world, "a.flac")
    op = accept_job(world, _target(world, a), must_remain=kept_copy(world))

    drain(make_executor(world))

    assert _outcome(world, op, a) == ("failed", "other_copy_gone")
    assert live(world, a)


def test_a_kept_copy_without_its_file_is_no_kept_copy(world: World) -> None:
    a, k = _pair(world)
    op = accept_job(world, _target(world, a), must_remain=k)
    path_of(world, k).unlink()

    drain(make_executor(world))

    assert _outcome(world, op, a) == ("failed", "other_copy_gone")
    assert (live(world, a), journal(world, a)) == (True, None)
    assert files_under(world.music) == {"owner/a.flac": b"master a.flac"}


def test_nothing_is_deleted_while_the_kept_copys_file_cannot_be_looked_at(world: World) -> None:
    a = add_master(world, "a.flac")
    k = add_master(world, "shut/k.flac")
    op = accept_job(world, _target(world, a), must_remain=k)

    with without_access(path_of(world, k).parent):
        drain(make_executor(world))

    assert _outcome(world, op, a) == ("failed", "permission_refused")
    assert (live(world, a), journal(world, a)) == (True, None)
    assert path_of(world, a).read_bytes() == b"master a.flac"

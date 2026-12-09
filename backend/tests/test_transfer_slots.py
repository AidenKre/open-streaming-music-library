"""The in-process transfer count: four places for one sign-in, counted by its
session hash and nothing else. Taking a place never waits: a full sign-in is
answered at once. A place is given back exactly once, however many times its
holder's exit paths try."""

import threading

from app.services.transfer_count import TransferCount
from tests.rows import must

ONE, OTHER = "a" * 64, "b" * 64


def places_held(count: TransferCount, session_hash: str | None = None) -> int:
    """How many places the count has handed out, for one sign-in or all. The
    product only ever takes and gives back a place, so a test that needs the
    number reads the count's own table."""
    held = count._by_sign_in
    if session_hash is None:
        return sum(held.values())
    return held.get(session_hash, 0)


def test_one_sign_in_gets_four_places_then_none() -> None:
    count = TransferCount(per_sign_in=4)

    places = [count.try_acquire(ONE) for _ in range(4)]

    assert None not in places
    assert count.try_acquire(ONE) is None
    assert places_held(count, ONE) == 4


def test_another_sign_in_still_gets_its_own_four() -> None:
    count = TransferCount(per_sign_in=4)
    for _ in range(4):
        assert count.try_acquire(ONE) is not None

    others = [count.try_acquire(OTHER) for _ in range(4)]

    assert None not in others
    assert count.try_acquire(OTHER) is None
    assert count.try_acquire(ONE) is None


def test_a_released_place_can_be_taken_again() -> None:
    count = TransferCount(per_sign_in=1)
    place = must(count.try_acquire(ONE))

    assert place.release() is True

    assert places_held(count, ONE) == 0
    assert count.try_acquire(ONE) is not None


def test_a_place_is_given_back_exactly_once() -> None:
    count = TransferCount(per_sign_in=2)
    place = must(count.try_acquire(ONE))
    other = must(count.try_acquire(ONE))

    assert place.release() is True
    assert place.release() is False
    assert place.release() is False

    # A second release of the same place never frees someone else's.
    assert places_held(count, ONE) == 1
    assert count.try_acquire(ONE) is not None
    assert count.try_acquire(ONE) is None
    assert other.release() is True


def test_a_place_knows_its_session_hash() -> None:
    count = TransferCount(per_sign_in=1)

    assert must(count.try_acquire(ONE)).session_hash == ONE


def test_concurrent_takers_never_get_more_than_four_for_one_sign_in() -> None:
    count = TransferCount(per_sign_in=4)
    start = threading.Barrier(16, timeout=10)
    got = []

    def take() -> None:
        start.wait()
        place = count.try_acquire(ONE)
        if place is not None:
            got.append(place)

    threads = [threading.Thread(target=take) for _ in range(16)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(timeout=10)

    assert not any(thread.is_alive() for thread in threads)
    assert len(got) == 4
    assert places_held(count, ONE) == 4


def test_in_use_counts_one_sign_in_or_all_of_them() -> None:
    count = TransferCount(per_sign_in=4)
    count.try_acquire(ONE)
    count.try_acquire(ONE)
    count.try_acquire(OTHER)

    assert places_held(count, ONE) == 2
    assert places_held(count, OTHER) == 1
    assert places_held(count, "c" * 64) == 0
    assert places_held(count) == 3

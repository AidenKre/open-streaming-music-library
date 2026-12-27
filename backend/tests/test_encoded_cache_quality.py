"""``EncodedCache.remove_other_qualities``: what is left of the pre-warmed files once
the default quality is another one."""

from collections.abc import Generator
from pathlib import Path

import pytest

from app.services.encoded_cache import EncodedCache, EncodedCacheContext


class InOrder(type(Path())):
    """A folder listed by name."""

    def iterdir(self) -> Generator[Path, None, None]:
        yield from sorted(super().iterdir())


@pytest.fixture
def cache(tmp_path: Path) -> EncodedCache:
    cache = EncodedCache(EncodedCacheContext(InOrder(tmp_path / "cache"), max_size_bytes=0))
    for uuid_id in ("a", "b"):
        for quality in ("64", "128", "192"):
            cache.path_for(uuid_id, quality).write_bytes(b"x")
    return cache


def _names(cache: EncodedCache) -> set[str]:
    return {path.name for path in cache.ctx.cache_dir.iterdir()}


def test_only_the_files_of_the_current_quality_stay(cache: EncodedCache) -> None:
    folder = cache.ctx.cache_dir
    # A name of ours without a quality, one whose quality only ends like the current
    # one, and a file that is not the cache's.
    for name in ("old.m4a", "a__q1128.m4a", "notes.txt"):
        (folder / name).write_bytes(b"x")

    cache.remove_other_qualities(lambda: "128")

    assert _names(cache) == {"a__q128.m4a", "b__q128.m4a", "notes.txt"}

    cache.remove_other_qualities(lambda: None)

    assert _names(cache) == {"notes.txt"}


def test_a_quality_chosen_during_the_scan_keeps_its_files(cache: EncodedCache) -> None:
    answers = iter(["128", *["192"] * 5])

    cache.remove_other_qualities(lambda: next(answers))

    # The first file was still of the current quality when it was looked at.
    assert _names(cache) == {"a__q128.m4a", "a__q192.m4a", "b__q192.m4a"}

"""What unpacked files take from a disk, counted in its allocation blocks."""

import os

# The smallest allocation unit assumed (APFS/ext4); larger clusters (exFAT) are read from the disk.
_MIN_BLOCK = 4096


def disk_cost(declared: int, block: int = _MIN_BLOCK) -> int:
    """What unpacking one member of ``declared`` bytes may take from the disk:
    its data rounded up to a block, a block for its inode and one for the
    folder of its own. With no count cap, many tiny files would otherwise
    cost unreserved disk."""
    return -(-declared // block) * block + 2 * block


def block_size(path: str | os.PathLike[str]) -> int:
    """The disk's allocation unit at ``path``, at least 4 KiB."""
    try:
        return max(_MIN_BLOCK, os.statvfs(path).f_frsize)
    except (OSError, AttributeError):
        return _MIN_BLOCK

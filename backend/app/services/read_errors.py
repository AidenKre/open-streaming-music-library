"""Whether a failed read of an archive says anything about the archive."""

import errno

# The errnos of a drive or a network that fails, or of a system short of files or memory.
# libarchive passes the system's errno on. Its own numbers for a broken archive (-1 for
# ARCHIVE_ERRNO_MISC, EFTYPE or EILSEQ for the file format, EINVAL for a programmer's
# error) are not here, so they stay a refusal.
_PASSING_ERRNOS = (
    errno.EIO,
    errno.EMFILE,
    errno.ENFILE,
    errno.ENOMEM,
    errno.EAGAIN,
    errno.EACCES,
    errno.ENXIO,
    errno.ENODEV,
    errno.ESTALE,
    errno.ETIMEDOUT,
    errno.ECONNRESET,
    errno.EHOSTDOWN,
    errno.EHOSTUNREACH,
    errno.ENETDOWN,
    errno.ENETUNREACH,
)


def is_retryable_read_error(exc: BaseException) -> bool:
    """True when a failed read says nothing about the archive: any error of the system but EINVAL
    (zipfile's own seek in a broken one), or libarchive's with one of the errnos above."""
    return any(
        e.errno not in (None, errno.EINVAL)
        if isinstance(e, OSError)
        else getattr(e, "errno", None) in _PASSING_ERRNOS
        for e in (exc, exc.__context__)
        if e is not None
    )

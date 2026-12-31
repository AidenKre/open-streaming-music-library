"""A system error's short name, for a log line or a stored reason."""

import errno


def errno_name(error: OSError) -> str:
    """``error``'s errno name (``EACCES``), else its exception type's name."""
    name = None if error.errno is None else errno.errorcode.get(error.errno)
    return name or type(error).__name__

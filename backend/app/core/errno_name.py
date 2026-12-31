"""A system error's short name, for a log line or a stored reason."""


def errno_name(error: OSError) -> str:
    """``error``'s errno name (``EACCES``), else its exception type's name."""
    raise NotImplementedError

import errno

_ESCAPES = {"\\": "\\\\", "\n": "\\n", "\t": "\\t", "\r": "\\r"}


def escape_unprintable(text: str) -> str:
    """``text`` with backslash escapes for a backslash and for every character
    that is not printable, so a name can never forge a line or a field."""
    return "".join(_ESCAPES.get(c) or (c if c.isprintable() else repr(c)[1:-1]) for c in text)


def error_name(error: BaseException) -> str:
    """The errno name (``EROFS``) of an ``OSError`` that has one, else the type's
    name: never the text of the error, which can hold a path."""
    code = error.errno if isinstance(error, OSError) else None
    name = type(error).__name__
    return name if code is None else errno.errorcode.get(code, name)

"""Narrowing for values an invariant says are set."""


def not_none[T](value: T | None, what: str) -> T:
    """``value``; a ``RuntimeError`` naming ``what`` when it is None after all."""
    if value is None:
        raise RuntimeError(f"{what} is not set")
    return value

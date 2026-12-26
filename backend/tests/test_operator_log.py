"""The log an operator reads (``app/core/operator_log.py``)."""

from app.core.operator_log import operator_logger


def test_the_operator_log_has_the_name_that_the_tests_search_for() -> None:
    """The tests find an operator's lines by this name. Under another one, those that
    expect no line would pass whatever is logged."""
    assert operator_logger.name == "uvicorn.error"

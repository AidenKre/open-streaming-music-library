"""Cancellation: an in-memory token per running job that wakes the worker
promptly."""

import threading
from typing import NoReturn

from app.core import job_runtime
from app.core.job_runtime import CancelTokens

JOB = "6f1c0a7e-0000-4000-8000-000000000001"


def test_the_dead_request_cancel_is_gone_from_the_runtime() -> None:
    assert not hasattr(job_runtime, "request_cancel")


# --- in-memory cancellation tokens ----------------------------------------------------------------


def test_cancelling_a_registered_key_signals_its_token() -> None:
    tokens = CancelTokens()
    token = tokens.register((1, JOB))

    assert token.cancelled is False
    assert tokens.cancel((1, JOB)) is True
    assert token.cancelled is True
    assert token.wait(timeout=0) is True


def test_cancelling_an_unregistered_key_reports_nothing_was_signalled() -> None:
    tokens = CancelTokens()
    assert tokens.cancel((1, JOB)) is False


def test_registering_a_key_twice_returns_the_same_token() -> None:
    tokens = CancelTokens()
    assert tokens.register((1, JOB)) is tokens.register((1, JOB))


def test_tokens_are_per_key() -> None:
    tokens = CancelTokens()
    mine = tokens.register((1, JOB))
    other = tokens.register((2, JOB))

    tokens.cancel((1, JOB))

    assert (mine.cancelled, other.cancelled) == (True, False)


def test_a_discarded_key_is_forgotten() -> None:
    tokens = CancelTokens()
    old = tokens.register((1, JOB))
    tokens.discard((1, JOB))

    assert tokens.cancel((1, JOB)) is False
    assert old.cancelled is False
    assert tokens.register((1, JOB)) is not old


def test_a_waiter_on_another_thread_wakes_when_the_token_is_cancelled() -> None:
    tokens = CancelTokens()
    token = tokens.register((1, JOB))
    woke = []
    started = threading.Event()

    def waiter() -> None:
        started.set()
        woke.append(token.wait(timeout=10))

    thread = threading.Thread(target=waiter)
    thread.start()
    started.wait(timeout=5)
    tokens.cancel((1, JOB))
    thread.join(timeout=10)

    assert woke == [True]


def test_cancel_callbacks_run_once_and_late_callbacks_run_immediately() -> None:
    tokens = CancelTokens()
    token = tokens.register((1, JOB))
    calls = []
    token.on_cancel(lambda: calls.append("early"))

    tokens.cancel((1, JOB))
    tokens.cancel((1, JOB))
    token.on_cancel(lambda: calls.append("late"))

    assert calls == ["early", "late"]


def test_a_failing_cancel_callback_does_not_stop_the_others_or_the_canceller() -> None:
    tokens = CancelTokens()
    token = tokens.register((1, JOB))
    calls = []

    def broken() -> NoReturn:
        calls.append("broken")
        raise RuntimeError("callback failed")

    token.on_cancel(broken)
    token.on_cancel(lambda: calls.append("after"))

    assert tokens.cancel((1, JOB)) is True

    assert calls == ["broken", "after"]
    assert token.cancelled is True

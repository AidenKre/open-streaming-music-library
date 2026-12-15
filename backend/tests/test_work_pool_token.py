import threading
from collections.abc import Callable

from app.services.work_pool import MatcherToken, WorkPool


def _never() -> bool:
    return False


def _token() -> MatcherToken:
    pool = WorkPool(hard_maximum=4, base_budget=3, stop_poll_s=0.01)
    return pool.matcher_token


class _Call:
    """Runs one token call on its own thread and keeps its answer."""

    def __init__(self, fn: Callable[..., object], **kwargs: object) -> None:
        self.result: object = None
        self.answered = threading.Event()

        def run() -> None:
            self.result = fn(**kwargs)
            self.answered.set()

        self._thread = threading.Thread(target=run, daemon=True)
        self._thread.start()

    def wait(self) -> object:
        assert self.answered.wait(5.0), "the call did not return"
        self._thread.join(5.0)
        return self.result


def test_the_pool_holds_one_matcher_token() -> None:
    pool = WorkPool(hard_maximum=4, base_budget=3, stop_poll_s=0.01)
    assert isinstance(pool.matcher_token, MatcherToken)
    assert pool.matcher_token is pool.matcher_token


def test_one_holder_at_a_time() -> None:
    token = _token()
    assert token.try_take()
    assert not token.try_take()
    assert not _Call(token.try_take).wait()
    token.release()
    assert token.try_take()
    token.release()


def test_try_take_never_waits_for_a_held_token() -> None:
    token = _token()
    assert token.take(_never)
    # Answered while the token stays held: a waiting call would never return.
    assert _Call(token.try_take).wait() is False
    token.release()


def test_take_waits_for_the_release_and_then_holds_the_token() -> None:
    token = _token()
    assert token.try_take()
    call = _Call(token.take, should_stop=_never)
    token.release()
    assert call.wait() is True
    assert not token.try_take()
    token.release()


def test_take_returns_false_on_should_stop_and_takes_nothing() -> None:
    token = _token()
    assert token.try_take()
    stop = threading.Event()
    call = _Call(token.take, should_stop=stop.is_set)
    stop.set()
    assert call.wait() is False
    token.release()
    assert token.try_take()
    token.release()


def test_wait_free_returns_false_on_should_stop() -> None:
    token = _token()
    assert token.try_take()
    stop = threading.Event()
    call = _Call(token.wait_free, should_stop=stop.is_set)
    stop.set()
    assert call.wait() is False
    assert not token.try_take()
    token.release()


def test_wait_free_returns_true_on_release_and_leaves_the_token_free() -> None:
    token = _token()
    assert token.try_take()
    call = _Call(token.wait_free, should_stop=_never)
    token.release()
    assert call.wait() is True
    # The waiter took nothing: a later try_take gets the token.
    assert token.try_take()
    token.release()


def test_wait_free_on_a_free_token_returns_at_once_without_taking_it() -> None:
    token = _token()
    assert token.wait_free(should_stop=_never) is True
    assert token.try_take()
    token.release()

"""Privacy-safe request timings, local to the executing bridge worker."""

from contextlib import contextmanager
from contextvars import ContextVar
from functools import wraps
from time import monotonic

_trace = ContextVar("pixure_request_timings", default=None)


def begin(queued_at):
    now = monotonic()
    trace = None if queued_at is None else {
        "queueMs": max(0.0, (now - queued_at) * 1000),
        "edgeMs": 0.0,
        "networkMs": 0.0,
    }
    return _trace.set(trace), trace, now


def finish(token, trace, started):
    _trace.reset(token)
    if trace is not None:
        return {**{key: round(value, 1) for key, value in trace.items()},
                "elapsedMs": round((monotonic() - started) * 1000, 1)}
    return None


def record(stage, since):
    trace = _trace.get()
    if trace is not None:
        trace[stage] = trace.get(stage, 0) + (monotonic() - since) * 1000


@contextmanager
def span(stage):
    start = monotonic()
    try:
        yield
    finally:
        record(stage, start)


def timed(stage):
    def decorate(function):
        @wraps(function)
        def traced(*args, **kwargs):
            with span(stage):
                return function(*args, **kwargs)
        return traced
    return decorate

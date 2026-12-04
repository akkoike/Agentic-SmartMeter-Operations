"""Unit tests of the resilience of the external calls (T-68 follow-up, 2026-11-07): the S7 launch on TR-04 ran 4 A-02
runs in parallel, the model answered 429, five 429 opened the shared Foundry breaker ("circuit open after 0 failures")
and the 9 queued runs failed at once. Reproduced here first, then fixed."""

import threading
from concurrent.futures import ThreadPoolExecutor
from types import SimpleNamespace as NS

import httpx
import openai
import pytest

from ama17_agentrun.resilience import CircuitBreaker, CircuitOpen, Throttle, retry


class Clock:
    def __init__(self):
        self.now = 0.0

    def __call__(self):
        return self.now


def boom():
    raise OSError("down")


def test_an_in_flight_success_closes_the_breaker():
    """The incident: a call started before the breaker opened succeeds afterwards; the count was reset to 0 but the
    breaker stayed open, so every later call failed with "circuit open after 0 failures"."""
    breaker = CircuitBreaker("foundry", failures=5, clock=Clock())
    started, release = threading.Event(), threading.Event()

    def slow_success():
        started.set()
        release.wait(5)
        return "ok"

    with ThreadPoolExecutor(1) as pool:
        future = pool.submit(breaker.call, slow_success)
        started.wait(5)
        for _ in range(5):
            with pytest.raises(OSError):
                breaker.call(boom)
        with pytest.raises(CircuitOpen):
            breaker.call(lambda: "x")
        release.set()
        assert future.result() == "ok"
    assert breaker.call(lambda: "next") == "next"  # the dependency answered: closed again


def test_breaker_message_names_the_failures_that_opened_it():
    breaker = CircuitBreaker("table-runs", failures=2, clock=Clock())
    for _ in range(2):
        with pytest.raises(OSError):
            breaker.call(boom)
    with pytest.raises(CircuitOpen, match="after 2 failures"):
        breaker.call(lambda: None)


def test_errors_the_caller_does_not_count_never_open_the_breaker():
    breaker = CircuitBreaker("foundry", failures=5, clock=Clock(), counts=lambda e: not isinstance(e, KeyError))
    for _ in range(20):
        with pytest.raises(KeyError):
            breaker.call(lambda: {}["x"])
    assert not breaker.is_open and breaker.call(lambda: 1) == 1


def test_retry_waits_as_long_as_the_service_asks_within_the_cap():
    slept, calls = [], []

    def flaky():
        calls.append(1)
        if len(calls) < 3:
            raise KeyError("busy")
        return "done"

    assert retry(flaky, attempts=3, retry_on=(KeyError,), sleep=slept.append,
                 delay=lambda e, n: 12.0 if n == 1 else 90.0, max_delay=60.0) == "done"
    assert slept == [12.0, 60.0]


def test_throttle_makes_every_caller_wait_until_the_hold_ends():
    clock, slept = Clock(), []
    throttle = Throttle(clock=clock, sleep=slept.append)
    assert throttle.wait() == 0.0
    throttle.hold(10.0)
    clock.now = 4.0
    assert throttle.wait() == 6.0 and slept == [6.0]


# ---- Foundry: 13 runs, 4 at a time, the deployment answers 429 to the first calls ------------------------------------

def rate_limited(retry_after_ms: str = "1500") -> openai.RateLimitError:
    response = httpx.Response(429, headers={"retry-after-ms": retry_after_ms},
                              request=httpx.Request("POST", "https://example.test/openai/v1/responses"))
    return openai.RateLimitError("Too Many Requests", response=response, body=None)


def server_error() -> openai.InternalServerError:
    response = httpx.Response(500, request=httpx.Request("POST", "https://example.test/openai/v1/responses"))
    return openai.InternalServerError("boom", response=response, body=None)


def fake_foundry(failures: list, sleeps: list):
    """FoundryAgents with a fake OpenAI client: responses.create raises the errors of `failures` first (shared by all
    threads, like the deployment's token limit), then answers."""
    from ama17_agentrun.azure_clients import FoundryAgents

    lock, conversations = threading.Lock(), []

    def create(**kw):
        with lock:
            error = failures.pop(0) if failures else None
        if error is not None:
            raise error
        return NS(output=[], output_text='{"proposals": []}', id="resp", model="gpt-54-mini",
                  usage=NS(input_tokens=10, output_tokens=5), model_extra={})

    def new_conversation():
        with lock:
            conversations.append(1)
            return NS(id=f"conv_{len(conversations)}")

    client = NS(conversations=NS(create=new_conversation), responses=NS(create=create))
    agents = FoundryAgents.__new__(FoundryAgents)
    agents.openai = NS(with_options=lambda **kw: client)
    agents.setup_resilience(sleep=sleeps.append)
    return agents, conversations


def test_parallel_runs_survive_rate_limiting(settings):
    sleeps: list[float] = []
    agents, conversations = fake_foundry([rate_limited() for _ in range(5)], sleeps)  # five 429 opened the breaker on 2026-11-07
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(lambda _: agents.invoke(settings.agent("A-02"), "{}"), range(13)))
    assert len(results) == 13 and all(r.text == '{"proposals": []}' for r in results)
    assert not agents.breaker.is_open
    assert sleeps and max(sleeps) >= 1.5  # the Retry-After of the deployment (1.5 s here), not 0.5 seconds
    assert len(conversations) == 13 + 5  # a rate-limited attempt starts again in a fresh conversation


def test_rate_limit_waits_at_least_ten_seconds_and_doubles(settings):
    # 2026-11-08: Retry-After was 1 to 2 s and the retries kept the per-minute request window full of rejected calls
    sleeps: list[float] = []
    agents, _ = fake_foundry([rate_limited("1000") for _ in range(4)], sleeps)
    agents.invoke(settings.agent("A-02"), "{}")
    # the shared throttle also sleeps (the fake sleep does not move its clock): keep the retry pauses only
    assert [s for s in sleeps if s in (10.0, 20.0, 40.0, 60.0)] == [10.0, 20.0, 40.0, 60.0]
    assert min(sleeps) >= 10.0
    sleeps.clear()
    agents, _ = fake_foundry([rate_limited("45000")], sleeps)  # a longer Retry-After is kept
    agents.invoke(settings.agent("A-02"), "{}")
    assert 45.0 in sleeps and min(sleeps) >= 45.0


def test_server_errors_still_open_the_breaker(settings):
    sleeps: list[float] = []
    agents, _ = fake_foundry([server_error() for _ in range(20)], sleeps)
    for _ in range(3):
        with pytest.raises((openai.InternalServerError, CircuitOpen)):
            agents.invoke(settings.agent("A-02"), "{}")
    assert agents.breaker.is_open


# ---- Table `runs`: a taken quota slot is an answer, not a failure (T-39, 2026-11-08) ---------------------------------

class ConflictTable:
    """TableClient stand-in: rows already in `taken` answer ResourceExistsError, like the Table on a taken slot."""

    def __init__(self, taken: set[tuple[str, str]]):
        self.taken, self.created = taken, []

    def create_entity(self, entity):
        from azure.core.exceptions import ResourceExistsError

        key = (entity["PartitionKey"], entity["RowKey"])
        if key in self.taken:
            raise ResourceExistsError("EntityAlreadyExists")
        self.taken.add(key)
        self.created.append(key)

    def query_entities(self, flt, select=None):
        pk = flt.split("'")[1]
        return [{"RowKey": rk} for p, rk in self.taken if p == pk]


def test_taken_slots_do_not_open_the_table_breaker(monkeypatch):
    """The daily A-02 launch of S3 had more candidates than its 20 slots: every later candidate tried the 20 taken
    slots, five conflicts opened the breaker and the launch failed with HTTP 500 instead of skipping by quota."""
    from datetime import date, datetime, timezone

    import sys
    import types

    from ama17_agentrun.azure_clients import StorageRunStore
    from ama17_agentrun.quotas import Quotas

    pk = "quota-runs|A-02|2026-11-10"
    table = ConflictTable({(pk, f"{n:05d}") for n in (1, 2, 3, 4, 5, 6, 8)})  # slot 7 was given back
    tables = types.ModuleType("azure.data.tables")
    tables.TableClient = lambda **kw: table  # the package is only in the Linux build (linux-constraints.txt)
    monkeypatch.setitem(sys.modules, "azure.data", types.ModuleType("azure.data"))
    monkeypatch.setitem(sys.modules, "azure.data.tables", tables)
    store = StorageRunStore("https://example.test", credential=None)  # the breaker as the app builds it
    quotas, now = Quotas(store), datetime(2026, 11, 10, 0, 30, tzinfo=timezone.utc)
    assert quotas.run("A-02", date(2026, 11, 10), 8, "L-1", now) == 7  # slot 8 is taken (a conflict): the gap is found
    assert not store.breaker.is_open
    tries = len(table.created)
    for _ in range(30):  # all 8 taken: answered without touching the rows
        assert quotas.run("A-02", date(2026, 11, 10), 8, "L-1", now) is None
    assert len(table.created) == tries and not store.breaker.is_open
    for n in range(10):  # conflicts alone never open it either
        assert store.insert(pk, f"{n % 8 + 1:05d}", {}) is False
    assert not store.breaker.is_open
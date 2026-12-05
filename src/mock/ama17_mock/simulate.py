"""Live meter simulation job (caj-ama17-metersim, design doc 6.1): generates every elapsed data interval since the
last run with the same generator as nb_backfill and writes it to the mock-side tables.

Live data starts at the switch time (the end of the backfill, 04 D-66 (c)); the prepaid balances there are recomputed
with the same generator, so the first live interval continues the backfill exactly.
"""

import time
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone

from ama17_data.generator import Dataset, GeneratorState
from ama17_data.scenario import Scenario

from .clock import DataClock, floor_interval
from .scenarios import ScenarioLibrary
from .store import Store, entities_for, get_json, put_json, write_partition

TABLES = ("readings", "feeder", "events")


def partition_of(ts: datetime) -> str:
    return ts.strftime("%Y%m%d%H%M")


@dataclass
class RunResult:
    intervals: int
    transactions: int
    seconds: float
    data_time: datetime
    deleted: int


class Simulator:
    def __init__(self, store: Store, dataset: Dataset, library: ScenarioLibrary, switch_time: datetime | None = None,
                 retention_days: int = 3, max_intervals_per_run: int = 8):
        self.store = store
        self.dataset = dataset
        self.library = library
        self.switch_time = switch_time or dataset.config.end
        self.retention = timedelta(days=retention_days)
        self.max_intervals = max_intervals_per_run

    # ---------- persisted settings ----------
    def clock(self, real_now: datetime) -> DataClock:
        data = get_json(self.store, "sim", "clock")
        if data:
            return DataClock.from_dict(data)
        return DataClock("normal", real_now, floor_interval(self.switch_time))

    def set_mode(self, mode: str, real_now: datetime) -> DataClock:
        """Switches normal/accelerated; data time continues from the next interval to generate."""
        clock = DataClock(mode, real_now, self.state().next_interval)
        put_json(self.store, "sim", "clock", clock.to_dict())
        return clock

    def state(self) -> GeneratorState:
        data = get_json(self.store, "sim", "state")
        if data:
            return GeneratorState.from_dict(data)
        state = self.dataset.state_at(self.switch_time)  # first start: recompute from the window start once
        put_json(self.store, "sim", "state", state.to_dict())
        return state

    def active_scenario(self) -> Scenario | None:
        data = get_json(self.store, "sim", "scenario")
        if not data or not data.get("name"):
            return None
        activated = datetime.strptime(data["activatedAt"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        return self.library.build(data["name"], activated, self.dataset.config.seed)

    def activate(self, name: str, at: datetime | None = None) -> Scenario:
        """Injects a scenario at the next data interval (or `at`)."""
        at = at or self.state().next_interval
        scenario = self.library.build(name, at, self.dataset.config.seed)  # validates before saving
        put_json(self.store, "sim", "scenario", {"name": name, "activatedAt": at.strftime("%Y-%m-%dT%H:%M:%SZ")})
        return scenario

    def clear(self) -> None:
        put_json(self.store, "sim", "scenario", {"name": "", "activatedAt": ""})
        state = self.state()
        state.top_up_disabled.clear()
        put_json(self.store, "sim", "state", state.to_dict())

    # ---------- the job ----------
    def run(self, real_now: datetime) -> RunResult:
        started = time.perf_counter()
        clock = self.clock(real_now)
        state = self.state()
        scenario = self.active_scenario()
        target = clock.completed_until(real_now)
        transactions = intervals = 0
        while state.next_interval < target and intervals < self.max_intervals:
            ts = state.next_interval
            batch = self.dataset.batch_at(ts, state, scenario)
            partition = partition_of(ts)
            transactions += write_partition(self.store, "readings", partition, entities_for(batch.readings, partition, "meterId"))
            transactions += write_partition(self.store, "feeder", partition, entities_for(batch.feeder_readings, partition, "assetId"))
            if batch.events:
                transactions += write_partition(self.store, "events", partition, entities_for(batch.events, partition, "eventId"))
            put_json(self.store, "sim", "state", state.to_dict())  # after the data: a rerun repeats the interval idempotently
            intervals += 1
        deleted = self.cleanup(state.next_interval)
        return RunResult(intervals, transactions, time.perf_counter() - started, state.next_interval, deleted)

    def cleanup(self, data_now: datetime) -> int:
        """Deletes sent rows older than the retention (by data time). Unsent rows stay until they are sent."""
        cutoff = partition_of(data_now - self.retention)
        deleted = 0
        for table in TABLES:
            for partition in self.store.partitions_before(table, cutoff):
                for entity in self.store.query_partition(table, partition):
                    if entity.get("sentAt"):
                        self.store.delete(table, partition, entity["RowKey"])
                        deleted += 1
        return deleted

"""Mock-side demo reset (T-33, nb_reset requirement ③): puts the mock HES/MDMS back to the normal state at a given data
time, so the live data that follows continues the normal values exactly.

  1. The active scenario is cleared.
  2. The rows the mock generated from `resume_at` on (an accelerated run produces data ahead of real time), and the
     rows that were never sent before it, are deleted from the readings, feeder and events tables, so neither the
     scenario's future intervals nor its events are sent later.
  3. The generator state (prepaid balances, top-up switches) is recomputed for `resume_at` in the normal state, exactly
     as the live job would have reached it without a scenario (Dataset.state_at).
  4. The data clock goes back to normal mode (data time = real time) and the push cursor to `resume_at`.
The intervals between the scenario and `resume_at` are rebuilt on the Fabric side by nb_reset with the same generator.
Customers (I-04, custpush) and the received proposals are not touched.

Run as a one-off execution of a mock job (infra/scripts/ops/demo-reset.ps1):
  python -m ama17_mock.reset --resume-at 2026-11-07T06:15:00Z [--seed 42] [--dry-run]
"""

import argparse
import json
import os
import sys
from dataclasses import asdict, dataclass, field, replace
from datetime import datetime, timezone

from .clock import DataClock, floor_interval
from .simulate import TABLES, Simulator, partition_of
from .store import get_json, put_json


@dataclass
class ResetResult:
    resume_at: str
    previous_next_interval: str
    previous_cursor: str
    previous_mode: str
    previous_scenario: str
    deleted_rows: dict[str, int] = field(default_factory=dict)
    dry_run: bool = False


def _iso(ts: datetime) -> str:
    return ts.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _parse(text: str) -> datetime:
    return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def reset(simulator: Simulator, resume_at: datetime, real_now: datetime, dry_run: bool = False) -> ResetResult:
    if resume_at != floor_interval(resume_at):
        raise ValueError("resume_at must be aligned to 15 minutes")
    if resume_at < simulator.switch_time:
        raise ValueError("resume_at is before the switch time (the backfill covers that period)")
    if resume_at > floor_interval(real_now):
        raise ValueError("resume_at is ahead of real time; the normal clock would go backwards")
    store, step = simulator.store, simulator.dataset.step
    saved = get_json(store, "sim", "state")  # read only: Simulator.state() would write a first state
    next_interval = _parse(saved["nextInterval"]) if saved else simulator.switch_time
    clock = simulator.clock(real_now)
    scenario = get_json(store, "sim", "scenario") or {}
    cursor_data = get_json(store, "push", "cursor")
    cursor = _parse(cursor_data["next"]) if cursor_data else simulator.switch_time
    result = ResetResult(_iso(resume_at), _iso(next_interval), _iso(cursor), clock.mode, scenario.get("name", ""),
                         {t: 0 for t in TABLES}, dry_run)
    # Unsent rows before resume_at start at the cursor; generated rows end at the state's next interval.
    ts = min(cursor, resume_at)
    while ts < max(next_interval, cursor):
        for table in TABLES:
            doomed = [e["RowKey"] for e in store.query_partition(table, partition_of(ts))
                      if ts >= resume_at or not e.get("sentAt")]
            result.deleted_rows[table] += len(doomed)
            if doomed and not dry_run:
                store.delete_many(table, partition_of(ts), doomed)
        ts += step
    if dry_run:
        return result
    put_json(store, "sim", "scenario", {"name": "", "activatedAt": ""})
    put_json(store, "sim", "state", simulator.dataset.state_at(resume_at).to_dict())
    put_json(store, "sim", "clock", DataClock("normal", real_now, resume_at).to_dict())
    put_json(store, "push", "cursor", {"next": _iso(resume_at)})
    return result


def main(argv: list[str] | None = None) -> int:
    from ama17_data import GeneratorConfig, generate

    from .scenarios import ScenarioLibrary
    from .store import AzureTableStore, MemoryStore

    parser = argparse.ArgumentParser(prog="ama17_mock.reset")
    parser.add_argument("--resume-at", required=True, help="ISO 8601 UTC, aligned to 15 minutes")
    parser.add_argument("--seed", type=int, default=GeneratorConfig.seed)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)
    endpoint = os.environ.get("AMA17_TABLE_ENDPOINT", "")
    switch = os.environ.get("AMA17_SWITCH_TIME")
    simulator = Simulator(AzureTableStore(endpoint) if endpoint else MemoryStore(),
                          generate(replace(GeneratorConfig(), seed=args.seed)), ScenarioLibrary(),
                          _parse(switch) if switch else None)
    result = reset(simulator, _parse(args.resume_at), datetime.now(timezone.utc), args.dry_run)
    print(json.dumps(asdict(result)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

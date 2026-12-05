"""Mock-side demo reset (T-33, nb_reset requirement ③): after scenarios and the accelerated clock, the mock goes back
to the normal state at a data time and continues exactly like a mock that never ran a scenario."""

import json
from datetime import timedelta

import pytest

from ama17_mock.reset import reset
from ama17_mock.simulate import TABLES, partition_of
from ama17_mock.store import get_json, put_json

STEP = timedelta(minutes=15)


def payloads(store, table, ts):
    return {e["RowKey"]: json.loads(e["payload"]) for e in store.query_partition(table, partition_of(ts))}


def mark_sent(store, until):
    for table in TABLES:
        for partition in list(store.tables.get(table, {})):
            if partition < partition_of(until):
                rows = [{**e, "sentAt": "2026-11-01T00:20:00Z"} for e in store.query_partition(table, partition)]
                store.submit(table, partition, rows)
    put_json(store, "push", "cursor", {"next": until.strftime("%Y-%m-%dT%H:%M:%SZ")})


def scenario_run(simulator):
    """Normal for 4 intervals, then S2 (MTR-0002 balance 80, LOW_CREDIT) and S4 (outage events) in accelerated mode,
    which generates data 8 intervals ahead of real time; 6 intervals are sent."""
    sim = simulator(max_intervals_per_run=50)
    switch = sim.switch_time
    real = switch + 4 * STEP
    sim.run(real)
    sim.activate("S2_low_credit")
    sim.set_mode("accelerated", real)
    sim.run(real + timedelta(minutes=2))  # 2 intervals with S2
    sim.activate("S4_outage")
    sim.run(real + timedelta(minutes=8))  # 6 more with S4
    mark_sent(sim.store, switch + 10 * STEP)
    return sim, real


def test_reset_returns_to_the_normal_state_and_continues_like_a_clean_mock(simulator):
    sim, real = scenario_run(simulator)
    assert sim.state().next_interval == sim.switch_time + 12 * STEP  # ahead of real time
    resume = sim.switch_time + 6 * STEP
    now = resume + timedelta(minutes=3)
    result = reset(sim, resume, now)
    assert result.previous_mode == "accelerated" and result.previous_scenario == "S4_outage"
    assert result.deleted_rows["readings"] == 6 * 100 and result.deleted_rows["events"] > 0
    assert sim.active_scenario() is None and sim.clock(now).mode == "normal"
    assert sim.clock(now).now(now) == resume and sim.state().next_interval == resume
    assert get_json(sim.store, "push", "cursor") == {"next": resume.strftime("%Y-%m-%dT%H:%M:%SZ")}
    for table in TABLES:  # nothing from the resume time on is left to be sent
        assert all(p < partition_of(resume) for p in sim.store.tables.get(table, {}))
    # The next live intervals equal those of a mock that never ran a scenario.
    clean = simulator(max_intervals_per_run=50)
    clean.run(resume + 3 * STEP)
    sim.run(resume + 3 * STEP)
    for i in range(3):
        ts = resume + i * STEP
        assert payloads(sim.store, "readings", ts) == payloads(clean.store, "readings", ts)
        assert payloads(sim.store, "feeder", ts) == payloads(clean.store, "feeder", ts)
        assert payloads(sim.store, "events", ts) == {}
    assert sim.state().balances == clean.state().balances  # MTR-0002 recomputed, top-up back on
    assert not sim.state().top_up_disabled


def test_reset_is_idempotent_and_dry_run_changes_nothing(simulator):
    sim, _ = scenario_run(simulator)
    resume = sim.switch_time + 6 * STEP
    before = json.dumps(sim.store.tables, sort_keys=True, default=str)
    planned = reset(sim, resume, resume, dry_run=True)
    assert planned.dry_run and planned.deleted_rows["readings"] == 600
    assert json.dumps(sim.store.tables, sort_keys=True, default=str) == before
    reset(sim, resume, resume)
    after = json.dumps(sim.store.tables, sort_keys=True, default=str)
    again = reset(sim, resume, resume)
    assert again.deleted_rows == {t: 0 for t in TABLES}
    state = json.loads(after)["state"]
    assert json.loads(json.dumps(sim.store.tables, sort_keys=True, default=str))["state"]["sim"]["state"] == state["sim"]["state"]


def test_unsent_rows_before_the_resume_time_are_dropped(simulator):
    sim, _ = scenario_run(simulator)
    put_json(sim.store, "push", "cursor", {"next": (sim.switch_time + 5 * STEP).strftime("%Y-%m-%dT%H:%M:%SZ")})
    unsent = sim.store.query_partition("readings", partition_of(sim.switch_time + 5 * STEP))
    sim.store.submit("readings", unsent[0]["PartitionKey"], [{**e, "sentAt": ""} for e in unsent])
    result = reset(sim, sim.switch_time + 6 * STEP, sim.switch_time + 6 * STEP)
    assert result.deleted_rows["readings"] == 7 * 100
    assert sim.store.query_partition("readings", partition_of(sim.switch_time + 5 * STEP)) == []
    assert sim.store.query_partition("readings", partition_of(sim.switch_time + 4 * STEP))  # sent rows stay


def test_reset_deletes_in_transactions_of_up_to_100(simulator):
    """T-39 (2026-11-08): deleting one row at a time, the reset after an accelerated day of 2,000 meters did not finish
    in the job's 600 s. One interval of 100 meters is one delete transaction, not 100 calls."""
    sim, _ = scenario_run(simulator)
    sim.store.transactions.clear()
    result = reset(sim, sim.switch_time + 6 * STEP, sim.switch_time + 6 * STEP)
    deletes = [t for t in sim.store.transactions if t[0] == "readings" and t[2] < 0]
    assert result.deleted_rows["readings"] == 600 and len(deletes) == 6 and all(-n <= 100 for *_, n in deletes)


def test_delete_many_splits_a_partition_into_transactions_of_100():
    from ama17_mock.store import MemoryStore

    store = MemoryStore()
    rows = [{"PartitionKey": "p", "RowKey": f"{i:04d}"} for i in range(250)]
    for i in range(0, 250, 100):
        store.submit("readings", "p", rows[i:i + 100])
    store.delete_many("readings", "p", [r["RowKey"] for r in rows])
    assert store.query_partition("readings", "p") == [] and [t[2] for t in store.transactions[3:]] == [-100, -100, -50]


@pytest.mark.parametrize("offset,now_offset", [(timedelta(minutes=7), timedelta(hours=1)),  # not aligned
                                               (-STEP, timedelta(hours=1)),  # before the switch time
                                               (2 * STEP, STEP)])  # ahead of real time
def test_reset_refuses_bad_times(simulator, offset, now_offset):
    sim = simulator()
    with pytest.raises(ValueError):
        reset(sim, sim.switch_time + offset, sim.switch_time + now_offset)

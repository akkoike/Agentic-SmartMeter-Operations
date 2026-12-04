"""Data side of the demo reset (nb_reset, T-33 requirement ②): the received data is compared with the normal data of
the generator to find where a scenario (or the accelerated clock) changed it, and the rebuilt intervals equal what a
mock that never ran a scenario sends."""

import base64
import json
import re
import sys
from dataclasses import replace
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
for path in (REPO / "src" / "data", REPO / "src" / "fabric", REPO / "src" / "mock"):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))

import ama17_backfill as backfill  # noqa: E402
import ama17_reset as reset  # noqa: E402
from ama17_data import GeneratorConfig, contract, generate  # noqa: E402
from ama17_mock.scenarios import ScenarioLibrary  # noqa: E402
from ama17_mock.simulate import Simulator, partition_of  # noqa: E402
from ama17_mock.store import MemoryStore  # noqa: E402

SMALL = replace(GeneratorConfig(), days=2, feeders=1, transformers_per_feeder=2, meters_per_transformer=50)
STEP = timedelta(minutes=15)


def live(sim, intervals):
    """Totals of what the mock generated, as the Eventhouse query would sum them."""
    out = {}
    for ts in intervals:
        readings = [json.loads(e["payload"]) for e in sim.store.query_partition("readings", partition_of(ts))]
        feeder = [json.loads(e["payload"]) for e in sim.store.query_partition("feeder", partition_of(ts))]
        events = sim.store.query_partition("events", partition_of(ts))
        if readings or feeder or events:
            out[ts] = reset.Totals(len(readings), sum(r["importKWh"] for r in readings),
                                   sum(r["balance"] for r in readings if "balance" in r), len(feeder),
                                   sum(r["suppliedKWh"] for r in feeder), len(events))
    return out


def mock(intervals=12, scenario=None, at=None, accelerated_ahead=0):
    sim = Simulator(MemoryStore(), generate(SMALL), ScenarioLibrary(), SMALL.end, max_intervals_per_run=500)
    switch = sim.switch_time
    if scenario:
        sim.run(switch + at * STEP)
        sim.activate(scenario)
    sim.run(switch + intervals * STEP)
    if accelerated_ahead:
        sim.set_mode("accelerated", switch + intervals * STEP)
        sim.run(switch + intervals * STEP + timedelta(minutes=accelerated_ahead))
    return sim


def test_normal_live_data_is_not_touched():
    sim = mock()
    until = SMALL.end + 12 * STEP
    expected = reset.expected_totals(SMALL, SMALL.end, until)
    observed = live(sim, expected)
    assert reset.affected_from(observed, expected, until) == (until, "nothing differs")


def test_expected_totals_from_a_later_start_equal_the_live_values():
    """state_at(start) gives the same balances as running from the switch time, so the scan can start days later."""
    sim = mock(intervals=40)
    start, until = SMALL.end + 30 * STEP, SMALL.end + 40 * STEP
    expected = reset.expected_totals(SMALL, start, until)
    assert reset.affected_from(live(sim, expected), expected, until)[1] == "nothing differs"


@pytest.mark.parametrize("scenario,why", [("S3_theft", r"kWh|events"), ("S2_low_credit", r"events|balance"),
                                          ("S4_outage", r"kWh|events")])
def test_the_first_scenario_interval_is_found(scenario, why):
    sim = mock(intervals=16, scenario=scenario, at=6)
    until = SMALL.end + 16 * STEP
    expected = reset.expected_totals(SMALL, SMALL.end, until)
    since, reason = reset.affected_from(live(sim, expected), expected, until)
    assert SMALL.end + 6 * STEP <= since < until and re.search(why, reason), (since, reason)
    assert all(not reset.differs(live(sim, expected).get(t), expected[t]) for t in expected if t < SMALL.end + 6 * STEP)


def test_a_missing_interval_and_data_ahead_of_real_time_are_found():
    sim = mock(intervals=12, accelerated_ahead=4)  # 4 intervals generated ahead of `until`
    until = SMALL.end + 12 * STEP
    expected = reset.expected_totals(SMALL, SMALL.end, until)
    observed = live(sim, list(expected) + [until + i * STEP for i in range(4)])
    assert reset.affected_from(observed, expected, until) == (until, f"4 intervals at or after {reset.iso(until)}")
    del observed[SMALL.end + 9 * STEP]
    assert reset.affected_from(observed, expected, until) == (SMALL.end + 9 * STEP, "missing")


def test_rebuilt_messages_equal_a_clean_mock_and_the_gap_fill(tmp_path):
    since, until = SMALL.end + 5 * STEP, SMALL.end + 9 * STEP
    counts = reset.write_normal_messages(SMALL, since, until, "gap-reset-202611071200", tmp_path / "r")
    assert counts["intervals"] == 4 and counts["events"] == 0 and counts["readings"] == 4 * 100
    ours = [json.loads(line) for f in sorted((tmp_path / "r").glob("c2gap-*.jsonl"))
            for line in f.read_text(encoding="utf-8").splitlines()]
    backfill.gap_messages(SMALL, SMALL.end, [since + i * STEP for i in range(4)], "gap-reset-202611071200", tmp_path / "g")
    theirs = [json.loads(line) for f in sorted((tmp_path / "g").glob("c2gap-*.jsonl"))
              for line in f.read_text(encoding="utf-8").splitlines()]
    assert contract.comparable(ours) == contract.comparable(theirs)
    assert {m["requestId"] for m in ours} == {"backfill-gap-reset-202611071200"}  # counted with the gap rows


def test_delete_predicates_use_only_allowed_operators_and_keep_customers():
    since = datetime(2026, 11, 6, 15, 45, tzinfo=timezone.utc)
    commands = dict(reset.delete_commands(since, whatif=False))
    assert set(commands) == {"Readings", "FeederReadings", "MeterEvents", "RawIngest"}
    for table, command in commands.items():
        assert command.startswith(f".delete table {table} records <| {table} | where ")
        operators = re.findall(r"\|\s*([a-z-]+)", command.split("<|", 1)[1])
        assert set(operators) <= {"where", "extend", "project"}, operators
        assert "datetime(2026-11-06T15:45:00Z)" in command
    assert "customers" not in commands["RawIngest"] and "'readings', 'feeder-readings', 'events'" in commands["RawIngest"]
    assert all("with (whatif=true)" in c for _, c in reset.delete_commands(since, whatif=True))
    assert reset.mirroring_command(False).endswith("with (IsEnabled=false)")
    assert "IsEnabled=true, Backfill=true, TargetLatencyInMinutes=5" in reset.mirroring_command(True)
    lake = dict(reset.lake_deletes(since))
    assert lake["silver_readings"] == "DELETE FROM silver_readings WHERE intervalStart >= TIMESTAMP '2026-11-06 15:45:00'"
    assert lake["silver_events"].endswith("occurredAt >= TIMESTAMP '2026-11-06 15:45:00'")
    assert lake["gold_energy_balance"] == "DELETE FROM gold_energy_balance WHERE date >= DATE '2026-11-06'"
    assert "gold_prepaid_status" not in lake and "silver_customers" not in lake and "silver_billing" not in lake


def test_scan_start_never_precedes_the_switch_time():
    until = SMALL.end + timedelta(days=2)
    assert reset.scan_start(SMALL, until, 7) == SMALL.end
    assert reset.scan_start(SMALL, until, 1) == SMALL.end + timedelta(days=1)
    assert reset.scan_start(SMALL, until, 7, "2026-11-02T10:07:00Z") == SMALL.end + timedelta(hours=10)


def test_operator_comes_from_the_token_claims():
    claims = {"oid": "8f0c2d4e-1a2b-4c3d-9e8f-0123456789ab", "upn": "operator@contoso.example", "aud": "pbi"}
    token = "e30." + base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=") + ".sig"
    assert reset.operator_from_jwt(token) == {"objectId": claims["oid"], "upn": claims["upn"]}
    with pytest.raises(ValueError):
        reset.operator_from_jwt("e30." + base64.urlsafe_b64encode(b'{"oid": "x"}').decode().rstrip("=") + ".sig")


def test_the_observed_query_parses_rows():
    rows = [{"intervalStart": "2026-11-06T15:45:00Z", "readings": 2000, "kwh": 1.5, "balance": 10.0, "feeders": 50,
             "feederKwh": 2.0, "events": 3}]
    assert reset.observed_totals(rows) == {datetime(2026, 11, 6, 15, 45, tzinfo=timezone.utc): reset.Totals(2000, 1.5, 10.0, 50, 2.0, 3)}
    assert "datetime(2026-11-06T15:45:00Z)" in reset.observed_query(datetime(2026, 11, 6, 15, 45, tzinfo=timezone.utc))
    assert reset.run_id(datetime(2026, 11, 7, 6, 15, tzinfo=timezone.utc)) == "gap-reset-202611070615"

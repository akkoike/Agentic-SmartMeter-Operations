"""Unit tests for the synthetic data generator (T-13, FR-01, spec 6.1-6.6)."""

import gzip
import json
from dataclasses import replace
from datetime import datetime, timedelta, timezone
from itertools import islice

import pytest

from ama17_data import __version__, generate
from ama17_data.cli import write_dataset

READING_KEYS = {"meterId", "intervalStart", "intervalMinutes", "importKWh", "quality"}


def test_same_seed_gives_identical_output(default_config):
    small = replace(default_config, days=1, feeders=1, transformers_per_feeder=2, meters_per_transformer=10)
    first = [(b.readings, b.feeder_readings) for b in generate(small).iter_intervals()]
    second = [(b.readings, b.feeder_readings) for b in generate(small).iter_intervals()]
    assert first == second
    other = [(b.readings, b.feeder_readings) for b in generate(replace(small, seed=7)).iter_intervals()]
    assert other != first


def test_reiterating_restarts_from_the_seed(sample):
    dataset, batches, _ = sample
    again = next(dataset.iter_intervals())
    assert again.readings == batches[0].readings


def test_any_interval_can_be_computed_on_its_own(sample):
    """Random access: the live mock side resumes at any time and must match the backfill (04 D-66 (c))."""
    dataset, batches, _ = sample
    target = batches[150]
    state = dataset.state_at(target.interval_start)
    alone = dataset.batch_at(target.interval_start, state)
    assert alone.readings == target.readings
    assert alone.feeder_readings == target.feeder_readings
    following = dataset.batch_at(state.next_interval, state)
    assert following.readings == batches[151].readings


def test_state_round_trips_through_a_dict(sample):
    from ama17_data.generator import GeneratorState

    dataset, batches, _ = sample
    state = dataset.state_at(batches[10].interval_start)
    restored = GeneratorState.from_dict(state.to_dict())
    assert dataset.batch_at(restored.next_interval, restored).readings == batches[10].readings


def test_full_window_is_2000_meters_x_96_x_30_days(default_config):
    dataset = generate(default_config)
    intervals = sum(1 for _ in dataset.interval_starts())
    assert len(dataset.topology.meters) == 2000
    assert intervals == 96 * 30
    first = next(dataset.iter_intervals())
    assert len(first.readings) == 2000
    assert len(first.feeder_readings) == 40 + 4


def test_reading_shape_matches_the_ingest_json(sample):
    _, batches, _ = sample
    for row in islice((r for b in batches for r in b.readings), 20000):
        assert READING_KEYS <= row.keys()
        assert row["intervalMinutes"] == 15
        assert row["intervalStart"].endswith("Z")
        assert row["quality"] in {"VALID", "ESTIMATED", "MISSING"}
        if row["quality"] == "VALID":
            assert {"exportKWh", "voltageV", "currentA", "powerFactor"} <= row.keys()
            assert 210 <= row["voltageV"] <= 250 and 0.92 <= row["powerFactor"] <= 0.98


def test_clean_transformers_carry_only_6_to_8_percent_technical_loss(sample):
    dataset, batches, _ = sample
    clean = {tr.asset_id for tr in dataset.topology.transformers if not tr.hotspot}
    meters = {m.meter_id: m.transformer_id for m in dataset.topology.meters}
    checked = 0
    for batch in batches:
        sums, complete = {}, {a: True for a in clean}
        for r in batch.readings:
            t = meters[r["meterId"]]
            if t in clean:
                sums[t] = sums.get(t, 0.0) + r["importKWh"]
                complete[t] &= r["quality"] != "MISSING"
        for a in batch.feeder_readings:
            if a["assetId"] in clean and complete[a["assetId"]]:
                ratio = a["suppliedKWh"] / sums[a["assetId"]]
                assert 1.06 - 0.002 <= ratio <= 1.08 + 0.002, (a, ratio)
                checked += 1
    assert checked > 1000


def test_feeder_supply_adds_line_loss_to_its_transformers(sample):
    dataset, batches, _ = sample
    feeder_of = {tr.asset_id: tr.feeder_id for tr in dataset.topology.transformers}
    for batch in batches[:10]:
        by_feeder = {}
        for a in batch.feeder_readings:
            if a["assetType"] == "TRANSFORMER":
                by_feeder[feeder_of[a["assetId"]]] = by_feeder.get(feeder_of[a["assetId"]], 0.0) + a["suppliedKWh"]
        for a in batch.feeder_readings:
            if a["assetType"] == "FEEDER":
                assert 1.005 - 0.001 <= a["suppliedKWh"] / by_feeder[a["assetId"]] <= 1.010 + 0.001


def test_total_loss_above_20_percent_and_tampering_explains_at_least_5_points(sample):
    dataset, _, _ = sample
    summary = dataset.summary()
    assert 0.20 <= summary["lossRate"] <= 0.23
    assert summary["lossRate"] - summary["lossRateIfTamperedMetersFixed"] >= 0.05
    assert summary["hotspotTransformers"] == 20 and summary["tamperedMeters"] == 240


def test_scenario_meters_are_on_a_clean_transformer(sample):
    dataset, _, _ = sample
    topo = dataset.topology
    assert not next(tr for tr in topo.transformers if tr.asset_id == "TR-01").hotspot
    by_meter = {c.meter_id: c for c in topo.customers}
    assert (by_meter["MTR-0001"].payment_type, by_meter["MTR-0001"].preferred_language) == ("POSTPAID", "en")
    assert (by_meter["MTR-0002"].payment_type, by_meter["MTR-0002"].vulnerable) == ("PREPAID", False)
    assert (by_meter["MTR-0003"].payment_type, by_meter["MTR-0003"].vulnerable) == ("PREPAID", True)
    assert not any(m.tampered for m in topo.meters if m.meter_id in {"MTR-0001", "MTR-0002", "MTR-0003"})
    assert by_meter["MTR-0001"].arrears_amount == 0


def test_customers_sent_to_azure_have_no_personal_fields(sample):
    dataset, _, _ = sample
    for customer in dataset.topology.customers:
        sent = customer.transport()
        assert not {"name", "address", "phone"} & sent.keys()
        assert sent["timeZone"] == "Asia/Kolkata"
        assert sent["customerId"].startswith("CUS-") and customer.meter_id not in sent["customerId"]
        for consent in sent["consent"]:
            assert set(consent) == {"type", "legalBasis", "purpose", "grantedOn", "expiresOn", "withdrawnOn"}
        assert customer.mock_record()["name"].startswith("Demo Customer")


def test_missing_rate_and_estimated_after_recovery(sample):
    _, batches, _ = sample
    rows = [r for b in batches for r in b.readings]
    missing = sum(r["quality"] == "MISSING" for r in rows) / len(rows)
    assert 0.003 <= missing <= 0.007
    last = {}
    for r in rows:
        if r["quality"] == "ESTIMATED" and r["meterId"] in last:  # the first interval may follow a gap before the window
            assert last[r["meterId"]] == "MISSING"
        last[r["meterId"]] = r["quality"]


def test_prepaid_balance_stays_above_low_credit_threshold_in_normal_state(sample):
    dataset, batches, _ = sample
    prepaid = {c.meter_id for c in dataset.topology.customers if c.payment_type == "PREPAID"}
    for r in (r for b in batches for r in b.readings):
        if r["meterId"] in prepaid and r["quality"] != "MISSING":
            assert r["balance"] > 100
        if r["meterId"] not in prepaid:
            assert "balance" not in r


def test_collection_efficiency_is_about_80_percent_per_due_period(sample):
    dataset, _, billing = sample
    end = dataset.config.end.date().isoformat()
    periods = {}
    for b in billing:
        if b["dueDate"] < end:
            paid, billed = periods.get(b["billingPeriod"], (0.0, 0.0))
            periods[b["billingPeriod"]] = (paid + b["paidAmount"], billed + b["billedAmount"])
    assert len(periods) >= 5
    for period, (paid, billed) in periods.items():
        assert 0.75 <= paid / billed <= 0.85, period
    postpaid = {c.customer_id: c for c in dataset.topology.customers if c.payment_type == "POSTPAID"}
    assert len(billing) == 6 * len(postpaid)
    unpaid = {}
    for b in billing:
        if b["dueDate"] < end:
            unpaid[b["customerId"]] = unpaid.get(b["customerId"], 0.0) + b["billedAmount"] - b["paidAmount"]
        if b["paidAmount"] >= b["billedAmount"]:
            assert b["daysPastDue"] == 0
    for customer_id, customer in postpaid.items():
        assert customer.arrears_amount == pytest.approx(unpaid.get(customer_id, 0.0), abs=0.05)


def test_bills_cover_the_six_calendar_months_before_the_window_end(default_config):
    dataset = generate(replace(default_config, days=1, feeders=1, transformers_per_feeder=2, meters_per_transformer=10))
    bills = dataset.billing()
    assert sorted({b["billingPeriod"] for b in bills}) == ["2026-05", "2026-06", "2026-07", "2026-08", "2026-09", "2026-10"]
    for customer in dataset.topology.customers:
        history = customer.transport()["billingHistory"]
        if customer.payment_type == "PREPAID":
            assert history == []
            continue
        assert [h["billingPeriod"] for h in history] == ["2026-10", "2026-09", "2026-08", "2026-07", "2026-06", "2026-05"]
        assert all(set(h) == {"billingPeriod", "billedKWh", "billedAmount", "dueDate", "paidAmount", "daysPastDue"}
                   for h in history)
        assert history[0]["dueDate"] == "2026-11-15"


def test_cli_writes_the_dataset(tmp_path, default_config):
    small = replace(default_config, days=1, feeders=1, transformers_per_feeder=2, meters_per_transformer=10)
    summary = write_dataset(small, tmp_path)
    with gzip.open(tmp_path / "readings.jsonl.gz", "rt", encoding="utf-8") as f:
        assert sum(1 for _ in f) == 20 * 96
    customers = [json.loads(line) for line in (tmp_path / "customers.jsonl").read_text(encoding="utf-8").splitlines()]
    assert len(customers) == 20 and all("name" not in c for c in customers)
    assert json.loads((tmp_path / "summary.json").read_text(encoding="utf-8"))["meters"] == summary["meters"] == 20
    manifest = json.loads((tmp_path / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["version"] == __version__ and manifest["rows"]["readings"] == 20 * 96
    assert manifest["config"]["seed"] == 42 and "readings.jsonl.gz" in manifest["files"]


def test_same_seed_gives_identical_files(tmp_path, default_config):
    small = replace(default_config, days=1, feeders=1, transformers_per_feeder=2, meters_per_transformer=10)
    write_dataset(small, tmp_path / "a")
    write_dataset(small, tmp_path / "b")
    first = json.loads((tmp_path / "a" / "manifest.json").read_text(encoding="utf-8"))["files"]
    second = json.loads((tmp_path / "b" / "manifest.json").read_text(encoding="utf-8"))["files"]
    assert first == second


def test_files_use_lf_on_every_os(tmp_path, default_config):
    # The manifest hashes must be the same on Windows and on Linux (Fabric), so no CR in any written file.
    small = replace(default_config, days=1, feeders=1, transformers_per_feeder=2, meters_per_transformer=10)
    write_dataset(small, tmp_path)
    for path in tmp_path.iterdir():
        data = gzip.decompress(path.read_bytes()) if path.suffix == ".gz" else path.read_bytes()
        assert b"\r" not in data, path.name


def test_config_rejects_unaligned_end(default_config):
    with pytest.raises(ValueError):
        generate(replace(default_config, end=default_config.end.replace(minute=7)))


def test_ground_truth_has_positives_and_negatives(sample):
    dataset, _, _ = sample
    meters = dataset.topology.meters
    tampered = [m for m in meters if m.tampered]
    legit_low = [m for m in meters if m.legit_low]
    assert tampered and legit_low
    assert not {m.meter_id for m in tampered} & {m.meter_id for m in legit_low}
    assert all(m.daily_kwh <= 3.5 for m in legit_low)
    assert any(m.transformer_id in {t.asset_id for t in dataset.topology.transformers if t.hotspot} for m in legit_low)


def test_technical_loss_is_fixed_per_transformer(sample):
    dataset, _, _ = sample
    for tr in dataset.topology.transformers:
        assert 0.062 <= tr.technical_loss <= 0.078


def test_unpaid_customers_were_reminded_recently(sample):
    dataset, _, _ = sample
    end = dataset.config.end
    unpaid = [c for c in dataset.topology.customers if c.payer_profile == "partial"]
    assert unpaid
    for c in unpaid:
        notice = datetime.strptime(c.last_notice_at, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        assert end - timedelta(days=4) <= notice < end
        assert c.arrears_amount > 0
    on_time = [c for c in dataset.topology.customers if c.payment_type == "POSTPAID" and c.payer_profile == "on_time"]
    assert all(c.last_notice_at is None and c.arrears_amount == 0 for c in on_time)


def test_attribute_distribution_matches_the_approved_defaults(sample):
    dataset, _, _ = sample
    customers = dataset.topology.customers
    n = len(customers)
    share = lambda pred: sum(1 for c in customers if pred(c)) / n  # noqa: E731
    assert 0.57 <= share(lambda c: c.payment_type == "PREPAID") <= 0.63
    assert 0.57 <= share(lambda c: c.preferred_language == "hi") <= 0.63
    assert 0.32 <= share(lambda c: c.preferred_language == "en") <= 0.38
    assert 0.03 <= share(lambda c: c.preferred_language == "ja") <= 0.07
    assert 0.015 <= share(lambda c: c.vulnerable) <= 0.045
    assert {c.tariff_code for c in customers} == {"RES-PRE-1", "RES-POST-1"}
    assert all(item["withdrawnOn"] is None for c in customers for item in c.consent)

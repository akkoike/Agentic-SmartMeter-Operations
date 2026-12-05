"""Unit tests of the daily processing (T-19) on generator output (T-13 version 0.2.0) with local Spark 4.0."""

import json
from dataclasses import replace
from datetime import timedelta

import pytest
from conftest import load_raw, raw_rows

from ama17_daily import DailyConfig, gold, silver
from ama17_data import GeneratorConfig, contract, generate
from ama17_mock.scenarios import ScenarioLibrary

CFG = DailyConfig()


def _messages(dataset, adj=None):
    request_id, prefix = contract.backfill_ids("t19")
    return list(contract.iter_messages(dataset, request_id=request_id, batch_prefix=prefix, adj=adj))


def _customers(dataset):
    dataset.billing()
    return [c.transport() for c in dataset.topology.customers]


def _gold_inputs(spark, raw):
    readings, feeder, customers = silver.readings(raw).cache(), silver.feeder(raw).cache(), silver.customers(raw).cache()
    return readings, feeder, customers, silver.events(raw), silver.billing(customers)


# ---------- full topology, two days: loss rates (spec 6.6) ----------
@pytest.fixture(scope="module")
def full(spark):
    dataset = generate(replace(GeneratorConfig(), days=2))
    messages = _messages(dataset)
    summary = dataset.summary()
    raw = load_raw(spark, raw_rows(messages, _customers(dataset), contract._iso(dataset.config.end)))
    readings, feeder, customers, events, bills = _gold_inputs(spark, raw)
    balance = gold.energy_balance(readings, feeder, customers, CFG).cache()
    return dataset, summary, readings, balance


def _period_rate(balance, asset_type):
    rows = (balance.where(f"assetType = '{asset_type}'").groupBy("assetId")
            .agg({"lossKWh": "sum", "suppliedKWh": "sum"}).collect())
    return {r["assetId"]: r["sum(lossKWh)"] / r["sum(suppliedKWh)"] for r in rows}


def test_silver_readings_are_one_row_per_meter_and_interval_with_missing_interpolated(full):
    dataset, _, readings, _ = full
    assert readings.count() == 2000 * 96 * 2
    assert readings.select("meterId", "intervalStart").distinct().count() == readings.count()
    missing = readings.where("sourceQuality = 'MISSING'")
    assert missing.count() > 0 and missing.where("quality != 'ESTIMATED' or importKWh <= 0").count() == 0


def test_loss_rates_match_the_generator(full):
    """Clean transformers carry only technical loss (about 5.7-7.4 % of supply), the whole grid 20-23 %. With the
    readings as received (MISSING = 0, as the generator counts them) every transformer matches the generator exactly;
    Silver's interpolation of the missing intervals (0.5 %) lowers the loss rate by less than 1 point."""
    dataset, summary, readings, balance = full
    ours = _period_rate(balance, "TRANSFORMER")
    clean = [tr.asset_id for tr in dataset.topology.transformers if not tr.hotspot]
    assert all(0.055 <= ours[a] <= 0.075 for a in clean), {a: ours[a] for a in clean}
    meter_of = {m.meter_id: m.transformer_id for m in dataset.topology.meters}
    received = {}
    for r in readings.where("sourceQuality != 'MISSING'").groupBy("meterId").agg({"importKWh": "sum"}).collect():
        received[meter_of[r["meterId"]]] = received.get(meter_of[r["meterId"]], 0.0) + r["sum(importKWh)"]
    supplied = {r["assetId"]: r["sum(suppliedKWh)"] for r in
                balance.where("assetType = 'TRANSFORMER'").groupBy("assetId").agg({"suppliedKWh": "sum"}).collect()}
    for asset, rate in summary["transformerLossRate"].items():
        assert abs((1 - received[asset] / supplied[asset]) - rate) < 1e-4, asset
        assert 0 <= rate - ours[asset] < 0.01, (asset, ours[asset], rate)
    totals = balance.where("assetType = 'TRANSFORMER'").agg({"lossKWh": "sum", "suppliedKWh": "sum"}).collect()[0]
    overall = totals["sum(lossKWh)"] / totals["sum(suppliedKWh)"]
    assert 0.20 <= overall <= 0.23 and 0 <= summary["lossRate"] - overall < 0.01


def test_feeders_are_balanced_too(full):
    _, _, _, balance = full
    rates = _period_rate(balance, "FEEDER")
    assert len(rates) == 4 and all(0.0 < r < 0.5 for r in rates.values())


# ---------- small topology, 30 days, S3 on the last day: baseline and deterioration (04 D-67 (a)) ----------
@pytest.fixture(scope="module")
def month(spark):
    config = replace(GeneratorConfig(), feeders=1, transformers_per_feeder=2, meters_per_transformer=50)
    dataset = generate(config)
    s3_start = dataset.start + timedelta(days=config.days - 1)
    scenario = ScenarioLibrary().build("S3_theft", s3_start, config.seed)
    messages = _messages(dataset, scenario)
    customers = _customers(dataset)
    bills = dataset.billing()
    raw = load_raw(spark, raw_rows(messages, customers, contract._iso(config.end)))
    readings, feeder, silver_customers, events, silver_bills = _gold_inputs(spark, raw)
    balance = gold.energy_balance(readings, feeder, silver_customers, CFG).cache()
    return dataset, s3_start.date(), raw, readings, events, silver_customers, silver_bills, balance, bills


def test_normal_days_have_no_deterioration_but_record_the_threshold(month):
    dataset, s3_day, *_, balance, _ = month
    normal = balance.where(f"date < '{s3_day}'")
    assert normal.where("deteriorated").count() == 0
    hotspot = [tr.asset_id for tr in dataset.topology.transformers if tr.hotspot]
    assert normal.where(f"assetId = '{hotspot[0]}' and thresholdExceeded").count() == normal.where(f"assetId = '{hotspot[0]}'").count()
    assert normal.where("assetId = 'TR-01' and thresholdExceeded").count() == 0


def test_s3_day_alone_deteriorates_tr_01(month):
    _, s3_day, *_, balance, _ = month
    flagged = balance.where("deteriorated").select("assetId", "date", "deteriorationPoints").collect()
    assert {(r["assetId"], str(r["date"])) for r in flagged} >= {("TR-01", str(s3_day))}
    assert all(str(r["date"]) == str(s3_day) for r in flagged)


def test_default_deterioration_points_separate_normal_days_from_s3(month):
    """Records the evidence for the default of 2 points: the largest normal deviation and the S3 rise."""
    _, s3_day, *_, balance, _ = month
    normal = balance.where(f"date < '{s3_day}' and baselineLossRate is not null").agg({"deteriorationPoints": "max"}).collect()[0][0]
    s3 = balance.where(f"date = '{s3_day}' and assetId = 'TR-01'").collect()[0]["deteriorationPoints"]
    print(f"\nlargest normal deterioration {normal:.3f} points; S3 day TR-01 {s3:.3f} points")
    assert normal < CFG.deterioration_points < s3


def test_collection_efficiency_per_period_matches_the_generator(month):
    dataset, *_, silver_bills, _, bills = month
    end = dataset.config.end.date().isoformat()
    expected = {}
    for b in bills:
        if b["dueDate"] < end:
            expected.setdefault(b["billingPeriod"], [0.0, 0.0])
            expected[b["billingPeriod"]][0] += b["paidAmount"]
            expected[b["billingPeriod"]][1] += b["billedAmount"]
    ours = {r["billingPeriod"]: r["collectionEfficiency"] for r in gold.collection_efficiency(silver_bills).collect()}
    assert set(ours) == set(expected)
    for period, (paid, billed) in expected.items():
        assert abs(ours[period] - paid / billed) < 1e-9


def test_billing_is_not_duplicated_when_the_same_periods_arrive_again(month):
    *_, silver_bills, _, _ = month
    merged = silver.upsert(silver_bills, silver_bills, ["customerId", "billingPeriod"])
    assert merged.count() == silver_bills.count() == silver_bills.select("customerId", "billingPeriod").distinct().count()
    assert silver_bills.groupBy("customerId").count().where("count != 6").count() == 0


def test_a_snapshot_with_a_missing_part_never_becomes_the_latest(spark, month):
    dataset, *_ = month
    customers = [c.transport() for c in dataset.topology.customers]
    older = raw_rows([], customers, "2026-11-01T00:00:00Z", "SNAP-A")
    newer = raw_rows([], customers[:10], "2026-11-02T00:00:00Z", "SNAP-B", parts=[customers[:10], customers[10:20]])[:1]
    latest = silver.customers(load_raw(spark, older + newer))
    assert {r["snapshotId"] for r in latest.select("snapshotId").distinct().collect()} == {"SNAP-A"}
    assert latest.count() == len(customers)


def test_tampered_meters_have_a_lower_peer_ratio(month):
    dataset, _, _, readings, events, silver_customers, _, balance, _ = month
    features = gold.theft_features(readings, events, silver_customers, balance, CFG)
    last = features.agg({"date": "max"}).collect()[0][0]
    rows = {r["meterId"]: r for r in features.where(f"date = '{last}'").collect()}
    for tr in [t for t in dataset.topology.transformers if t.hotspot]:
        meters = dataset.topology.meters_of(tr.asset_id)
        tampered = [rows[m.meter_id]["peerRatio"] for m in meters if m.tampered]
        honest = [rows[m.meter_id]["peerRatio"] for m in meters if not m.tampered and not m.legit_low]
        assert tampered and max(tampered) < sorted(honest)[len(honest) // 2]
    assert rows["MTR-0001"]["tamperEvents"] >= 1  # S3 MAGNETIC_TAMPER on the last day


def test_prepaid_status_and_arrears_have_every_customer(month):
    dataset, _, _, readings, _, silver_customers, silver_bills, _, _ = month
    prepaid = gold.prepaid_status(readings, silver_customers, CFG)
    count = sum(1 for c in dataset.topology.customers if c.payment_type == "PREPAID")
    assert prepaid.count() == count and prepaid.where("balance is null or daysLeft is null or daysLeft <= 0").count() == 0
    row = prepaid.select("consentJson").first()
    assert {c["type"] for c in json.loads(row["consentJson"])} == {"PREPAID_CHOICE", "NOTIFICATION_CHANNEL"}
    arrears = gold.arrears(silver_bills, silver_customers)
    assert arrears.count() == len(dataset.topology.customers) - count
    assert arrears.where("collectionEfficiency is null").count() == 0


def test_billed_kwh_is_a_profile_model_not_the_readings(month):
    """The generator models monthly bills from each meter's profile (T-13), so billedKWh of the period that overlaps
    the 30 days is close to, not equal to, the metered readings (recorded in 06-tasks)."""
    dataset, _, _, readings, _, silver_customers, silver_bills, _, _ = month
    october = (silver_bills.where("billingPeriod = '2026-10'").select("meterId", "billedKWh"))
    metered = (readings.where("date >= '2026-10-03' and date <= '2026-10-31'").groupBy("meterId").agg({"importKWh": "sum"})
               .withColumnRenamed("sum(importKWh)", "kWh"))
    ratio = october.join(metered, "meterId").selectExpr("avg(billedKWh / (kWh * 31.0 / 29.0)) as r").collect()[0]["r"]
    assert 0.8 < ratio < 1.2, ratio

"""Bills as of a data time (T-97; FR-07, FR-13, NFR-12).

The mock side sends, with every customer snapshot, the six calendar months before the month of its data time, paid as
of that day. Before T-97 the bills were fixed at the window end (2026-05 to 2026-10), so from 2026-11-15 the 2026-10
month counted as due without any payment (collection efficiency 66.89 % in Gold instead of 80.44 %).
"""

import json
import math
from dataclasses import replace
from datetime import date, datetime, timezone

import pytest

from ama17_data import generate
from ama17_data.cli import main

DECEMBER = datetime(2026, 12, 2, 10, 0, tzinfo=timezone.utc)  # T-95 / T-97: the day the check failed
DATA_TIMES = [datetime(2026, 11, 2, tzinfo=timezone.utc), datetime(2026, 11, 20, 23, 45, tzinfo=timezone.utc), DECEMBER,
              datetime(2027, 1, 15, tzinfo=timezone.utc), datetime(2027, 1, 31, 23, 45, tzinfo=timezone.utc)]
SUMMARY_EFFICIENCY = 0.8044  # summary.json of T-13 (window end 2026-11-02)


@pytest.fixture(scope="module")
def dataset(default_config):
    """The default 2,000-meter topology (825 postpaid customers). Only methods that leave the customers unchanged."""
    return generate(replace(default_config, days=1))


def _due(bills, day: date) -> list[dict]:
    return [b for b in bills if b["dueDate"] < day.isoformat()]


def _efficiency(bills) -> float:
    return math.fsum(b["paidAmount"] for b in bills) / math.fsum(b["billedAmount"] for b in bills)


# ① a data time in December gives the months 2026-06 to 2026-11 with the payments made by then
def test_a_december_data_time_gives_june_to_november_paid_as_of_that_day(dataset):
    customers = dataset.customers_at(DECEMBER)
    postpaid = [c for c in customers if c.payment_type == "POSTPAID"]
    assert len(postpaid) == 825
    for c in postpaid:
        assert [b["billingPeriod"] for b in c.billing_history] == ["2026-11", "2026-10", "2026-09", "2026-08", "2026-07", "2026-06"]
        november, october = c.billing_history[0], c.billing_history[1]
        assert november["dueDate"] == "2026-12-15" and november["daysPastDue"] == 0  # not yet due
        assert october["dueDate"] == "2026-11-15"
        if c.payer_profile == "on_time":  # paid on time, so October is paid and nothing is overdue
            assert october["paidAmount"] == october["billedAmount"] and c.arrears_amount == 0
            assert all(b["daysPastDue"] == 0 for b in c.billing_history)
    bills = [b for c in postpaid for b in c.billing_history]
    due = _due(bills, DECEMBER.date())
    assert {b["billingPeriod"] for b in due} == {"2026-06", "2026-07", "2026-08", "2026-09", "2026-10"}
    assert abs(_efficiency(due) - SUMMARY_EFFICIENCY) < 0.01  # about the summary's 80 %, not 66.89 %
    for period in {b["billingPeriod"] for b in due}:
        assert 0.75 <= _efficiency([b for b in due if b["billingPeriod"] == period]) <= 0.85, period
    with_arrears = [c for c in postpaid if c.arrears_amount > 0]
    assert with_arrears and {c.customer_id for c in with_arrears} <= {c.customer_id for c in postpaid if c.payer_profile == "partial"}
    assert len(with_arrears) < len(postpaid) / 2  # the partial payers (248), not every postpaid customer
    for c in postpaid:  # arrearsAmount is the overdue unpaid total as of the data day
        overdue = math.fsum(b["billedAmount"] - b["paidAmount"] for b in _due(c.billing_history, DECEMBER.date()))
        assert c.arrears_amount == pytest.approx(overdue, abs=0.05)


def test_the_gold_rule_counts_no_month_without_payments_at_any_data_time(dataset):
    """gold_collection_efficiency counts the months due before the snapshot day; none of them may be a 0 % month."""
    for at in DATA_TIMES:
        result = dataset.collection(at)
        newest_due = at.day > 15  # the month before the data month is due on the 15th of the data month
        assert len(result["periods"]) == (6 if newest_due else 5), at
        assert abs(result["collectionEfficiency"] - SUMMARY_EFFICIENCY) < 0.02, at
        # partial payers pay up to 20 days after the due date, so the newest due month may still be filling up
        assert all(0.70 <= p["collectionEfficiency"] <= 0.85 for p in result["periods"].values()), (at, result["periods"])


# ② the same month has the same bill whatever the data time
def test_the_same_month_has_the_same_amount_and_payment_for_any_data_time(dataset):
    months = ["2026-05", "2026-06", "2026-07", "2026-08", "2026-09", "2026-10", "2026-11", "2026-12"]
    final = {(b["customerId"], b["billingPeriod"]): b for b in dataset.bills_of(months, date(2027, 12, 1))}
    assert all(b["paidOn"] is not None or b["paidAmount"] == 0 for b in final.values())  # every payment made by then
    seen = 0
    for at in DATA_TIMES:
        for c in dataset.customers_at(at):
            for b in c.billing_history:
                f = final[(c.customer_id, b["billingPeriod"])]
                assert (b["billedKWh"], b["billedAmount"], b["dueDate"]) == (f["billedKWh"], f["billedAmount"], f["dueDate"])
                paid_by_then = f["paidOn"] is not None and f["paidOn"] < at.date().isoformat()
                assert b["paidAmount"] == (f["paidAmount"] if paid_by_then else 0.0), (at, c.customer_id, b)
                seen += 1
    assert seen == 825 * 6 * len(DATA_TIMES)


def test_two_snapshots_agree_on_the_months_they_share(dataset):
    november = {(c.customer_id, b["billingPeriod"]): b for c in dataset.customers_at(DATA_TIMES[1]) for b in c.billing_history}
    december = {(c.customer_id, b["billingPeriod"]): b for c in dataset.customers_at(DECEMBER) for b in c.billing_history}
    shared = november.keys() & december.keys()
    assert {p for _, p in shared} == {"2026-06", "2026-07", "2026-08", "2026-09", "2026-10"}
    assert all(november[k]["billedAmount"] == december[k]["billedAmount"] for k in shared)
    # months already paid in November keep the same payment in December
    assert all(december[k]["paidAmount"] == november[k]["paidAmount"] for k in shared if november[k]["paidAmount"] > 0)


# ③ the default (the window end) is the data of version 0.2.0
def test_the_default_data_time_is_the_window_end(default_config):
    first, second = generate(replace(default_config, days=1)), generate(replace(default_config, days=1))
    rows = first.billing()
    assert rows == second.billing(default_config.end) == generate(replace(default_config, days=1)).billing(date(2026, 11, 2))
    assert sorted({b["billingPeriod"] for b in rows}) == ["2026-05", "2026-06", "2026-07", "2026-08", "2026-09", "2026-10"]
    due = _due(rows, default_config.end.date())
    assert round(_efficiency(due), 4) == SUMMARY_EFFICIENCY  # the summary of T-13 (summary.json, 3g before T-97)
    assert round(first.collection()["collectionEfficiency"], 4) == SUMMARY_EFFICIENCY
    by_customer = {c.customer_id: c for c in first.topology.customers}
    for c in second.customers_at(default_config.end):
        assert (c.arrears_amount, c.billing_history) == (by_customer[c.customer_id].arrears_amount,
                                                         by_customer[c.customer_id].billing_history)


def test_customers_at_leaves_the_generator_customers_unchanged(dataset):
    before = [(c.arrears_amount, c.billing_history) for c in dataset.topology.customers]
    dataset.customers_at(DECEMBER)
    assert [(c.arrears_amount, c.billing_history) for c in dataset.topology.customers] == before


# the command line used by infra/scripts/postdeploy/3g-demo-data.ps1 -Verify
def test_the_collection_command_prints_the_value_of_the_data_time(capsys, dataset):
    assert main(["collection", "--as-of", "2026-12-02T10:00:00Z"]) == 0
    printed = json.loads(capsys.readouterr().out)
    assert printed["window"] == ["2026-06", "2026-07", "2026-08", "2026-09", "2026-10", "2026-11"]
    assert printed["windowBills"] == 825 * 6 and printed["dueBefore"] == "2026-12-02"
    assert printed["windowDue"] == ["2026-06", "2026-07", "2026-08", "2026-09", "2026-10"]
    assert printed["collectionEfficiency"] == pytest.approx(dataset.collection(DECEMBER)["collectionEfficiency"], abs=1e-12)
    # Silver keeps a month that has left the window (2026-05); --periods covers the months Gold counts
    assert main(["collection", "--as-of", "2026-12-02T10:00:00Z", "--due-before", "2026-12-02",
                 "--periods", "2026-05,2026-06,2026-07,2026-08,2026-09,2026-10,2026-11"]) == 0
    printed = json.loads(capsys.readouterr().out)
    assert list(printed["periods"]) == ["2026-05", "2026-06", "2026-07", "2026-08", "2026-09", "2026-10"]
    assert printed["periods"]["2026-05"]["bills"] == 825

"""Unit tests of the common rules (spec 5.5.1 R-01 to R-05; 02 FR-11, D-09, D-10, D-16)."""

import json
from datetime import datetime, timedelta, timezone

from conftest import CONSENT, cus

from ama17_agentrun.rules import PrepaidState, blocked_time, consent_problem, load_policy, prepaid_decision

TUESDAY_NOON_IST = datetime(2026, 11, 3, 6, 30, tzinfo=timezone.utc)


def state(**changes) -> PrepaidState:
    values = {"customer_id": cus(9), "meter_id": "MTR-0009", "vulnerable": False, "consent": CONSENT,
              "time_zone": "Asia/Kolkata", "balance": -5.0, "days_left": 0.0}
    return PrepaidState(**(values | changes))


def test_night_in_india_is_judged_in_local_time(policy):
    night_ist = datetime(2026, 11, 3, 14, 0, tzinfo=timezone.utc)  # 19:30 IST, 14:00 UTC
    assert "night" in blocked_time(night_ist, "Asia/Kolkata", policy)
    assert blocked_time(night_ist, "UTC", policy) is None  # the same instant is daytime in UTC
    early = datetime(2026, 11, 3, 2, 0, tzinfo=timezone.utc)  # 07:30 IST
    assert "night" in blocked_time(early, "Asia/Kolkata", policy)
    assert blocked_time(TUESDAY_NOON_IST, "Asia/Kolkata", policy) is None
    decision = prepaid_decision(state(), night_ist, policy)
    assert decision.allowed == set() and "night" in decision.excluded["DISCONNECT_NOTICE"]


def test_day_before_the_weekend_and_holidays(policy, tmp_path):
    friday = datetime(2026, 11, 6, 6, 30, tzinfo=timezone.utc)
    assert "day before saturday" in blocked_time(friday, "Asia/Kolkata", policy)
    raw = json.loads((load_policy.__globals__["CONFIG_DIR"] / "rules.json").read_text(encoding="utf-8"))
    raw["countries"]["IN"] = {"holidays": ["2026-11-04"]}
    (tmp_path / "rules.json").write_text(json.dumps(raw), encoding="utf-8")
    india = load_policy("IN", tmp_path / "rules.json")
    assert "holiday" in blocked_time(TUESDAY_NOON_IST, "Asia/Kolkata", india)
    assert load_policy(None, tmp_path / "rules.json").holidays == frozenset()  # the demo uses the global defaults


def test_consent_withdrawn_or_expired(policy):
    withdrawn = [dict(CONSENT[0], withdrawnOn="2026-11-01"), CONSENT[1]]
    assert "withdrawn" in consent_problem(withdrawn, TUESDAY_NOON_IST.date(), policy.required_consents)
    expired = [dict(CONSENT[0], expiresOn="2026-10-31"), CONSENT[1]]
    assert "expired" in consent_problem(expired, TUESDAY_NOON_IST.date(), policy.required_consents)
    assert "no NOTIFICATION_CHANNEL" in consent_problem(CONSENT[:1], TUESDAY_NOON_IST.date(), policy.required_consents)
    decision = prepaid_decision(state(consent=withdrawn, days_left=1.0), TUESDAY_NOON_IST, policy)
    assert decision.allowed == set() and set(decision.excluded) == {"LOW_CREDIT_NOTICE", "DISCONNECT_NOTICE", "DISCONNECT", "RECONNECT"}


def test_disconnect_needs_seven_days_of_data_time_after_the_notice(policy):
    six_days = prepaid_decision(state(notice_at=TUESDAY_NOON_IST - timedelta(days=6, hours=23)), TUESDAY_NOON_IST, policy)
    assert "DISCONNECT" not in six_days.allowed and "R-01" in six_days.excluded["DISCONNECT"]
    seven_days = prepaid_decision(state(notice_at=TUESDAY_NOON_IST - timedelta(days=7)), TUESDAY_NOON_IST, policy)
    assert seven_days.allowed == {"DISCONNECT"}
    first = prepaid_decision(state(), TUESDAY_NOON_IST, policy)
    assert "DISCONNECT_NOTICE" in first.allowed and "no disconnect notice" in first.excluded["DISCONNECT"]


def test_protected_customer_gets_notices_only(policy):
    decision = prepaid_decision(state(vulnerable=True, notice_at=TUESDAY_NOON_IST - timedelta(days=10)), TUESDAY_NOON_IST, policy)
    assert decision.allowed == {"LOW_CREDIT_NOTICE"} and decision.excluded["DISCONNECT"] == "R-03: protected customer"


def test_low_credit_and_reconnect(policy):
    assert prepaid_decision(state(balance=30.0, days_left=2.5), TUESDAY_NOON_IST, policy).allowed == {"LOW_CREDIT_NOTICE"}
    assert prepaid_decision(state(balance=30.0, days_left=3.5), TUESDAY_NOON_IST, policy).allowed == set()
    assert prepaid_decision(state(balance=80.0, days_left=9.0, disconnected=True), TUESDAY_NOON_IST, policy).allowed == {"RECONNECT"}
    open_notice = prepaid_decision(state(balance=30.0, days_left=1.0, open_types=frozenset({"LOW_CREDIT_NOTICE"})),
                                   TUESDAY_NOON_IST, policy)
    assert open_notice.allowed == set() and open_notice.excluded["LOW_CREDIT_NOTICE"] == "open proposal of the same type"


def test_weekend_days_and_holidays_themselves_are_blocked(policy):
    sunday = datetime(2026, 11, 8, 6, 30, tzinfo=timezone.utc)  # 12:00 IST on a Sunday
    assert "on sunday" in blocked_time(sunday, "Asia/Kolkata", policy)
    assert prepaid_decision(state(), sunday, policy).allowed == set()
    monday = datetime(2026, 11, 9, 6, 30, tzinfo=timezone.utc)
    assert blocked_time(monday, "Asia/Kolkata", policy) is None


def test_consent_dates_as_silver_timestamps(policy):
    stamped = [{k: (f"{v}T00:00:00.0000000Z" if k.endswith("On") and v else v) for k, v in c.items()} for c in CONSENT]
    assert consent_problem(stamped, TUESDAY_NOON_IST.date(), policy.required_consents) is None
    stamped[0]["withdrawnOn"] = "2026-11-01T00:00:00.0000000Z"
    assert "withdrawn" in consent_problem(stamped, TUESDAY_NOON_IST.date(), policy.required_consents)

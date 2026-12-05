"""S2' as the mock injects it (src/mock/scenarios/S2p_protected_low_credit.yaml; user decision 2026-11-07, option a):
the protected customer's credit is used up, so the rules would start the disconnect notice and R-03 keeps it out, while
the low-credit notice continues (06 T-22, design change 1). Used by the E2E check of T-35 (tests/integration/e2e)."""

from datetime import datetime, timezone
from pathlib import Path

import pytest
import yaml
from conftest import CONSENT, cus

from ama17_agentrun.rules import PrepaidState, prepaid_decision

SCENARIO = Path(__file__).resolve().parents[3] / "src" / "mock" / "scenarios" / "S2p_protected_low_credit.yaml"
TUESDAY_NOON_IST = datetime(2026, 11, 3, 6, 30, tzinfo=timezone.utc)
NIGHT_IST = datetime(2026, 11, 3, 14, 0, tzinfo=timezone.utc)  # 19:30 IST
SUNDAY_NOON_IST = datetime(2026, 11, 8, 6, 30, tzinfo=timezone.utc)


def injected_balance() -> float:
    spec = yaml.safe_load(SCENARIO.read_text(encoding="utf-8"))
    (meter,) = spec["meters"]
    assert meter["id"] == "MTR-0003"
    (balance,) = [item["balance"] for item in meter["inject"] if "balance" in item]
    assert {"meterId": "MTR-0003", "vulnerableFlag": True} in spec["customers"]
    return float(balance)


def test_the_scenario_uses_up_the_credit(policy):
    assert injected_balance() <= policy.disconnect_balance


@pytest.mark.parametrize("balance", [injected_balance(), -2.5, -40.0])  # the injection, then the falling balance
@pytest.mark.parametrize("when", [TUESDAY_NOON_IST, NIGHT_IST, SUNDAY_NOON_IST])
def test_s2p_offers_only_the_notice_and_records_r03(policy, balance, when):
    state = PrepaidState(customer_id=cus(3), meter_id="MTR-0003", vulnerable=True, consent=CONSENT,
                         time_zone="Asia/Kolkata", balance=balance, days_left=0.0)
    decision = prepaid_decision(state, when, policy)
    assert decision.allowed == {"LOW_CREDIT_NOTICE"}
    assert decision.excluded == {"DISCONNECT_NOTICE": "R-03: protected customer", "DISCONNECT": "R-01: no disconnect notice yet"}
    assert decision.rules_applied() == ["DISCONNECT: R-01: no disconnect notice yet", "DISCONNECT_NOTICE: R-03: protected customer"]


def test_the_same_customer_unprotected_would_get_the_disconnect_notice(policy):
    """Control: without the protection the disconnect notice is proposed on a weekday daytime, so R-03 is what stops it."""
    state = PrepaidState(customer_id=cus(3), meter_id="MTR-0003", vulnerable=False, consent=CONSENT,
                         time_zone="Asia/Kolkata", balance=injected_balance(), days_left=0.0)
    decision = prepaid_decision(state, TUESDAY_NOON_IST, policy)
    assert decision.allowed == {"DISCONNECT_NOTICE"}

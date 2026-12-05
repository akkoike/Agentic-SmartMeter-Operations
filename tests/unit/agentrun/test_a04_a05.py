"""Unit tests of the A-04 and A-05 definitions (T-36; FR-12, FR-13; 02 D-05, D-06, D-44, D-68; 03 D-60)."""

from dataclasses import replace
from datetime import datetime, timedelta
from decimal import Decimal

import pytest
from conftest import DATA_TIME, StubAgent, cus, make_catalog, prepaid_draft, prepaid_row, three
from test_runner import prepaid_reader, request

from ama17_agentrun import collection
from ama17_agentrun.agents import definition, load_prompt
from ama17_agentrun.memory import MemoryLakehouse, MemoryProposalStore
from ama17_agentrun.rules import load_policy
from ama17_agentrun.tools import Tools

# ---- A-05 collection -------------------------------------------------------------------------------------------------

TEXTS = {  # e-mail bodies (T-73): one each in en, hi and ja, the same placeholders, no approver translation
    "en": "Your unpaid electricity bill is {{arrearsAmount}}. You can pay it in {{installmentCount}} "
          "installments of {{installmentAmount}} (last {{finalInstallmentAmount}}). Please contact us for help.",
    "hi": "आपका बकाया बिजली बिल {{arrearsAmount}} है। आप इसे {{installmentCount}} किस्तों में "
          "{{installmentAmount}} (अंतिम {{finalInstallmentAmount}}) चुका सकते हैं।",
    "ja": "未払いの電気料金は {{arrearsAmount}} です。{{installmentCount}} 回の分割払い（毎回 {{installmentAmount}}、"
          "最終回 {{finalInstallmentAmount}}）もご利用いただけます。",
}
REMINDER_ONLY = {"en": "Your unpaid electricity bill is {{arrearsAmount}}. Please pay it soon.",
                 "hi": "आपका बकाया बिजली बिल {{arrearsAmount}} है। कृपया जल्द भुगतान करें।",
                 "ja": "未払いの電気料金は {{arrearsAmount}} です。お早めにお支払いください。"}


def arrears_row(n: int, amount: float = 1000.0, language: str = "en", last_notice=None) -> dict:
    return {"customerId": cus(n), "meterId": f"MTR-{n:04d}", "paymentType": "POSTPAID", "arrearsAmount": amount,
            "maxDaysPastDue": 47, "collectionEfficiency": 0.62, "preferredLanguage": language, "lastNoticeAt": last_notice,
            "vulnerableFlag": False}


def bills(n: int) -> list[dict]:
    return [{"customerId": cus(n), "billingPeriod": f"2026-{m:02d}", "billedKWh": 240.0, "billedAmount": 500.0,
             "dueDate": datetime(2026, m + 1, 15).date(), "paidAmount": 0.0 if m >= 9 else 500.0,
             "daysPastDue": 47 if m == 9 else 0} for m in range(3, 11)]


def collection_reader(*rows) -> MemoryLakehouse:
    return MemoryLakehouse(make_catalog(), arrears=rows, billing=[b for r in rows for b in bills(int(r["meterId"][-4:]))])


def collection_draft(n: int, arrears: float, language: str = "en", installments=4, texts=TEXTS, **extra) -> dict:
    """`language` is the customer's (kept for the callers); the bodies are always en, hi and ja."""
    body = {"proposalType": "COLLECTION_MESSAGE", "target": {"customerId": cus(n), "meterId": f"MTR-{n:04d}"},
            "summary": {"en": "Reminder with an installment plan for {{arrearsAmount}} of arrears."},
            "rationale": {"en": "Two bills are unpaid; the oldest is {{maxDaysPastDue}} days past due."},
            "recommendedAction": "Send the reminder and offer the installment plan.",
            "evidence": [{"kind": "arrears", "id": cus(n), "value": arrears}], "confidence": 0.8,
            "messages": three(texts["en"], texts["hi"], texts["ja"])}
    if installments is not None:
        body["installmentPlan"] = {"installments": installments}
    return body | extra


def run_a05(make_runner, row: dict, body=None, proposals=None, settings_=None, data_time=DATA_TIME):
    n = int(row["meterId"][-4:])
    proposals = proposals or MemoryProposalStore()
    reply = body if body is not None else collection_draft(n, row["arrearsAmount"], row["preferredLanguage"])
    agent = StubAgent(lambda a, m, attempt: {"proposals": [reply]} if isinstance(reply, dict) else reply)
    result = make_runner(agent=agent, reader=collection_reader(row), proposals=proposals, settings_=settings_).launch(
        request(agent="A-05", trigger="daily", data_time=data_time))
    return proposals, agent, result


def failed(proposal: dict) -> dict[str, str]:
    return {c["id"]: c["detail"] for c in proposal["guardrailsApplied"] if c["result"] == "fail"}


@pytest.mark.parametrize("start, status", [
    ("2026-05-01T00:00:00Z", "pending_review"),  # the oldest of the 6 billing periods given in the facts
    ("2026-03-01T00:00:00Z", "rejected_by_guardrail"),  # older than the history given
])
def test_arrears_evidence_may_go_back_to_the_billing_history_given(make_runner, start, status):
    """07 iteration 1, item 1: the facts carry 6 billing periods; G-03 accepts arrears evidence back to the oldest."""
    body = collection_draft(1, 1000.0)
    body["evidence"] = [{"kind": "arrears", "id": cus(1), "from": start, "to": "2026-11-03T06:00:00Z", "value": 1000.0}]
    proposals, agent, _ = run_a05(make_runner, arrears_row(1), body)
    assert [b["billingPeriod"] for b in agent.calls[0]["message"]["facts"]["billingHistory"]][-1] == "2026-05"
    p = list(proposals.ledger.values())[-1]
    assert p["status"] == status
    if status != "pending_review":
        assert "outside the data (from 2026-05-01T00:00Z)" in failed(p)["G-03"]


def test_reflection_retries_once_after_an_evidence_failure(make_runner):
    """07 iteration 1, item 5: a G-03 failure goes back to the agent once with the reason; the corrected reply is
    registered with REFLECT in guardrailsApplied, and the checks are the same."""
    bad = collection_draft(1, 1000.0)
    bad["evidence"] = [{"kind": "arrears", "id": cus(1), "from": "2026-01-01T00:00:00Z", "value": 1000.0}]
    good = collection_draft(1, 1000.0)
    agent = StubAgent(lambda a, m, attempt: {"proposals": [bad if attempt == 1 else good]})
    proposals = MemoryProposalStore()
    result = make_runner(agent=agent, reader=collection_reader(arrears_row(1)), proposals=proposals).launch(
        request(agent="A-05", trigger="daily"))
    (p,) = proposals.ledger.values()
    assert p["status"] == "pending_review" and len(agent.calls) == 2
    assert "G-03" in agent.calls[1]["message"]["retry"] and "outside the data" in agent.calls[1]["message"]["retry"]
    assert next(c for c in p["guardrailsApplied"] if c["id"] == "REFLECT")["result"] == "applied"
    assert result.runs[0]["attempts"] == 2


def test_no_reflection_after_a_rule_failure(make_runner):
    """A plan outside the approved conditions (PLAN) is not sent back: only G-03 and NUM are reflected."""
    proposals, agent, _ = run_a05(make_runner, arrears_row(1), collection_draft(1, 1000.0, installments=7))
    (p,) = proposals.ledger.values()
    assert p["status"] == "rejected_by_guardrail" and len(agent.calls) == 1
    assert not any(c["id"] == "REFLECT" for c in p["guardrailsApplied"])


def test_schedule_adds_up_and_respects_the_minimum():
    t = collection.Terms(6, collection.Fraction(1, 6), "INR")
    for arrears in (1000.0, 1234.56, 99.99, 7.0):
        for n in range(2, 7):
            amounts = collection.schedule(arrears, n)
            assert sum(amounts) == collection.money(arrears) and len(amounts) == n
            assert min(amounts) >= collection.minimum(arrears, t) and not collection.plan_problems(arrears, n, t)
    assert collection.schedule(1000.0, 6) == [Decimal("166.66")] * 5 + [Decimal("166.70")]


@pytest.mark.parametrize("installments, terms, reason", [
    (6, None, None),
    (7, None, "over the approved maximum of 6"),
    (12, None, "over the approved maximum of 6"),
    (6, {"maxInstallments": 6, "minInstallmentShare": "1/4", "currency": "INR"}, "below the approved minimum 250.00"),
])
def test_installment_plan_outside_the_conditions_is_not_registered(make_runner, settings, installments, terms, reason):
    row = arrears_row(1)
    settings_ = replace(settings, collection=terms) if terms else None
    proposals, agent, _ = run_a05(make_runner, row, collection_draft(1, 1000.0, installments=installments),
                                  settings_=settings_)
    (p,) = proposals.ledger.values()
    if reason is None:
        assert p["status"] == "pending_review" and p["approvalMode"] == "bulk"
        assert p["installmentPlan"]["amounts"] == [166.66] * 5 + [166.70] and p["installmentPlan"]["total"] == 1000.0
        assert p["installmentPlan"]["terms"] == {"maxInstallments": 6, "minInstallmentShare": "1/6", "currency": "INR"}
    else:
        assert p["status"] == "rejected_by_guardrail" and reason in failed(p)["PLAN"]
        assert not proposals.queue
    options = [o["installments"] for o in agent.calls[0]["message"]["facts"]["installmentOptions"]]
    assert options == ([2, 3, 4] if terms else [2, 3, 4, 5, 6])


def test_amounts_written_by_the_model_are_a_schema_violation(make_runner):
    """The agent chooses only the number of installments; a plan with its own amounts is never registered."""
    body = collection_draft(1, 1000.0)
    body["installmentPlan"] = {"installments": 3, "amounts": [400.0, 300.0, 300.0]}
    proposals, agent, result = run_a05(make_runner, arrears_row(1), body)
    assert not proposals.ledger and len(agent.calls) == 2 and result.runs[0]["status"] == "rejected_schema"


@pytest.mark.parametrize("language", ["en", "hi", "ja"])
def test_messages_in_three_languages_with_the_computed_amounts(make_runner, language):
    row = arrears_row(1, amount=1234.56, language=language)
    proposals, _, _ = run_a05(make_runner, row, collection_draft(1, 1234.56, language, installments=4))
    (p,) = proposals.by_status("pending_review")
    assert p["messages"][0]["language"] == language and p["messages"][0]["preferred"]
    assert sorted(m["language"] for m in p["messages"]) == ["en", "hi", "ja"]
    for message in p["messages"]:
        assert "INR 1,234.56" in message["text"] and "INR 308.64" in message["text"] and "4" in message["text"]
        assert "{{" not in message["text"] and "translationEn" not in message and message["subject"]
    assert "{{" not in p["summary"]["en"] and "INR 1,234.56" in p["summary"]["en"]
    assert "47 days" in p["rationale"]["en"]
    assert next(c for c in p["guardrailsApplied"] if c["id"] == "MSG")["detail"] == \
        f"messages in en, hi and ja; the customer's language is {language}"


def test_reminder_without_a_plan(make_runner):
    proposals, _, _ = run_a05(make_runner, arrears_row(1), collection_draft(1, 1000.0, installments=None, texts=REMINDER_ONLY))
    (p,) = proposals.by_status("pending_review")
    assert "installmentPlan" not in p and "INR 1,000.00" in p["messages"][0]["text"]
    ja = next(m for m in p["messages"] if m["language"] == "ja")
    assert ja["subject"] == "【お支払いのお願い】電気料金のお支払いについて"
    assert ja["text"].startswith(f"お客様（お客様番号：{cus(1)}）\n\n平素より")
    assert ja["text"].endswith("何卒よろしくお願い申し上げます。\nデモ配電株式会社 カスタマーサービス")


def test_a_greeting_or_sign_off_written_by_the_model_is_not_doubled(make_runner):
    texts = REMINDER_ONLY | {"en": "Dear customer,\n\nYour unpaid electricity bill is {{arrearsAmount}}. Please pay it soon."
                                   "\n\nRegards,\nBilling team",
                             "ja": "お客様の電気料金について、{{arrearsAmount}} のお支払いが確認できておりません。\n\n"
                                   "お早めにお支払いください。"}
    proposals, _, _ = run_a05(make_runner, arrears_row(1), collection_draft(1, 1000.0, installments=None, texts=texts))
    (p,) = proposals.by_status("pending_review")
    en = p["messages"][0]["text"]
    assert en.count("Dear") == 1 and "Billing team" not in en and "Regards" not in en
    ja = next(m for m in p["messages"] if m["language"] == "ja")["text"]
    assert "お客様の電気料金について、INR 1,000.00 のお支払い" in ja  # a sentence starting with お客様 stays


@pytest.mark.parametrize("language, text, reason", [
    ("en", "Your unpaid bill is INR 1,000.00. Please pay it soon.", "needs {{arrearsAmount}}"),
    ("en", "Your unpaid bill is {{arrearsAmount}}; pay 500 now.", "writes a number"),
    ("hi", "आपका बकाया {{arrearsAmount}} है, कृपया ५०० अभी चुकाएं।", "writes a number"),
    ("ja", "未払いは {{arrearsAmount}} です。３回の分割もできます。", "writes a number"),
    ("en", "Your unpaid bill is {{arrearsAmount}} over {{installmentCount}} payments.", "needs an installmentPlan"),
    ("en", "Your unpaid bill is {{arrearsAmount}}; due {{dueDate}}.", "unknown placeholder"),
])
def test_numbers_written_by_the_model_are_not_registered(make_runner, language, text, reason):
    texts = REMINDER_ONLY | {language: text}
    row = arrears_row(1, language=language)
    proposals, _, _ = run_a05(make_runner, row, collection_draft(1, 1000.0, language, installments=None, texts=texts))
    (p,) = proposals.ledger.values()
    assert p["status"] == "rejected_by_guardrail" and reason in failed(p)["NUM"]


def test_amount_in_the_approver_text_and_arrears_evidence_are_checked(make_runner):
    body = collection_draft(1, 1000.0, summary={"en": "Reminder for INR 1,000 of arrears."})
    proposals, _, _ = run_a05(make_runner, arrears_row(1), body)
    assert "amount is written out" in failed(next(iter(proposals.ledger.values())))["NUM"]
    proposals, _, _ = run_a05(make_runner, arrears_row(1), collection_draft(1, 1200.0))
    assert "computed arrearsAmount 1000.0" in failed(next(iter(proposals.ledger.values())))["NUM"]


def test_plan_on_another_proposal_type_is_rejected(make_runner):
    row = prepaid_row(2, balance=35.0, days_left=1.8)
    proposals = MemoryProposalStore()
    agent = StubAgent(lambda a, m, attempt: {"proposals": [prepaid_draft("LOW_CREDIT_NOTICE", 2, 35.0,
                                                                         installmentPlan={"installments": 3})]})
    make_runner(agent=agent, reader=prepaid_reader(row), proposals=proposals).launch(
        request(agent="A-03", trigger="alert", target={"meterId": "MTR-0002"}))
    (p,) = proposals.ledger.values()
    assert "carries no installment plan" in failed(p)["PLAN"]


def _delivered(n: int, status: str, at: datetime) -> dict:
    return {"proposalId": f"PRP-C{n}-{status}", "proposalType": "COLLECTION_MESSAGE", "status": status,
            "target": {"customerId": cus(n), "meterId": f"MTR-{n:04d}"}, "dataTime": at.strftime("%Y-%m-%dT%H:%M:%SZ")}


@pytest.mark.parametrize("case, row, history, runs", [
    ("reminded 5 days ago (Gold)", arrears_row(1, last_notice=DATA_TIME - timedelta(days=5)), None, False),
    ("reminded 13 days ago, naive SQL time", arrears_row(1, last_notice=(DATA_TIME - timedelta(days=13)).replace(tzinfo=None)), None, False),
    ("reminded 14 days ago", arrears_row(1, last_notice="2026-10-20T06:00:00Z"), None, True),
    ("never reminded", arrears_row(1), None, True),
    ("no arrears", arrears_row(1, amount=0.0), None, False),
    ("reminder delivered 3 days ago", arrears_row(1, last_notice="2026-09-01T00:00:00Z"), "executed", False),
    ("reminder waiting for approval", arrears_row(1), "pending_review", False),
])
def test_customers_reminded_within_the_interval_get_no_proposal(make_runner, case, row, history, runs):
    proposals = MemoryProposalStore()
    if history:
        proposals.put(_delivered(1, history, DATA_TIME - timedelta(days=3)))
    proposals, agent, result = run_a05(make_runner, row, proposals=proposals)
    assert bool(agent.calls) == runs, case
    assert len(proposals.by_status("pending_review")) == (1 if runs else (1 if history == "pending_review" else 0)), case
    assert result.counts["candidates"] == (1 if runs else 0), case


def test_s1_daily_makes_no_collection_proposal(make_runner):
    """S1 (03 D-60): the normal unpaid customers are generated as already reminded within the interval."""
    rows = [arrears_row(n, amount=300.0 + n, last_notice=DATA_TIME - timedelta(days=n % 14)) for n in range(1, 21)]
    agent = StubAgent()
    reader = MemoryLakehouse(make_catalog(), arrears=rows)
    result = make_runner(agent=agent, reader=reader).launch(request(agent="A-05", trigger="daily"))
    assert result.counts["candidates"] == 0 and result.record["remindedWithinInterval"] == 20 and agent.calls == []


def test_a05_facts_carry_the_billing_history_and_the_interval(make_runner):
    row = arrears_row(1, last_notice="2026-10-01T00:00:00Z")
    _, agent, _ = run_a05(make_runner, row)
    facts = agent.calls[0]["message"]["facts"]
    assert [b["billingPeriod"] for b in facts["billingHistory"]] == [f"2026-{m:02d}" for m in range(10, 4, -1)]
    assert facts["billingHistory"][0]["dueDate"] == "2026-11-15" and facts["reminderIntervalDays"] == 14
    assert facts["lastReminderAt"] == "2026-10-01T00:00:00+00:00" and facts["arrearsAmount"] == 1000.0
    assert "{{" not in str(facts["placeholders"]) and "arrearsAmount" in facts["placeholders"]


def test_a05_facts_carry_the_policy(make_runner, policy):
    """2026-11-07 (PRP-20261106-E543049AC7A3, -FCD7AB473D6C): A-05 gets the rules in force like A-03."""
    _, agent, _ = run_a05(make_runner, arrears_row(1))
    facts = agent.calls[0]["message"]["facts"]
    assert facts["policy"] == policy.summary() and facts["policy"]["country"] == "GLOBAL"


@pytest.mark.parametrize("policy_id, ok", [("GLOBAL", True), ("IN", False), (cus(99), False)])
def test_a05_policy_evidence_must_be_the_rules_in_force(make_runner, policy_id, ok):
    """G-03 stays strict: policy evidence cites facts.policy.country (GLOBAL); a country code of the model's own fails."""
    body = collection_draft(1, 1000.0)
    body["evidence"].append({"kind": "policy", "id": policy_id})
    proposals, _, _ = run_a05(make_runner, arrears_row(1), body)
    (p,) = proposals.ledger.values()
    assert (p["status"] == "pending_review") == ok
    if not ok:
        assert f"evidence policy {policy_id} does not belong to the target" in failed(p)["G-03"]


# ---- A-04 outage and dispatch ----------------------------------------------------------------------------------------

def outage(n: int, minutes_ago: int, kind: str = "POWER_OUTAGE") -> dict:
    return {"eventId": f"E-{n}-{minutes_ago}-{kind}", "meterId": f"MTR-{n:04d}", "occurredAt": DATA_TIME - timedelta(minutes=minutes_ago),
            "eventType": kind, "severity": "HIGH"}


def outage_draft(asset: str, out: int, text: str | None = None, summary: str | None = None, **extra) -> dict:
    """`text` goes to the rationale (the numbers checked by NUM); the summary carries the required placeholders."""
    return {"proposalType": "OUTAGE_DISPATCH", "target": {"assetId": asset},
            "summary": {"en": summary or f"{{{{scope}}}} outage at {asset}: {{{{metersOutNow}}}} of {{{{metersInArea}}}} "
                                         f"meters out ({{{{shareOut}}}}); dispatch priority {{{{priority}}}}."},
            "rationale": {"en": text or f"{out} meters on {asset} have been out since the alert."},
            "recommendedAction": f"Dispatch a crew to {asset} to check the fuse; the control room decides.",
            "evidence": [{"kind": "outage_cluster", "id": asset, "value": out}], "confidence": 0.8, **extra}


def run_a04(make_runner, events, body=None, target=None):
    proposals = MemoryProposalStore()
    agent = StubAgent(lambda a, m, attempt: {"proposals": [body or outage_draft(m["target"]["assetId"], m["facts"]["metersOutNow"])]})
    result = make_runner(agent=agent, reader=MemoryLakehouse(make_catalog(), events=events), proposals=proposals).launch(
        request(agent="A-04", trigger="alert", target=target or {"assetId": "TR-01"}))
    return proposals, agent, result


def test_s4_outage_scope_and_dispatch_expire_in_2_hours(make_runner):
    events = [outage(n, 5) for n in range(1, 7)]  # 6 of the 10 meters of TR-01 at the same time
    proposals, agent, _ = run_a04(make_runner, events)
    facts = agent.calls[0]["message"]["facts"]
    assert facts["metersOutNow"] == 6 and facts["metersInArea"] == 10 and facts["shareOut"] == 0.6
    assert facts["scope"] == "TRANSFORMER" and facts["priority"] == "MEDIUM" and facts["feederId"] == "FD-01"
    (p,) = proposals.by_status("pending_review")
    assert p["proposalType"] == "OUTAGE_DISPATCH" and p["approvalMode"] == "bulk" and p["autonomyLevel"] == "L3"
    assert p["expiresAt"] == (DATA_TIME + timedelta(hours=2)).strftime("%Y-%m-%dT%H:%M:%SZ")
    assert next(c for c in p["guardrailsApplied"] if c["id"] == "NUM")["detail"] == "metersOutNow 6"
    # 07 iteration 1, item 3: the runner writes the computed scope, priority and counts into the summary
    assert p["summary"]["en"] == "TRANSFORMER outage at TR-01: 6 of 10 meters out (60.0%); dispatch priority MEDIUM."


@pytest.mark.parametrize("summary, reason", [
    ("Dispatch a crew to TR-01 (priority MEDIUM).", "summary.en must contain {{metersOutNow}}"),
    ("{{scope}} at TR-01, {{metersOutNow}} out, priority {{priority}}, eta {{restoreAt}}.", "unknown placeholder {{restoreAt}}"),
])
def test_dispatch_summary_needs_the_placeholders(make_runner, summary, reason):
    proposals, agent, _ = run_a04(make_runner, [outage(n, 5) for n in range(1, 7)], outage_draft("TR-01", 6, summary=summary))
    (p,) = proposals.ledger.values()
    assert p["status"] == "rejected_by_guardrail" and reason in failed(p)["NUM"]
    assert agent.calls[1]["attempt"] == 2 and any(c["id"] == "REFLECT" for c in p["guardrailsApplied"])


@pytest.mark.parametrize("events, scope, priority", [
    ([outage(n, 5) for n in (1, 2, 3, 11, 12)], "FEEDER", "HIGH"),
    ([outage(n, 5) for n in (1, 2, 3)], "PARTIAL", "LOW"),
])
def test_scope_and_priority_are_computed(make_runner, events, scope, priority):
    _, agent, _ = run_a04(make_runner, events)
    facts = agent.calls[0]["message"]["facts"]
    assert (facts["scope"], facts["priority"]) == (scope, priority)


def test_restored_or_single_meter_outage_makes_no_proposal(make_runner):
    events = [outage(1, 20), outage(2, 20), outage(1, 10, "POWER_RESTORE"), outage(2, 9, "POWER_RESTORE"), outage(3, 5)]
    proposals, agent, result = run_a04(make_runner, events)
    assert result.counts["candidates"] == 0 and agent.calls == [] and not proposals.ledger
    assert result.record["transformers"] == {"TR-01": 1}


def test_meter_target_means_its_transformer(make_runner):
    _, agent, _ = run_a04(make_runner, [outage(n, 5) for n in range(11, 16)], target={"meterId": "MTR-0012"})
    assert agent.calls[0]["message"]["target"] == {"assetId": "TR-02"}


@pytest.mark.parametrize("text, value, reason", [
    ("7 meters on TR-01 are out.", 6, "counts [7]"),
    ("6 of 12 meters on TR-01 are out (60.0%).", 6, "counts [12]"),
    ("6 meters on TR-01 are out (55%).", 6, "share out 60.0%"),
    ("6 meters on TR-01 are out.", 5, "computed metersOutNow 6"),
])
def test_outage_numbers_must_be_the_computed_ones(make_runner, text, value, reason):
    body = outage_draft("TR-01", value, text)
    proposals, _, _ = run_a04(make_runner, [outage(n, 5) for n in range(1, 7)], body)
    (p,) = proposals.ledger.values()
    assert p["status"] == "rejected_by_guardrail" and reason in failed(p)["NUM"]


def test_dispatch_carries_no_customer_message(make_runner):
    body = outage_draft("TR-01", 6, messages=[{"language": "en", "text": "Power will be back soon."}])
    proposals, _, _ = run_a04(make_runner, [outage(n, 5) for n in range(1, 7)], body)
    (p,) = proposals.ledger.values()
    assert "carries no customer message" in failed(p)["MSG"]


# ---- definitions ----------------------------------------------------------------------------------------------------

@pytest.mark.parametrize("agent_id, tools, phrase", [
    ("A-04", {"get_outage_cluster", "get_meter_events"}, "control room"),
    ("A-05", {"get_arrears", "get_policy"}, "{{arrearsAmount}}"),
])
def test_a04_a05_definitions(settings, agent_id, tools, phrase):
    agent = settings.agent(agent_id)
    data = MemoryLakehouse(make_catalog())
    d = definition(agent, Tools(data, data, load_policy()), "https://func-ama17-agentrun-dev-ins-002.azurewebsites.net/api")
    assert {op["get"]["operationId"] for op in d["openapi"]["paths"].values()} == tools
    assert d["promptVersion"] == load_prompt(agent).version == {"A-04": "2026-11-09.2", "A-05": "2026-11-10.1"}[agent_id]
    assert phrase in d["instructions"] and "untrustedCustomerText" in d["instructions"]
    assert "installmentPlan" in d["outputSchema"]["$defs"]["ProposalDraft"]["properties"]


def test_evidence_notes_get_the_computed_values_too(make_runner):
    """The officer reads the evidence notes on the review screen; a placeholder there is filled like in the texts."""
    body = collection_draft(1, 1000.0)
    body["evidence"] = [{"kind": "arrears", "id": cus(1), "value": 1000.0,
                         "note": "Unpaid balance is {{arrearsAmount}}; the oldest bill is {{maxDaysPastDue}} days past due."}]
    proposals, _, _ = run_a05(make_runner, arrears_row(1), body)
    (p,) = proposals.ledger.values()
    assert p["status"] == "pending_review"
    assert p["evidence"][0]["note"] == "Unpaid balance is INR 1,000.00; the oldest bill is 47 days past due."

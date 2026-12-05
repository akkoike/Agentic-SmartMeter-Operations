"""Unit tests of the A-03 definition (T-25; FR-11; spec 5.5.1 R-01 to R-05; 02 D-09, D-10, D-16, D-44)."""

from datetime import datetime, timedelta, timezone

import pytest
from conftest import BODIES, CONSENT, DATA_TIME, StubAgent, cus, make_catalog, prepaid_draft, prepaid_row, three
from test_runner import prepaid_reader, request

from ama17_agentrun import notices
from ama17_agentrun.agents import definition, load_prompt
from ama17_agentrun.memory import MemoryLakehouse, MemoryProposalStore
from ama17_agentrun.rules import load_policy
from ama17_agentrun.tools import Tools

NIGHT_IST = datetime(2026, 11, 3, 14, 0, tzinfo=timezone.utc)  # 19:30 IST on a Tuesday, 14:00 UTC (daytime in UTC)


def notice(n: int, at: str) -> dict:
    return {"proposalId": f"PRP-N{n}", "proposalType": "DISCONNECT_NOTICE", "status": "executed",
            "target": {"customerId": cus(n), "meterId": f"MTR-{n:04d}"}, "dataTime": at}


def run_a03(make_runner, row: dict, data_time=DATA_TIME, proposals=None, types=("DISCONNECT_NOTICE", "DISCONNECT")):
    """The agent ignores the rules and proposes the disconnecting types anyway; returns (proposals, agent)."""
    n = int(row["meterId"][-4:])
    proposals = proposals or MemoryProposalStore()
    agent = StubAgent(lambda a, m, attempt: {"proposals": [prepaid_draft(t, n, row["balance"]) for t in types]})
    make_runner(agent=agent, reader=prepaid_reader(row), proposals=proposals).launch(
        request(agent="A-03", trigger="alert", target={"meterId": row["meterId"]}, data_time=data_time))
    return proposals, agent


def pending_types(proposals: MemoryProposalStore) -> set[str]:
    return {p["proposalType"] for p in proposals.by_status("pending_review")}


@pytest.mark.parametrize("case, row, data_time, history", [
    ("night in IST", prepaid_row(11, balance=-20.0, days_left=0.0), NIGHT_IST, None),
    ("consent withdrawn", prepaid_row(12, balance=-20.0, days_left=0.0,
                                      consent=[dict(CONSENT[0], withdrawnOn="2026-11-01"), CONSENT[1]]), DATA_TIME, None),
    ("less than 7 days after the notice", prepaid_row(13, balance=-20.0, days_left=0.0), DATA_TIME, "2026-10-29T06:00:00Z"),
    ("protected customer", prepaid_row(14, balance=-20.0, days_left=0.0, vulnerable=True), DATA_TIME, "2026-10-20T06:00:00Z"),
])
def test_no_disconnect_is_registered(make_runner, case, row, data_time, history):
    proposals = MemoryProposalStore()
    if history:
        proposals.put(notice(int(row["meterId"][-4:]), history))
    proposals, agent = run_a03(make_runner, row, data_time, proposals)
    assert not pending_types(proposals) & {"DISCONNECT_NOTICE", "DISCONNECT"}, case
    for p in proposals.by_status("rejected_by_guardrail"):
        failed = {c["id"] for c in p["guardrailsApplied"] if c["result"] == "fail"}
        assert {"TYPE", "G-04"} <= failed, case
    if agent.calls:  # the agent was told what the rules allow
        assert not {"DISCONNECT_NOTICE", "DISCONNECT"} & set(agent.calls[0]["message"]["allowedProposalTypes"]), case


def test_disconnect_after_7_days_on_a_weekday_is_proposed_for_one_by_one_approval(make_runner):
    row = prepaid_row(15, balance=-20.0, days_left=0.0)
    proposals = MemoryProposalStore()
    proposals.put(notice(15, (DATA_TIME - timedelta(days=7)).strftime("%Y-%m-%dT%H:%M:%SZ")))
    proposals, _ = run_a03(make_runner, row, DATA_TIME, proposals, types=("DISCONNECT",))
    (disconnect,) = proposals.by_status("pending_review")
    assert disconnect["proposalType"] == "DISCONNECT" and disconnect["approvalMode"] == "single"


def test_s2_low_credit_notice(make_runner):
    """S2: MTR-0002 runs low on credit; a low-credit e-mail goes to review (bulk allowed), the customer's language first."""
    row = prepaid_row(2, balance=35.0, days_left=1.8) | {"preferredLanguage": "hi"}
    proposals = MemoryProposalStore()
    agent = StubAgent(lambda a, m, attempt: {"proposals": [prepaid_draft("LOW_CREDIT_NOTICE", 2, 35.0, "hi")]})
    make_runner(agent=agent, reader=prepaid_reader(row), proposals=proposals).launch(
        request(agent="A-03", trigger="alert", target={"meterId": "MTR-0002"}))
    assert agent.calls[0]["message"]["allowedProposalTypes"] == ["LOW_CREDIT_NOTICE"]
    (p,) = proposals.by_status("pending_review")
    assert p["approvalMode"] == "bulk" and [m["language"] for m in p["messages"]] == ["hi", "en", "ja"]
    assert [m["preferred"] for m in p["messages"]] == [True, False, False]
    assert all(m["subject"] and "translationEn" not in m for m in p["messages"])

def test_s2p_protected_customer_gets_the_notice_and_the_applied_rule(make_runner):
    """S2': MTR-0003 is protected; only the notice is proposed and the screen shows the rule that kept the disconnection out."""
    row = prepaid_row(3, balance=-5.0, days_left=0.0, vulnerable=True)
    proposals = MemoryProposalStore()
    agent = StubAgent(lambda a, m, attempt: {"proposals": [prepaid_draft("LOW_CREDIT_NOTICE", 3, -5.0)]})
    make_runner(agent=agent, reader=prepaid_reader(row), proposals=proposals).launch(
        request(agent="A-03", trigger="alert", target={"meterId": "MTR-0003"}))
    (p,) = proposals.by_status("pending_review")
    applied = [c["detail"] for c in p["guardrailsApplied"] if c["result"] == "applied"]
    assert "DISCONNECT_NOTICE not proposed: R-03: protected customer" in applied


EN, HI, JA = BODIES["en"], BODIES["hi"], BODIES["ja"]


@pytest.mark.parametrize("case, messages, ok", [
    ("en, hi and ja", three(EN, HI, JA), True),
    ("only the customer's language", [{"language": "ja", "text": JA}], False),
    ("two languages", three(EN, HI, JA)[:2], False),
    ("an approver translation", three(EN, HI, JA)[:2] + [{"language": "ja", "text": JA, "translationEn": EN}], False),
    ("different placeholders", three("Your balance is {{balance}}.", HI, JA), False),
])
def test_messages_are_three_language_bodies(make_runner, case, messages, ok):
    row = prepaid_row(16, balance=20.0, days_left=1.0) | {"preferredLanguage": "ja"}
    proposals = MemoryProposalStore()
    agent = StubAgent(lambda a, m, attempt: {"proposals": [prepaid_draft("LOW_CREDIT_NOTICE", 16, 20.0, messages=messages)]})
    make_runner(agent=agent, reader=prepaid_reader(row), proposals=proposals).launch(
        request(agent="A-03", trigger="alert", target={"meterId": "MTR-0016"}))
    (p,) = proposals.ledger.values()
    assert (p["status"] == "pending_review") == ok, case
    assert ok or next(c for c in p["guardrailsApplied"] if c["id"] == "MSG")["result"] == "fail"


@pytest.mark.parametrize("policy_id, ok", [("GLOBAL", True), ("IN", False), (cus(99), False)])
def test_policy_evidence_must_be_the_rules_in_force(make_runner, policy_id, ok):
    """T-30: the prompt asks to cite the applied rules (kind policy, id facts.policy.country); other IDs stay rejected."""
    row = prepaid_row(18, balance=20.0, days_left=1.0)
    body = prepaid_draft("LOW_CREDIT_NOTICE", 18, 20.0)
    body["evidence"].append({"kind": "policy", "id": policy_id})
    proposals = MemoryProposalStore()
    make_runner(agent=StubAgent(lambda a, m, attempt: {"proposals": [body]}), reader=prepaid_reader(row),
                proposals=proposals).launch(request(agent="A-03", trigger="alert", target={"meterId": "MTR-0018"}))
    (p,) = proposals.ledger.values()
    assert (p["status"] == "pending_review") == ok
    assert ok or "does not belong to the target" in next(c for c in p["guardrailsApplied"] if c["id"] == "G-03")["detail"]


def test_balance_must_be_the_computed_one(make_runner):
    row = prepaid_row(17, balance=20.0, days_left=1.0)
    proposals = MemoryProposalStore()
    agent = StubAgent(lambda a, m, attempt: {"proposals": [prepaid_draft("LOW_CREDIT_NOTICE", 17, 25.0)]})
    make_runner(agent=agent, reader=prepaid_reader(row), proposals=proposals).launch(
        request(agent="A-03", trigger="alert", target={"meterId": "MTR-0017"}))
    (p,) = proposals.ledger.values()
    assert p["status"] == "rejected_by_guardrail"
    assert "computed balance 20.0" in next(c for c in p["guardrailsApplied"] if c["id"] == "NUM")["detail"]


def test_a03_definition(settings):
    agent = settings.agent("A-03")
    data = MemoryLakehouse(make_catalog())
    d = definition(agent, Tools(data, data, load_policy()), "https://func-ama17-agentrun-dev-ins-002.azurewebsites.net/api")
    assert {op["get"]["operationId"] for op in d["openapi"]["paths"].values()} == {"get_prepaid_status", "get_meter_series", "get_policy"}
    assert d["promptVersion"] == load_prompt(agent).version == "2026-11-10.1" and "excludedByRules" in d["instructions"]
    assert "{{balance}}" in d["instructions"] and "{{daysLeft}}" in d["instructions"] and "exactly THREE" in d["instructions"]


# ---- 2026-11-07: placeholders in the customer messages (PRP-20261106-9E6C737C0912 had "₹79.56 ... 1.2816 दिन") ----

PLACEHOLDER_TEXTS = {
    "en": "Your balance is {{balance}} and lasts {{daysLeft}}. Please top up soon.",
    "hi": "आपका बैलेंस {{balance}} है और यह {{daysLeft}} चलेगा। कृपया जल्द रिचार्ज करें।",
    "ja": "残高は {{balance}} で、あと {{daysLeft}} ほどでなくなります。お早めにチャージしてください。",
}


def run_low_credit(make_runner, language: str, texts: dict | None = None, balance=79.56, days_left=1.2816, n: int = 19,
                   **extra):
    """A low-credit e-mail for a customer whose preferred language is `language`; `texts` overrides the bodies."""
    row = prepaid_row(n, balance=balance, days_left=days_left) | {"preferredLanguage": language}
    bodies = PLACEHOLDER_TEXTS | (texts or {})
    body = prepaid_draft("LOW_CREDIT_NOTICE", n, balance, messages=three(bodies["en"], bodies["hi"], bodies["ja"]), **extra)
    proposals = MemoryProposalStore()
    agent = StubAgent(lambda a, m, attempt: {"proposals": [body]})
    make_runner(agent=agent, reader=prepaid_reader(row), proposals=proposals).launch(
        request(agent="A-03", trigger="alert", target={"meterId": row["meterId"]}))
    (p,) = proposals.ledger.values()
    return p, agent


@pytest.mark.parametrize("language", ["en", "hi", "ja"])
def test_low_credit_email_in_three_languages_with_the_computed_values(make_runner, language):
    p, agent = run_low_credit(make_runner, language)
    assert p["status"] == "pending_review", p["guardrailsApplied"]
    first, *others = p["messages"]
    assert first["language"] == language and first["preferred"] and not any(m["preferred"] for m in others)
    days_text = {"en": "1 day", "hi": "1 दिन", "ja": "1日"}
    for m in p["messages"]:
        assert "INR 79.56" in m["text"] and days_text[m["language"]] in m["text"], m["language"]
        assert "{{" not in m["text"] and "1.2816" not in m["text"] and "1.28" not in m["text"]
        assert "translationEn" not in m and cus(19) in m["text"]
    en = next(m for m in p["messages"] if m["language"] == "en")
    assert en["subject"] == "Your prepaid electricity balance is running low"
    assert en["text"].startswith(f"Dear Customer (Account {cus(19)}),\n\n")
    assert en["text"].endswith("Yours sincerely,\nCustomer Service, Demo Power Distribution Company")
    assert "values inserted by the runner" in next(c for c in p["guardrailsApplied"] if c["id"] == "NUM")["detail"]
    facts = agent.calls[0]["message"]["facts"]
    assert facts["placeholders"] == ["balance", "daysLeft", "noticeDays"]


@pytest.mark.parametrize("value, language, expected", [
    (1.2816, "en", "1 day"), (2.99, "en", "2 days"), (0.4, "en", "less than 1 day"), (0.0, "en", "0 days"),
    (-3.0, "en", "0 days"), (0.4, "hi", "1 दिन से कम"), (5.7, "hi", "5 दिन"), (0.4, "ja", "1日未満"), (7.0, "ja", "7日"),
])
def test_days_are_rounded_down_to_whole_days(value, language, expected):
    assert notices.days(value, language) == expected


def test_less_than_a_day_and_the_notice_period(make_runner):
    texts = {"en": "Your balance is {{balance}} and lasts {{daysLeft}}. Notice period: {{noticeDays}}.",
             "hi": "बैलेंस {{balance}}, {{daysLeft}}। सूचना अवधि {{noticeDays}}।",
             "ja": "残高は {{balance}}、あと {{daysLeft}}。予告期間は {{noticeDays}} です。"}
    p, _ = run_low_credit(make_runner, "en", texts, balance=12.3, days_left=0.4)
    assert p["status"] == "pending_review"
    assert "\n\nYour balance is INR 12.30 and lasts less than 1 day. Notice period: 7 days.\n\n" in p["messages"][0]["text"]


def test_approver_texts_get_the_values_in_english(make_runner):
    p, _ = run_low_credit(make_runner, "hi", summary={"en": "Low credit: {{balance}} left, lasts {{daysLeft}}."})
    assert p["summary"]["en"] == "Low credit: INR 79.56 left, lasts 1 day."


@pytest.mark.parametrize("language, text, reason", [
    ("en", "Your balance is ₹79.56 and lasts {{daysLeft}}. Please top up.", "en message writes a number"),
    ("hi", "आपका बैलेंस {{balance}} है, लगभग 1.2816 दिन, {{daysLeft}}।", "hi message writes a number"),
    ("hi", "आपका बैलेंस {{balance}} है, लगभग १ दिन, {{daysLeft}}।", "hi message writes a number"),
    ("ja", "残高は {{balance}}、あと１日（{{daysLeft}}）です。", "ja message writes a number"),
])
def test_numbers_written_by_the_model_in_a03_messages_are_not_registered(make_runner, language, text, reason):
    p, _ = run_low_credit(make_runner, language, {language: text})
    assert p["status"] == "rejected_by_guardrail"
    assert reason in next(c for c in p["guardrailsApplied"] if c["id"] == "NUM")["detail"]
    assert "G-04" not in {c["id"] for c in p["guardrailsApplied"] if c["result"] == "fail"}


def test_unknown_placeholder_is_not_registered(make_runner):
    texts = {lang: f"{text} {{{{dueDate}}}}" for lang, text in PLACEHOLDER_TEXTS.items()}
    p, _ = run_low_credit(make_runner, "en", texts)
    assert p["status"] == "rejected_by_guardrail"
    assert "unknown placeholder {{dueDate}}" in next(c for c in p["guardrailsApplied"] if c["id"] == "NUM")["detail"]
    assert not {"G-04", "MSG"} & {c["id"] for c in p["guardrailsApplied"] if c["result"] == "fail"}


def test_days_left_placeholder_without_a_computed_value_is_rejected(make_runner):
    row = prepaid_row(20, balance=-20.0, days_left=0.0) | {"daysLeft": None}
    text = "Your balance is {{balance}}, lasting {{daysLeft}}. Supply may stop after {{noticeDays}}."
    body = prepaid_draft("DISCONNECT_NOTICE", 20, -20.0, messages=three(text, f"हिंदी {text}", f"日本語 {text}"))
    proposals = MemoryProposalStore()
    make_runner(agent=StubAgent(lambda a, m, attempt: {"proposals": [body]}), reader=prepaid_reader(row),
                proposals=proposals).launch(request(agent="A-03", trigger="alert", target={"meterId": "MTR-0020"}))
    (p,) = proposals.ledger.values()
    assert p["status"] == "rejected_by_guardrail"
    assert "{{daysLeft}} has no computed value" in next(c for c in p["guardrailsApplied"] if c["id"] == "NUM")["detail"]


def test_disconnect_notice_carries_the_notice_period(make_runner):
    row = prepaid_row(10, balance=-20.0, days_left=0.0)
    body = prepaid_draft("DISCONNECT_NOTICE", 10, -20.0, messages=three(
        "Your balance is {{balance}}. Supply may be disconnected after {{noticeDays}} unless you top up. "
        "Contact customer care for help.",
        "आपका बैलेंस {{balance}} है। रिचार्ज न करने पर {{noticeDays}} के बाद आपूर्ति बंद हो सकती है।",
        "残高は {{balance}} です。チャージがない場合、{{noticeDays}} 後に供給を停止することがあります。"))
    proposals = MemoryProposalStore()
    make_runner(agent=StubAgent(lambda a, m, attempt: {"proposals": [body]}), reader=prepaid_reader(row),
                proposals=proposals).launch(request(agent="A-03", trigger="alert", target={"meterId": "MTR-0010"}))
    (p,) = proposals.by_status("pending_review")
    assert p["proposalType"] == "DISCONNECT_NOTICE"
    en, hi, ja = p["messages"]
    assert en["subject"].startswith("Advance notice") and "INR -20.00" in en["text"] and "after 7 days unless" in en["text"]
    assert "7 दिन के बाद" in hi["text"] and "7日 後に" in ja["text"]
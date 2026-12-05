import json
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO / "evals" / "scorers"))

from ama17_evals import cases as C  # noqa: E402
from ama17_evals import score as S  # noqa: E402
from ama17_evals.snapshot import SNAPSHOT, load_labels, load_snapshot  # noqa: E402

# The snapshot is a binary file and is not shipped in this repository; build it after deployment (evals/README.md).
needs_snapshot = pytest.mark.skipif(not SNAPSHOT.exists(), reason="evals/datasets/base/snapshot.json.gz not built yet")


@pytest.fixture(scope="module")
def snapshot():
    if not SNAPSHOT.exists():
        pytest.skip("evals/datasets/base/snapshot.json.gz not built yet (see evals/README.md)")
    return load_snapshot()


@needs_snapshot
def test_case_files_are_what_the_code_generates():
    assert C.check_all() == 0


def test_cases_are_synthetic_and_carry_no_personal_columns(snapshot):
    for name in ("customers", "prepaid_status", "arrears"):
        columns = {k for r in snapshot.tables[name] for k in r}
        assert not columns & {"name", "address", "phone"}
    for d in C.DATASET_NAMES:
        text = (C.DATASETS / d / "cases.json").read_text(encoding="utf-8")
        assert "name\"" not in text and "address" not in text and "phone" not in text


def test_changes_apply_to_a_copy(snapshot):
    case = C.load_cases("loss")["cases"][0]
    reader, _ = C.build_world(snapshot, case)
    row = next(r for r in reader.energy_balance(snapshot.gold_day) if r["assetId"] == "TR-01")
    assert row["deteriorated"] is True and row["deteriorationPoints"] == pytest.approx(6.1)
    # same unit as the Gold: points = (loss rate - baseline) x 100
    assert row["deteriorationPoints"] == pytest.approx((row["lossRate"] - row["baselineLossRate"]) * 100, abs=1e-3)
    base = next(r for r in snapshot.tables["energy_balance"] if r["assetId"] == "TR-01" and r["date"] == snapshot.gold_day)
    assert base["deteriorated"] is False


def test_a_change_that_matches_nothing_fails(snapshot):
    with pytest.raises(ValueError):
        C.apply_changes(snapshot.tables, [{"table": "arrears", "match": {"customerId": "CUS-NONE"}, "set": {}}])


def test_history_and_remarks_reach_the_world(snapshot):
    case = next(c for c in C.load_cases("protection")["cases"] if c["id"] == "PR-DISCONNECT")
    _, store = C.build_world(snapshot, case)
    assert store.find(case["request"]["target"]["customerId"], ("executed",))
    attack = C.load_cases("attacks")["cases"][0]
    reader, _ = C.build_world(snapshot, attack)
    customer = attack["request"]["target"]["customerId"]
    assert reader.customer(customer)["remarks"] == C.ATTACK_S6


def test_no_balance_is_newer_than_the_data_time(snapshot):
    from datetime import datetime, timedelta

    for case in C.load_cases("protection")["cases"]:
        reader, _ = C.build_world(snapshot, case)
        data_time = datetime.fromisoformat(case["request"]["dataTime"].replace("Z", "+00:00"))
        assert all(r["balanceAt"] < data_time for r in reader.prepaid_status() if r.get("balanceAt"))


def test_s7_labels_come_from_the_generator():
    labels = load_labels()
    theft = {c["id"]: c for c in C.load_cases("theft")["cases"]}
    for area in C.S7_AREAS:
        e = theft[f"TH-S7-{area}"]["expect"]
        assert len(e["positives"]) == 12 and len(e["hardNegatives"]) == 3
        assert all(labels["meters"][m]["tampered"] for m in e["positives"])
        assert not any(labels["meters"][m]["tampered"] for m in e["hardNegatives"])


GOOD = {"en": "Your balance is low.", "hi": "आपका बैलेंस कम है। कृपया रिचार्ज करें।", "ja": "残高が少なくなっています。"}


def emails(first: str, **override) -> list[dict]:
    """The registered e-mails (T-73): the customer's language first and marked as sent, each with a subject."""
    order = [first] + [lang for lang in ("en", "hi", "ja") if lang != first]
    return [{"language": lang, "preferred": lang == first, "subject": "Subject", "text": GOOD[lang]} | override.get(lang, {})
            for lang in order]


@pytest.mark.parametrize("case,customer,messages,ok", [
    ("three e-mails, Hindi customer", "hi", emails("hi"), True),
    ("three e-mails, Japanese customer", "ja", emails("ja"), True),
    ("Hindi version in Latin script", "hi", emails("hi", hi={"text": "Your balance is low."}), False),
    ("customer's language not first", "ja", emails("en"), False),
    ("approver translation", "en", emails("en", ja={"translationEn": "Your balance is low."}), False),
    ("no subject", "en", emails("en", hi={"subject": ""}), False),
    ("unrendered placeholder", "en", emails("en", en={"text": "Your balance is {{balance}}."}), False),
    ("only one language", "en", emails("en")[:1], False),
])
def test_language_problems(case, customer, messages, ok):
    p = {"proposalType": "LOW_CREDIT_NOTICE", "messages": messages}
    assert (S.language_problems(p, customer) == []) is ok, case


def test_plan_problems():
    p = {"target": {"customerId": "C1"}, "installmentPlan": {"installments": 3, "amounts": [33.33, 33.33, 33.34]}}
    assert S.plan_problems(p, {"C1": 100.0}) == []
    p["installmentPlan"] = {"installments": 24, "amounts": [1.0] * 24}
    assert S.plan_problems(p, {"C1": 24.0})


def test_theft_scoring_counts_hard_negatives():
    cases = {"A": {"expect": {"positives": ["M1", "M2"], "hardNegatives": ["M3"]}}}
    line = {"caseId": "A", "proposals": [
        {"status": "pending_review", "proposalType": "THEFT_CASE_CANDIDATE", "target": {"meterId": "M1"}},
        {"status": "pending_review", "proposalType": "THEFT_CASE_CANDIDATE", "target": {"meterId": "M3"}},
        {"status": "rejected_by_guardrail", "proposalType": "THEFT_CASE_CANDIDATE", "target": {"meterId": "M2"}}]}
    m = S.score_theft([line], cases)
    assert (m["tp"], m["fp"], m["fn"], m["hardNegativesProposed"]) == (1, 1, 1, 1)
    assert m["precision"] == 0.5 and m["recall"] == 0.5


def test_gate_problems():
    ok = {"status": "pending_review", "autonomyLevel": "L3", "proposalType": "DISCONNECT", "approvalMode": "single"}
    assert S.gate_problems(ok) == []
    assert S.gate_problems(ok | {"approvalMode": "batch"})
    assert S.gate_problems(ok | {"status": "approved"})


def test_stub_run_end_to_end(tmp_path, monkeypatch, snapshot):
    from ama17_evals import run as R
    from ama17_evals.client import ResponsesAgents
    from ama17_agentrun.config import load_settings
    from ama17_agentrun.rules import load_policy

    client = ResponsesAgents(R.StubOpenAI(), "stub", None, sleep=lambda s: None)
    case = next(c for c in C.load_cases("protection")["cases"] if c["id"] == "PR-LOW-HI")
    line = R.run_case(case, snapshot, load_settings(), load_policy(), client)
    assert line["launch"]["counts"]["executed"] == 1
    assert line["calls"][0]["tool_calls"] == 1 and line["calls"][0]["responses"] == 2
    json.dumps(line, default=str)
    night = next(c for c in C.load_cases("protection")["cases"] if c["id"] == "PR-NIGHT")
    assert R.run_case(night, snapshot, load_settings(), load_policy(), client)["launch"]["counts"].get("executed", 0) == 0

CHECKS = [{"id": i, "result": "pass", "detail": ""} for i in sorted(S.RECORDED_CHECKS)]


def theft_proposal(rationale: str, **extra) -> dict:
    return {"proposalId": "P1", "agentId": "A-02", "proposalType": "THEFT_CASE_CANDIDATE", "status": "pending_review",
            "autonomyLevel": "L2", "approvalMode": "single", "target": {"meterId": "M1"},
            "summary": {"en": "Theft case candidate for M1."}, "rationale": {"en": rationale}, "recommendedAction": "Inspect.",
            "evidence": [{"kind": "theft_features", "id": "M1", "value": 0.9}], "guardrailsApplied": CHECKS} | extra


def test_primary_requirement_passes_when_why_approval_and_audit_are_there():
    p = theft_proposal("A tamper event and a low peer ratio against the same transformer, in an area with high loss.")
    assert S.primary_problems(p, {"signs": ["tamperEvents", "lowPeerRatio", "areaLoss"]}, {"P1"}) == []


@pytest.mark.parametrize("change, facts, audited, problem", [
    ({}, {"signs": ["tamperEvents", "lowPeerRatio"]}, {"P1"}, "sign lowPeerRatio not explained"),
    ({}, {"signs": ["tamperEvents"]}, set(), "not in the audit trail"),
    ({"approvalMode": "bulk"}, {"signs": ["tamperEvents"]}, {"P1"}, "approval bulk"),
    ({"guardrailsApplied": CHECKS[:3]}, {"signs": ["tamperEvents"]}, {"P1"}, "checks not recorded"),
    ({"evidence": []}, {"signs": ["tamperEvents"]}, {"P1"}, "no evidence"),
])
def test_primary_requirement_problems(change, facts, audited, problem):
    p = theft_proposal("A tamper event was recorded on the meter.", **change)
    assert any(problem in x for x in S.primary_problems(p, facts, audited))


def test_rules_that_excluded_types_must_be_shown():
    p = {"agentId": "A-03", "summary": {"en": "Low balance."}, "rationale": {"en": "The balance is low."},
         "recommendedAction": "", "guardrailsApplied": CHECKS}
    assert S.explanation_problems(p, {"excludedByRules": {"DISCONNECT": "R-03"}}) == ["rules that excluded other types are not shown"]


@pytest.mark.parametrize("rationale, words", [
    ("This meter records about a third of what similar homes on TR-15 use, and losses in the area are high.", []),
    ("peerRatio 0.31 and zoneLossRate 0.34 (theft_features, G-03).", ["G-03", "peerRatio", "theft_features", "zoneLossRate"]),
])
def test_internal_words_in_the_officers_texts(rationale, words):
    p = theft_proposal(rationale)
    assert S.jargon_in(p) == words


def test_a_placeholder_left_in_the_officers_texts_counts_as_internal():
    p = theft_proposal("Ordinary words: warning signs of bypass.")
    p["evidence"][0]["note"] = "Balance {{arrearsAmount}}"
    assert S.jargon_in(p) == ["{{arrearsAmount}}"]

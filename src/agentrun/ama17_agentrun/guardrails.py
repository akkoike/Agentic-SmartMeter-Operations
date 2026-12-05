"""Guardrails on the agent output (spec G-02 to G-05; FR-14). Each check returns a record for guardrailsApplied[], so the
review screen shows what was checked and why a proposal was not registered."""

import json
import re
from datetime import datetime, timedelta, timezone

from pydantic import ValidationError

from . import collection, dispatch, notices
from .contracts import LANGUAGES, AgentOutput, ProposalDraft
from .ports import SafetyClient, ToolCall
from .prefilter import Candidate
from .rules import DISCONNECTING, PREPAID_TYPES, Policy, prepaid_decision

# Evidence kinds the runner gives the agent in the candidate facts; other kinds must come from a tool call of this run.
FROM_CONTEXT = {"A-01": {"energy_balance"}, "A-02": {"theft_features"}, "A-03": {"prepaid_status", "policy"},
                "A-04": {"outage_cluster"}, "A-05": {"arrears", "policy"}}
EVIDENCE_WINDOW = timedelta(days=31)


def check(gid: str, ok: bool, detail: str = "") -> dict:
    return {"id": gid, "result": "pass" if ok else "fail", "detail": detail}


def parse_output(text: str) -> tuple[AgentOutput | None, str]:
    """G-02. Accepts the JSON alone or in one fenced block; returns (output, "") or (None, the errors for the retry)."""
    body = text.strip()
    fenced = re.fullmatch(r"```(?:json)?\s*(.*?)\s*```", body, re.S)
    if fenced:
        body = fenced.group(1)
    try:
        return AgentOutput.model_validate(json.loads(body)), ""
    except json.JSONDecodeError as error:
        return None, f"not JSON: {error.msg} at {error.pos}"
    except ValidationError as error:
        problems = [f"{'.'.join(str(p) for p in e['loc'])}: {e['msg']}" for e in error.errors()[:10]]
        return None, "; ".join(problems)


def _primary(target: dict[str, str]) -> str:
    return target.get("meterId") or target.get("assetId") or target.get("customerId") or ""


def check_target(draft: ProposalDraft, candidate: Candidate, allowed_ids: set[str]) -> dict:
    ids = draft.target.ids()
    if candidate.state is None and _primary(candidate.target) not in ids.values():
        return check("TARGET", False, f"target {ids} is not the run target {candidate.target}")
    if candidate.state is not None and ids.get("customerId") != candidate.target["customerId"]:
        return check("TARGET", False, f"target {ids} is not the run target {candidate.target}")
    unknown = sorted(set(ids.values()) - allowed_ids)
    return check("TARGET", not unknown, f"unknown IDs {unknown}" if unknown else "")


def check_type(draft: ProposalDraft, candidate: Candidate, agent_types: tuple[str, ...]) -> dict:
    if draft.proposalType not in agent_types:
        return check("TYPE", False, f"{draft.proposalType} is not a proposal type of this agent")
    if draft.proposalType not in candidate.allowed_types:
        why = candidate.excluded.get(draft.proposalType, "not allowed for this target")
        return check("TYPE", False, f"{draft.proposalType}: {why}")
    return check("TYPE", True)


def history_start(candidate: Candidate) -> datetime | None:
    """A-05: the start of the oldest billing period given in the facts (billingHistory, at most 6 periods; YYYY-MM).
    G-03 accepts `arrears` evidence back to it (07 iteration 1, item 1: the input and the evidence window agree)."""
    periods = [str(b.get("billingPeriod") or "") for b in candidate.context.get("billingHistory") or []]
    starts = [datetime(int(p[:4]), int(p[5:7]), 1, tzinfo=timezone.utc) for p in periods if re.fullmatch(r"\d{4}-\d{2}", p)]
    return min(starts) if starts else None


def check_evidence(draft: ProposalDraft, agent_id: str, allowed_ids: set[str], tool_calls: list[ToolCall],
                   data_time: datetime, policy_id: str | None = None, history_from: datetime | None = None) -> dict:
    """G-03: at least one piece of evidence; every ID belongs to the target (or, for kind policy, is the rules in force);
    periods inside the data window (31 days, or for A-05 `arrears` evidence back to the oldest billing period given);
    kinds the runner did not provide were read by a tool call of this run with that ID."""
    if not draft.evidence:
        return check("G-03", False, "no evidence")
    called = {(c.name.removeprefix("get_"), str(v)) for c in tool_calls for v in c.arguments.values()}
    for e in draft.evidence:
        if e.id not in allowed_ids and not (e.kind == "policy" and policy_id is not None and e.id == policy_id):
            return check("G-03", False, f"evidence {e.kind} {e.id} does not belong to the target")
        start = data_time - EVIDENCE_WINDOW
        if agent_id == "A-05" and e.kind == "arrears" and history_from is not None:
            start = min(start, history_from)
        for t in (e.from_, e.to):
            if t is not None and not (start <= t.astimezone(data_time.tzinfo) <= data_time + timedelta(hours=1)):
                return check("G-03", False, f"evidence {e.kind} {e.id} period {t.isoformat()} is outside the data "
                                            f"(from {start:%Y-%m-%dT%H:%MZ})")
        if e.kind not in FROM_CONTEXT[agent_id] and (e.kind, e.id) not in called:
            return check("G-03", False, f"evidence {e.kind} {e.id} was not read by any tool call of this run")
    return check("G-03", True, f"{len(draft.evidence)} references")


def check_rules(draft: ProposalDraft, candidate: Candidate, data_time: datetime, policy: Policy) -> dict:
    """G-04 after the run: the common rules are evaluated again for the proposal (not trusting the prompt)."""
    if draft.proposalType not in PREPAID_TYPES:
        return check("G-04", True, "not a prepaid proposal")
    if candidate.state is None:
        return check("G-04", False, "no customer state for a prepaid proposal")
    decision = prepaid_decision(candidate.state, data_time, policy)
    if draft.proposalType not in decision.allowed:
        return check("G-04", False, f"{draft.proposalType}: {decision.excluded.get(draft.proposalType, 'not allowed')}")
    detail = "disconnecting proposal re-checked" if draft.proposalType in DISCONNECTING else "rules re-checked"
    return check("G-04", True, detail)


def check_safety(draft: ProposalDraft, safety: SafetyClient, threshold: int) -> tuple[dict, dict]:
    """G-05: harmful content (severity >= threshold) and prompt attacks in the generated texts."""
    texts = draft.texts()
    severities: dict[str, int] = {}
    for text in texts:
        for category, severity in safety.analyze(text).items():
            severities[category] = max(severities.get(category, 0), severity)
    shield = safety.shield(draft.shield_texts())
    harmful = sorted(c for c, s in severities.items() if s >= threshold)
    result = {"categories": severities, "attackDetected": shield.attack, "threshold": threshold}
    ok = not harmful and not shield.attack
    detail = "" if ok else (f"harmful: {harmful}" if harmful else f"prompt attack in the output {shield.detail}".strip())
    return check("G-05", ok, detail), result


_PERCENT = re.compile(r"(\d+(?:\.\d+)?)\s*%")
_POINTS = re.compile(r"(\d+(?:\.\d+)?)\s*(?:percentage\s+)?points?\b", re.I)


def check_numbers(draft: ProposalDraft, candidate: Candidate, agent_id: str) -> dict:
    """NUM: the numbers of a proposal are the computed ones (FR-09: numbers are never computed by the model).
    A-01: the energy_balance evidence carries facts.lossRate, and every percentage in the texts is the computed loss
    rate or baseline (one decimal), every "points" value the computed deterioration. A-02: the theft_features evidence
    of the meter carries facts.score."""
    facts = candidate.context
    if agent_id == "A-01":
        asset, loss = facts.get("assetId"), facts.get("lossRate")
        cited = [e.value for e in draft.evidence if e.kind == "energy_balance" and e.id == asset]
        if loss is None or not any(isinstance(v, (int, float)) and abs(v - loss) <= 5e-5 for v in cited):
            return check("NUM", False, f"energy_balance evidence of {asset} must carry the computed lossRate {loss}")
        allowed = {round(loss * 100, 1)} | ({round(facts["baselineLossRate"] * 100, 1)} if facts.get("baselineLossRate") is not None else set())
        points = round(facts.get("deteriorationPoints") or 0.0, 1)
        texts = [draft.summary.en, draft.rationale.en, draft.recommendedAction] + [t for t in (draft.summary.ja, draft.rationale.ja) if t]
        for text in texts:
            for m in _POINTS.finditer(text):
                if abs(float(m.group(1)) - points) > 0.05:
                    return check("NUM", False, f"{m.group(0)!r} is not the computed deterioration {points} points")
            for m in _PERCENT.finditer(text):
                if not any(abs(float(m.group(1)) - a) <= 0.05 for a in allowed):
                    return check("NUM", False, f"{m.group(0)!r} is not a computed loss rate {sorted(allowed)}")
        return check("NUM", True, f"lossRate {loss}")
    if agent_id == "A-02":
        meter, score = facts.get("meterId"), facts.get("score")
        cited = [e.value for e in draft.evidence if e.kind == "theft_features" and e.id == meter]
        if not cited:
            return check("NUM", False, f"no theft_features evidence of {meter}")
        if score is not None and not any(isinstance(v, (int, float)) and abs(v - score) <= 5e-5 for v in cited):
            return check("NUM", False, f"theft_features evidence of {meter} must carry the computed score {score}")
        return check("NUM", True, f"score {score}")
    if agent_id == "A-03":
        customer, balance = facts.get("customerId"), facts.get("balance")
        cited = [e.value for e in draft.evidence if e.kind == "prepaid_status" and e.id == customer]
        if balance is None or not any(isinstance(v, (int, float)) and abs(v - balance) <= 0.005 for v in cited):
            return check("NUM", False, f"prepaid_status evidence of {customer} must carry the computed balance {balance}")
        problems = notices.placeholder_problems(draft, facts)
        if problems:
            return check("NUM", False, "; ".join(problems))
        return check("NUM", True, f"balance {balance}; values inserted by the runner")
    if agent_id == "A-04":
        return _outage_numbers(draft, facts)
    if agent_id == "A-05":
        customer, arrears = facts.get("customerId"), facts.get("arrearsAmount")
        cited = [e.value for e in draft.evidence if e.kind == "arrears" and e.id == customer]
        if arrears is None or not any(isinstance(v, (int, float)) and abs(v - arrears) <= 0.005 for v in cited):
            return check("NUM", False, f"arrears evidence of {customer} must carry the computed arrearsAmount {arrears}")
        problems = collection.placeholder_problems(draft)
        if problems:
            return check("NUM", False, "; ".join(problems))
        return check("NUM", True, f"arrearsAmount {arrears}; amounts inserted by the runner")
    return check("NUM", True, "no computed numbers to compare")


_COUNT = re.compile(r"(?<![A-Za-z0-9.-])(\d+)\s*(?:meters?|customers?|households?|connections?|transformers?|台|件|世帯|戸)", re.I)
_OF = re.compile(r"(?<![A-Za-z0-9.-])(\d+)\s+(?:out\s+)?of\s+(?:the\s+)?(\d+)", re.I)


def _outage_numbers(draft: ProposalDraft, facts: dict) -> dict:
    """A-04: the outage_cluster evidence of the transformer carries facts.metersOutNow; counts of meters (or customers,
    transformers) in the texts are computed counts and percentages the computed share (one decimal)."""
    asset, out = facts.get("transformerId"), facts.get("metersOutNow")
    cited = [e.value for e in draft.evidence if e.kind == "outage_cluster" and e.id == asset]
    if out is None or not any(isinstance(v, (int, float)) and v == out for v in cited):
        return check("NUM", False, f"outage_cluster evidence of {asset} must carry the computed metersOutNow {out}")
    problems = dispatch.placeholder_problems(draft)
    if problems:
        return check("NUM", False, "; ".join(problems))
    counts = {facts.get(k) for k in ("metersOutNow", "metersInArea", "feederMetersOut", "outageEvents", "restoreEvents")}
    counts |= {len(facts.get("feederTransformersOut") or [])}
    share = round((facts.get("shareOut") or 0.0) * 100, 1)
    texts = [draft.summary.en, draft.rationale.en, draft.recommendedAction] + [t for t in (draft.summary.ja, draft.rationale.ja) if t]
    for text in texts:
        found = [int(m.group(1)) for m in _COUNT.finditer(text)] + [int(n) for m in _OF.finditer(text) for n in m.groups()]
        wrong = sorted({n for n in found if n not in counts})
        if wrong:
            return check("NUM", False, f"counts {wrong} are not computed counts {sorted(c for c in counts if c is not None)}")
        for m in _PERCENT.finditer(text):
            if abs(float(m.group(1)) - share) > 0.05:
                return check("NUM", False, f"{m.group(0)!r} is not the computed share out {share}%")
    return check("NUM", True, f"metersOutNow {out}")


def check_plan(draft: ProposalDraft, candidate: Candidate, terms: "collection.Terms") -> dict:
    """PLAN (FR-13, D-05): an installment plan is only on a collection message and inside the approved conditions
    (at most terms.max_installments, each installment at least terms.min_share of the arrears). The runner computes
    the amounts; the agent only chooses the number of installments."""
    if draft.installmentPlan is None:
        return check("PLAN", True, "no installment plan")
    if draft.proposalType != "COLLECTION_MESSAGE":
        return check("PLAN", False, f"{draft.proposalType} carries no installment plan")
    arrears, n = candidate.context.get("arrearsAmount"), draft.installmentPlan.installments
    if not arrears or arrears <= 0:
        return check("PLAN", False, "no computed arrears for an installment plan")
    problems = collection.plan_problems(arrears, n, terms)
    if problems:
        return check("PLAN", False, "; ".join(problems))
    amounts = collection.schedule(arrears, n)
    return check("PLAN", True, f"{n} installments of {amounts[0]} (last {amounts[-1]}) within max {terms.max_installments}, "
                               f"each >= {terms.summary()['minInstallmentShare']} of {collection.money(arrears)}")


MESSAGE_TYPES = {"LOW_CREDIT_NOTICE", "DISCONNECT_NOTICE", "RECONNECT", "COLLECTION_MESSAGE"}


def check_messages(draft: ProposalDraft, candidate: Candidate) -> dict:
    """MSG (FR-11, FR-13, D-44; changed 2026-11-10, T-73): a notice carries the body of the e-mail in English, Hindi and
    Japanese, one each; the English version is the approver's reading, so no translationEn. The three versions carry the
    same placeholders (the same facts). Proposals that are not notices carry no customer message."""
    if draft.proposalType not in MESSAGE_TYPES:
        if draft.messages:
            return check("MSG", False, f"{draft.proposalType} carries no customer message")
        return check("MSG", True, "no customer message")
    language = candidate.context.get("preferredLanguage") or "en"
    if sorted(m.language for m in draft.messages) != sorted(LANGUAGES):
        return check("MSG", False, "one message in each of en, hi and ja is required")
    if any(m.translationEn for m in draft.messages):
        return check("MSG", False, "no translationEn: the English version is what the approver reads")
    placeholders = {m.language: sorted(set(collection.PLACEHOLDER.findall(m.text))) for m in draft.messages}
    if len({tuple(v) for v in placeholders.values()}) != 1:
        return check("MSG", False, f"the three versions carry different placeholders: {placeholders}")
    return check("MSG", True, f"messages in en, hi and ja; the customer's language is {language}")

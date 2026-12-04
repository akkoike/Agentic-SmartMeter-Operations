"""A-03 customer messages (FR-11; 2026-11-07): the same placeholder approach as A-05 (collection.py). The agent writes
{{balance}}, {{daysLeft}} and {{noticeDays}} instead of numbers; after the checks the runner fills them in with the
computed values, so no number in a customer message is written by the model (guardrail NUM for A-03).

Formatting (assumption of the implementer, 06-tasks.md "Changes from the design" T-37):
  - balance: `INR 79.56` (two decimals, the currency of config `collection`; the same as the A-05 amounts);
  - daysLeft: whole days rounded down, with the unit in the language of the text: 1.28 -> "1 day" / "1 दिन" / "1日";
    more than 0 and less than 1 -> "less than 1 day" / "1 दिन से कम" / "1日未満"; 0 or less -> "0 days" / "0 दिन" / "0日";
  - noticeDays (R-01, from the policy): the same whole-day phrase.
The customer message uses its own language; translationEn and the approver texts use English (the `ja` approver texts
Japanese)."""

import math

from .collection import DIGIT, PLACEHOLDER, fmt, money
from .contracts import ProposalDraft

FIELDS = ("balance", "daysLeft", "noticeDays")

_DAYS = {
    "en": (lambda n: f"{n} day" if n == 1 else f"{n} days", "less than 1 day"),
    "hi": (lambda n: f"{n} दिन", "1 दिन से कम"),
    "ja": (lambda n: f"{n}日", "1日未満"),
}


def days(value: float, language: str) -> str:
    whole, under_one = _DAYS.get(language, _DAYS["en"])
    if value <= 0:
        return whole(0)
    if value < 1:
        return under_one
    return whole(math.floor(value))


def _values(facts: dict, notice_days: float, currency: str, language: str) -> dict[str, str]:
    values = {"noticeDays": days(notice_days, language)}
    if facts.get("balance") is not None:
        values["balance"] = fmt(money(facts["balance"]), currency)
    if facts.get("daysLeft") is not None:
        values["daysLeft"] = days(float(facts["daysLeft"]), language)
    return values


def placeholder_problems(draft: ProposalDraft, facts: dict) -> list[str]:
    """NUM for A-03: known placeholders only, each with a computed value, and no digit written in a customer message
    (text and translationEn). The approver texts may use the placeholders too."""
    problems: list[str] = []
    internal = [draft.summary.en, draft.rationale.en, draft.recommendedAction] + [t for t in (draft.summary.ja, draft.rationale.ja) if t]
    customer = [t for m in draft.messages for t in (m.text, m.translationEn) if t]
    for text in internal + customer:
        for name in PLACEHOLDER.findall(text):
            if name not in FIELDS:
                problems.append(f"unknown placeholder {{{{{name}}}}}")
            elif name in ("balance", "daysLeft") and facts.get(name) is None:
                problems.append(f"{{{{{name}}}}} has no computed value")
    for m in draft.messages:
        for text in (m.text, m.translationEn):
            if text and DIGIT.search(PLACEHOLDER.sub("", text)):
                problems.append(f"the {m.language} message writes a number; numbers come from the placeholders only")
                break
    return sorted(set(problems))


def render(draft: ProposalDraft, facts: dict, notice_days: float, currency: str) -> ProposalDraft:
    """Fill the placeholders with the computed values (message text in its language, everything else in English)."""
    english = _values(facts, notice_days, currency, "en")
    japanese = _values(facts, notice_days, currency, "ja")

    def fill(text, values=english):
        return PLACEHOLDER.sub(lambda m: values.get(m.group(1), m.group(0)), text) if text else text

    return draft.model_copy(update={
        "summary": draft.summary.model_copy(update={"en": fill(draft.summary.en), "ja": fill(draft.summary.ja, japanese)}),
        "rationale": draft.rationale.model_copy(update={"en": fill(draft.rationale.en),
                                                        "ja": fill(draft.rationale.ja, japanese)}),
        "recommendedAction": fill(draft.recommendedAction),
        "evidence": [e.model_copy(update={"note": fill(e.note)}) for e in draft.evidence],
        "messages": [m.model_copy(update={"text": fill(m.text, _values(facts, notice_days, currency, m.language)),
                                          "translationEn": fill(m.translationEn)}) for m in draft.messages]})

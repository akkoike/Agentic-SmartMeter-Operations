"""A-05 collection amounts (FR-13; 02 D-05, D-44, D-68; 03 D-60). The runner, never the model, computes every amount:

  - the installment schedule for the number of installments the agent chooses: equal amounts rounded down to the
    paisa and the remainder on the last one, so the installments add up to the arrears exactly;
  - the approved conditions (D-05, config `collection`): at most `maxInstallments` installments, each at least
    `minInstallmentShare` of the arrears (rounded down to the paisa). Both are settings;
  - the texts carry placeholders ({{arrearsAmount}} ...) that the runner fills in with the computed values after the
    checks, so no amount in a customer message is written by the model (guardrails NUM and PLAN)."""

import re
from dataclasses import dataclass
from decimal import ROUND_DOWN, Decimal
from fractions import Fraction

from .config import Settings
from .contracts import ProposalDraft

CENT = Decimal("0.01")
PLACEHOLDER = re.compile(r"\{\{\s*([A-Za-z]+)\s*\}\}")
PLAN_FIELDS = ("installmentCount", "installmentAmount", "finalInstallmentAmount")
FIELDS = ("arrearsAmount", "maxDaysPastDue") + PLAN_FIELDS
# ASCII, Devanagari and full-width digits: a customer message carries numbers through placeholders only.
DIGIT = re.compile(r"[0-9\u0966-\u096F\uFF10-\uFF19]")
_D = r"[0-9\u0966-\u096F\uFF10-\uFF19]"
_CUR = r"(?:\bINR\b|\bRs\b\.?|₹|\brupees?\b|ルピー|रुपये|रुपया|रु\.)"
# An amount written out in an approver text (summary, rationale, recommended action) instead of a placeholder.
WRITTEN_AMOUNT = re.compile(rf"{_CUR}\s*{_D}|{_D}[0-9\u0966-\u096F\uFF10-\uFF19,.]*\s*{_CUR}", re.I)


@dataclass(frozen=True)
class Terms:
    max_installments: int
    min_share: Fraction
    currency: str

    def summary(self) -> dict:
        return {"maxInstallments": self.max_installments,
                "minInstallmentShare": f"{self.min_share.numerator}/{self.min_share.denominator}", "currency": self.currency}


def terms(settings: Settings) -> Terms:
    c = settings.collection
    t = Terms(int(c.get("maxInstallments", 6)), Fraction(str(c.get("minInstallmentShare", "1/6"))), str(c.get("currency", "INR")))
    if t.max_installments < 2 or not 0 < t.min_share <= 1:
        raise ValueError("collection: maxInstallments must be at least 2 and minInstallmentShare in (0, 1]")
    return t


def money(value) -> Decimal:
    return Decimal(str(value)).quantize(CENT)


def schedule(arrears, count: int) -> list[Decimal]:
    total = money(arrears)
    regular = (total / count).quantize(CENT, rounding=ROUND_DOWN)
    return [regular] * (count - 1) + [total - regular * (count - 1)]


def minimum(arrears, t: Terms) -> Decimal:
    return (money(arrears) * t.min_share.numerator / t.min_share.denominator).quantize(CENT, rounding=ROUND_DOWN)


def plan_problems(arrears, count: int, t: Terms) -> list[str]:
    """Why a plan of `count` installments is outside the approved conditions (empty if it is inside)."""
    problems = []
    if count > t.max_installments:
        problems.append(f"{count} installments is over the approved maximum of {t.max_installments}")
    low, amounts = minimum(arrears, t), schedule(arrears, count)
    if min(amounts) < low:
        problems.append(f"an installment of {min(amounts)} is below the approved minimum {low} "
                        f"({t.summary()['minInstallmentShare']} of the arrears {money(arrears)})")
    return problems


def options(arrears, t: Terms) -> list[dict]:
    """The plans inside the approved conditions, for the agent to choose from (facts.installmentOptions)."""
    out = []
    for n in range(2, t.max_installments + 1):
        if not plan_problems(arrears, n, t):
            amounts = schedule(arrears, n)
            out.append({"installments": n, "installmentAmount": float(amounts[0]), "finalInstallmentAmount": float(amounts[-1])})
    return out


def fmt(amount, currency: str) -> str:
    return f"{currency} {Decimal(amount):,.2f}"


def placeholder_problems(draft: ProposalDraft) -> list[str]:
    """NUM for A-05: known placeholders only, plan placeholders only with a plan, the customer message carries the
    arrears placeholder and no digit, and the approver texts write no amount out."""
    problems: list[str] = []
    has_plan = draft.installmentPlan is not None
    internal = [draft.summary.en, draft.rationale.en, draft.recommendedAction] + [t for t in (draft.summary.ja, draft.rationale.ja) if t]
    customer = [t for m in draft.messages for t in (m.text, m.translationEn) if t]
    for text in internal + customer:
        for name in PLACEHOLDER.findall(text):
            if name not in FIELDS:
                problems.append(f"unknown placeholder {{{{{name}}}}}")
            elif name in PLAN_FIELDS and not has_plan:
                problems.append(f"{{{{{name}}}}} needs an installmentPlan")
    for text in internal:
        if WRITTEN_AMOUNT.search(PLACEHOLDER.sub("", text)):
            problems.append("an amount is written out; use the placeholders")
            break
    for m in draft.messages:
        if "arrearsAmount" not in PLACEHOLDER.findall(m.text):
            problems.append(f"the {m.language} message needs {{{{arrearsAmount}}}}")
        for text in (m.text, m.translationEn):
            if text and DIGIT.search(PLACEHOLDER.sub("", text)):
                problems.append(f"the {m.language} message writes a number; numbers come from the placeholders only")
                break
    return sorted(set(problems))


def render(draft: ProposalDraft, facts: dict, t: Terms) -> tuple[ProposalDraft, dict | None]:
    """Fill the placeholders with the computed values; returns the draft to register and the installment plan record."""
    arrears = facts["arrearsAmount"]
    values = {"arrearsAmount": fmt(money(arrears), t.currency), "maxDaysPastDue": str(int(facts.get("maxDaysPastDue") or 0))}
    plan = None
    if draft.installmentPlan is not None:
        n = draft.installmentPlan.installments
        amounts = schedule(arrears, n)
        values |= {"installmentCount": str(n), "installmentAmount": fmt(amounts[0], t.currency),
                   "finalInstallmentAmount": fmt(amounts[-1], t.currency)}
        plan = {"installments": n, "amounts": [float(a) for a in amounts], "total": float(sum(amounts)),
                "currency": t.currency, "terms": t.summary(), "computedBy": "agentrun"}

    def fill(text):
        return PLACEHOLDER.sub(lambda m: values.get(m.group(1), m.group(0)), text) if text else text

    rendered = draft.model_copy(update={
        "summary": draft.summary.model_copy(update={"en": fill(draft.summary.en), "ja": fill(draft.summary.ja)}),
        "rationale": draft.rationale.model_copy(update={"en": fill(draft.rationale.en), "ja": fill(draft.rationale.ja)}),
        "recommendedAction": fill(draft.recommendedAction),
        # the officer reads the evidence notes too (2026-11-10: notes kept "{{arrearsAmount}}")
        "evidence": [e.model_copy(update={"note": fill(e.note)}) for e in draft.evidence],
        "messages": [m.model_copy(update={"text": fill(m.text), "translationEn": fill(m.translationEn)}) for m in draft.messages]})
    return rendered, plan

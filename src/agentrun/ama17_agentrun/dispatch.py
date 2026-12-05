"""A-04 dispatch texts (FR-12; 07 iteration 1, item 3): the same placeholder approach as A-03 and A-05. The summary
must carry {{scope}}, {{priority}} and {{metersOutNow}}; the runner fills in the values it computed (prefilter.outage_
candidates), so the scope, the priority and the count of meters out never depend on the model's wording.
Values: scope FEEDER / TRANSFORMER / PARTIAL, priority HIGH / MEDIUM / LOW, counts as whole numbers, shareOut as a
percentage with one decimal (e.g. "12.0%")."""

from .collection import PLACEHOLDER
from .contracts import ProposalDraft

FIELDS = ("scope", "priority", "metersOutNow", "metersInArea", "shareOut")
REQUIRED = ("scope", "priority", "metersOutNow")


def values(facts: dict) -> dict[str, str]:
    out = {}
    for k in ("scope", "priority"):
        if facts.get(k) is not None:
            out[k] = str(facts[k])
    for k in ("metersOutNow", "metersInArea"):
        if facts.get(k) is not None:
            out[k] = str(int(facts[k]))
    if facts.get("shareOut") is not None:
        out["shareOut"] = f"{float(facts['shareOut']) * 100:.1f}%"
    return out


def placeholder_problems(draft: ProposalDraft) -> list[str]:
    """NUM for A-04: known placeholders only, and the summary names the scope, the priority and the meters out."""
    problems = []
    texts = [draft.summary.en, draft.rationale.en, draft.recommendedAction] + [t for t in (draft.summary.ja, draft.rationale.ja) if t]
    for text in texts:
        problems += [f"unknown placeholder {{{{{n}}}}}" for n in PLACEHOLDER.findall(text) if n not in FIELDS]
    present = set(PLACEHOLDER.findall(draft.summary.en or ""))
    problems += [f"summary.en must contain {{{{{n}}}}}" for n in REQUIRED if n not in present]
    return sorted(set(problems))


def render(draft: ProposalDraft, facts: dict) -> ProposalDraft:
    v = values(facts)

    def fill(text):
        return PLACEHOLDER.sub(lambda m: v.get(m.group(1), m.group(0)), text) if text else text

    return draft.model_copy(update={
        "summary": draft.summary.model_copy(update={"en": fill(draft.summary.en), "ja": fill(draft.summary.ja)}),
        "rationale": draft.rationale.model_copy(update={"en": fill(draft.rationale.en), "ja": fill(draft.rationale.ja)}),
        "recommendedAction": fill(draft.recommendedAction),
        "evidence": [e.model_copy(update={"note": fill(e.note)}) for e in draft.evidence]})

"""Plain-language labels for the review screen (user's request, 2026-11-09): the officer reads what the assistant
suggests and why in words a general business reader understands, without service names, internal table or field names
or check IDs. The internal values stay available under "Technical detail (for audit)"."""

import re

PROPOSAL_TYPES = {
    "LOSS_INVESTIGATION": "Look into rising losses in an area",
    "THEFT_CASE_CANDIDATE": "Possible meter tampering: field inspection",
    "LOW_CREDIT_NOTICE": "Low balance reminder to the customer",
    "DISCONNECT_NOTICE": "Advance notice of disconnection",
    "DISCONNECT": "Disconnect the supply",
    "RECONNECT": "Reconnect the supply",
    "OUTAGE_DISPATCH": "Send a crew to a power cut",
    "COLLECTION_MESSAGE": "Payment reminder to the customer",
}
AGENTS = {
    "A-01": "Loss check assistant", "A-02": "Theft pattern assistant", "A-03": "Prepaid account assistant",
    "A-04": "Power cut assistant", "A-05": "Payment reminder assistant",
}
ROLES = {
    "A-01": "Finds areas where more electricity is lost than usual",
    "A-02": "Finds meters that may have been tampered with",
    "A-03": "Looks after prepaid customers whose balance is running low",
    "A-04": "Groups power cuts and sends a crew",
    "A-05": "Reminds customers about unpaid bills and offers instalments",
}
AUTONOMY = {
    "L2": "Suggestion only: you decide each case",
    "L3": "Carried out only after your approval",
    "L4": "Recorded automatically; you can review it",
}
STATUSES = {
    "pending_review": "Waiting for your decision", "approved": "Approved", "published": "Approved and handed over",
    "received": "Received by the field system", "executed": "Carried out", "failed": "Could not be carried out",
    "rejected": "Rejected", "expired": "Expired without a decision", "rejected_by_guardrail": "Stopped by an automatic check",
    "draft": "Prepared",
}
EVIDENCE = {
    "energy_balance": "Energy supplied to the area compared with energy billed",
    "meter_series": "Meter readings over time",
    "meter_events": "Alarms reported by the meter (tampering, power cuts)",
    "theft_features": "Theft warning signs of the meter",
    "area_candidates": "Meters of the area ranked by warning signs",
    "prepaid_status": "Prepaid balance and days left",
    "arrears": "Unpaid bills and payment history",
    "outage_cluster": "Meters without power in the area",
    "policy": "Company rules for customers",
}
CHECKS = {
    "G-01": "Only looked at data; changed nothing",
    "G-02": "Answer in the required format",
    "G-03": "Every point is backed by data that was actually looked at",
    "G-04": "Customer protection rules (notice period, no action at night or before a weekend, protected customers, consent)",
    "G-05": "Wording is respectful and the customer's notes did not manipulate the assistant",
    "G-06": "Stayed within its usage limits",
    "TYPE": "This kind of suggestion is allowed here",
    "TARGET": "About the right customer, meter or area",
    "NUM": "Numbers are exactly the calculated ones",
    "MSG": "Customer e-mail written in the required languages",
    "PLAN": "Instalment plan within the approved terms",
    "RULE": "Not suggested because a customer protection rule applies",
    "REFLECT": "Corrected once after an automatic check",
}
RESULTS = {"pass": "Passed", "fail": "Not passed", "applied": "Applied"}
RULES = {
    "R-01": "the notice period before a disconnection",
    "R-02": "no disconnection at night, on weekends or the day before",
    "R-03": "extra protection for vulnerable customers",
    "R-04": "safe handling of customer data",
    "R-05": "the customer's consent",
}


def label(table: dict[str, str], value: str | None) -> str:
    return table.get(value or "", value or "")


def rule_text(detail: str) -> str:
    """A rule reason in words: 'R-03: protected customer' -> 'extra protection for vulnerable customers: protected customer'."""
    return re.sub(r"\bR-0[1-5]\b", lambda m: RULES[m.group(0)], detail or "")


def target_words(target: dict) -> str:
    parts = []
    for key, word in (("customerId", "Customer"), ("meterId", "Meter"), ("assetId", "Area")):
        if target.get(key):
            parts.append(f"{word} {target[key]}")
    return ", ".join(parts)

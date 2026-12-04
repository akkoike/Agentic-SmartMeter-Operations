"""Unit tests of the role checks and the settings change proposals of the proposal API (T-90; 04 D-86 (e)(f)(g))."""

import json

import pytest
from conftest import DECIDER, proposal

from ama17_propapi.http import handle_decision, handle_settings_proposal
from ama17_propapi.ledger import MemoryLedger
from ama17_propapi.roles import RoleRules, roles_file

RULES = RoleRules.load()
ROLES = sorted(RULES.roles)
TYPES = sorted(RULES.approver_by_type)


def decide(service, pid, role, mode="single", decision="approve", switch=False):
    operator = DECIDER | {"actingRole": role, "roleSwitch": switch} if role is not None else DECIDER | {"actingRole": None}
    body = {"decision": decision, "reason": "Checked.", "operator": operator, "approvalMode": mode}
    return handle_decision(pid, json.dumps(body).encode(), {"If-Match": '"1"'}, service)


@pytest.mark.parametrize("proposal_type", TYPES)
@pytest.mark.parametrize("role", ROLES)
def test_only_the_role_that_approves_the_type_can_decide(service, ledger, proposal_type, role):
    p = proposal(1, proposal_type=proposal_type, mode="single")
    ledger.add(p)
    status, body, _ = decide(service, p["proposalId"], role, decision="reject")
    if role == RULES.approver_for(proposal_type):
        assert status == 200
    else:
        assert status == 403 and "acting role" in body["error"]
        assert ledger.get(p["proposalId"]).proposal["status"] == "pending_review" and ledger.audit == []


def test_a_decision_without_an_acting_role_is_403(service, ledger):
    p = proposal(1)
    ledger.add(p)
    assert decide(service, p["proposalId"], None)[0] == 403
    no_role = {k: v for k, v in DECIDER.items() if k != "actingRole"}
    body = {"decision": "approve", "reason": "x", "operator": no_role}
    assert handle_decision(p["proposalId"], json.dumps(body).encode(), {"If-Match": '"1"'}, service)[0] == 403
    assert ledger.audit == []


def test_an_unknown_proposal_type_has_no_approver(service, ledger):
    p = proposal(1, proposal_type="SOMETHING_NEW")
    ledger.add(p)
    status, body, _ = decide(service, p["proposalId"], "HeadEnd.Operator")
    assert status == 403 and "no approver role" in body["error"]


def test_bulk_is_judged_per_proposal(service, ledger):
    """A bulk request of the review screen arrives as one call per proposal; each is checked on its own."""
    mine, other = proposal(1), proposal(2, proposal_type="COLLECTION_MESSAGE", agentId="A-05")
    ledger.add(mine)
    ledger.add(other)
    assert decide(service, mine["proposalId"], "HeadEnd.Operator", mode="bulk")[0] == 200
    assert decide(service, other["proposalId"], "HeadEnd.Operator", mode="bulk")[0] == 403
    assert ledger.get(other["proposalId"]).proposal["status"] == "pending_review"


def test_worm_keeps_the_person_the_acting_role_the_page_and_the_switch(service, ledger):
    p = proposal(1)
    ledger.add(p)
    assert decide(service, p["proposalId"], "HeadEnd.Operator", switch=True)[0] == 200
    approved = ledger.audit[0][1]
    assert approved["approvedBy"] == {"objectId": DECIDER["objectId"], "upn": DECIDER["upn"], "actingRole": "HeadEnd.Operator",
                                      "page": "prepaid", "roleSwitch": True, "approvalMode": "single"}
    assert approved["history"][-1]["by"]["actingRole"] == "HeadEnd.Operator"


def setting(role, scope="protection", item="noticeDays", **change):
    body = {"scope": scope, "item": item, "currentValue": "7", "proposedValue": "10", "reason": "Longer notice.",
            "rulesVersion": "2026-11-05.1", "operator": DECIDER | {"actingRole": role, "page": "settings"}} | change
    return json.dumps(body).encode()


def test_a_settings_proposal_is_recorded_in_worm_only(service, ledger):
    status, body, _ = handle_settings_proposal(setting("ConsumerProtection.Admin"), service)
    assert status == 201 and body["settingProposalId"].startswith("SET-20261105-")
    ((path, doc),) = ledger.audit
    assert path == f"settings/2026/11/05/{body['settingProposalId']}.json"
    assert doc["by"]["actingRole"] == "ConsumerProtection.Admin" and doc["by"]["upn"] == DECIDER["upn"]
    assert doc["proposedValue"] == "10" and "recorded only" in doc["effect"]
    assert ledger.rows == {}  # no proposal, no state: nothing else changes
    status, body, _ = handle_settings_proposal(setting("EnergyAudit.Approver", "reconciliation", "loss_threshold"), service)
    assert status == 201


@pytest.mark.parametrize("role, scope", [("EnergyAudit.Approver", "protection"), ("ConsumerProtection.Admin", "reconciliation"),
                                         ("HeadEnd.Operator", "protection"), ("Vigilance.Approver", "reconciliation"),
                                         (None, "protection")])
def test_a_settings_proposal_outside_the_role_scope_is_403(service, ledger, role, scope):
    status, _, _ = handle_settings_proposal(setting(role, scope), service)
    assert status == 403 and ledger.audit == []


def test_a_settings_proposal_needs_a_value_and_a_reason(service, ledger):
    assert handle_settings_proposal(setting("ConsumerProtection.Admin", proposedValue=""), service)[0] == 400
    assert handle_settings_proposal(setting("ConsumerProtection.Admin", reason=" "), service)[0] == 400
    assert handle_settings_proposal(setting("ConsumerProtection.Admin", scope="other"), service)[0] == 400
    assert ledger.audit == []


def test_a_settings_proposal_is_not_recorded_without_worm(clock):
    from ama17_propapi.service import ProposalService

    service = ProposalService(MemoryLedger(fail_audit=True), clock)
    assert handle_settings_proposal(setting("ConsumerProtection.Admin"), service)[0] == 503


def test_the_approver_table_matches_the_pages_of_the_review_screen():
    """One file for both sides (D-86 (e)): every approver role of a type is the approver of that type's page."""
    data = json.loads(roles_file().read_text(encoding="utf-8"))
    pages = {page["agent"]: page for page in data["pages"].values()}
    page_of_type = {"LOSS_INVESTIGATION": "A-01", "THEFT_CASE_CANDIDATE": "A-02", "LOW_CREDIT_NOTICE": "A-03",
                    "DISCONNECT_NOTICE": "A-03", "DISCONNECT": "A-03", "RECONNECT": "A-03", "OUTAGE_DISPATCH": "A-04",
                    "COLLECTION_MESSAGE": "A-05"}
    assert set(page_of_type) == set(RULES.approver_by_type)
    for proposal_type, role in RULES.approver_by_type.items():
        page = pages[page_of_type[proposal_type]]
        assert role in RULES.roles and page["approve"] == [role] and role in page["view"]
    assert set(data["settings"]) <= RULES.roles and set(data["s7Launch"]) <= set(pages["A-02"]["approve"])

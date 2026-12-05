"""Unit tests of the review screen (T-27; FR-15, FR-17; NFR-12, NFR-13; 04 D-46, D-48). Decisions go to the proposal
API logic of T-26 in the same process, so the tests cover the screen and the API together."""

import json
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

REPO = Path(__file__).resolve().parents[3]
for path in (REPO / "src" / "review", REPO / "src" / "propapi"):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))

from ama17_propapi.clock import FixedClock  # noqa: E402
from ama17_propapi.http import handle_decision, handle_settings_proposal  # noqa: E402
from ama17_propapi.ledger import MemoryLedger  # noqa: E402
from ama17_propapi.service import ProposalService  # noqa: E402
from ama17_review.app import create_app  # noqa: E402
from ama17_review.identity import principal_header  # noqa: E402


def signed_in(*roles, oid="8f0c2d4e-1a2b-4c3d-9e8f-0123456789ab", upn="approver01@contoso.example") -> dict:
    """Easy Auth headers as App Service sets them after the sign-in: object ID, UPN and the token's app roles."""
    return {"x-ms-client-principal-id": oid, "x-ms-client-principal-name": upn,
            "x-ms-client-principal": principal_header(roles)}


# The suggestions of these tests are prepaid ones (A-03), decided by head-end operations (B) (04 D-86).
APPROVER = signed_in("HeadEnd.Operator")
VIEWER = signed_in("ControlRoom.Approver", oid="11111111-2222-3333-4444-555555555555", upn="viewer@contoso.example")
VIGILANCE = signed_in("Vigilance.Approver", oid="0a0b0c0d-1111-4222-8333-444455556666", upn="vigilance01@contoso.example")
STRANGER = signed_in(oid="99999999-9999-9999-9999-999999999999", upn="who@contoso.example")


def proposal(n, proposal_type="LOW_CREDIT_NOTICE", autonomy="L3", mode="bulk", expires="2026-11-04T06:00:00Z", **extra):
    return {"proposalId": f"PRP-20261103-{n:012X}", "agentId": "A-03" if autonomy == "L3" else "A-02",
            "agent": "PREPAID_LIFECYCLE", "autonomyLevel": autonomy, "approvalMode": mode, "proposalType": proposal_type,
            "target": {"customerId": "CUS-00000A", "meterId": f"MTR-{n:04d}"}, "summary": {"en": "Low balance notice"},
            "rationale": {"en": "1.8 days left at the recent consumption."}, "recommendedAction": "Send the notice.",
            "evidence": [{"kind": "prepaid_status", "id": "CUS-00000A", "value": 35.0},
                         {"kind": "meter_series", "id": f"MTR-{n:04d}", "from": "2026-11-01T00:00:00Z", "to": "2026-11-03T00:00:00Z", "value": 4.2}],
            "messages": [{"language": "hi", "text": "आपका बैलेंस कम है।", "translationEn": "Your balance is low."}],
            "confidence": 0.8, "safety": {"categories": {"Hate": 0, "Violence": 0}, "attackDetected": False, "threshold": 2},
            "guardrailsApplied": [{"id": "G-03", "result": "pass", "detail": "2 references"},
                                  {"id": "RULE", "result": "applied", "detail": "DISCONNECT_NOTICE not proposed: R-03: protected customer"}],
            "model": {"agentName": "ama17-a03-prepaid-lifecycle", "agentVersion": "1", "promptVersion": "2026-11-05.1", "model": "gpt-54-mini"},
            "runId": "R-1", "traceId": "ab" * 16, "dataTime": "2026-11-03T06:00:00Z", "createdAt": "2026-11-05T12:00:00Z",
            "expiresAt": expires, "status": "pending_review",
            "history": [{"status": "draft", "at": "2026-11-05T12:00:00Z", "by": "agentrun"},
                        {"status": "pending_review", "at": "2026-11-05T12:00:00Z", "by": "agentrun"}], **extra}


class LedgerView:
    def __init__(self, ledger: MemoryLedger):
        self.ledger = ledger

    def list(self):
        return [p for p, _ in self.ledger.rows.values()]

    def get(self, proposal_id):
        row = self.ledger.get(proposal_id)
        return row.proposal if row else None


class InProcessApi:
    def __init__(self, service: ProposalService):
        self.service, self.calls, self.settings = service, [], []

    def decide(self, proposal_id, body, if_match):
        self.calls.append((proposal_id, body))
        status, reply, _ = handle_decision(proposal_id, json.dumps(body).encode(), {"If-Match": if_match}, self.service)
        return status, reply

    def propose_setting(self, body):
        self.settings.append(body)
        status, reply, _ = handle_settings_proposal(json.dumps(body).encode(), self.service)
        return status, reply


@pytest.fixture
def env():
    ledger = MemoryLedger()
    for p in (proposal(1), proposal(2, "DISCONNECT_NOTICE", mode="single"), proposal(3, "THEFT_CASE_CANDIDATE", "L2", "single"),
              proposal(4, expires="2026-11-03T09:00:00Z", status="published")):
        ledger.add(p)
    api = InProcessApi(ProposalService(ledger, FixedClock(datetime(2026, 11, 3, 8, 0, tzinfo=timezone.utc))))
    app = create_app(LedgerView(ledger), api, now=lambda: datetime(2026, 11, 3, 7, 0, tzinfo=timezone.utc),
                     trace_url="https://portal.azure.com/#trace/{traceId}")
    return TestClient(app), ledger, api


def pid(n):
    return f"PRP-20261103-{n:012X}"


def detail(n, page="prepaid"):
    return f"/{page}/proposals/{pid(n)}"


def test_list_is_english_with_utc_and_ist_and_filters(env):
    client, _, _ = env
    page = client.get("/prepaid", headers=VIEWER).text
    assert "2 proposals" in page and "Prepaid accounts" in page and "Expires" in page
    assert "2026-11-04 06:00 UTC / 2026-11-04 11:30 IST" in page
    assert "private endpoint with Conditional Access" in page  # 04 D-46 (e)
    assert "0 proposals" in client.get("/prepaid?autonomy=L2", headers=VIEWER).text
    assert "1 proposals" in client.get("/prepaid?status=published", headers=VIEWER).text
    assert "0 proposals" in client.get("/prepaid?minConfidence=0.9", headers=VIEWER).text
    assert "1 proposals" in client.get("/prepaid?target=MTR-0002", headers=VIEWER).text
    assert not re.search(r"[\u3040-\u30ff]", page)  # no Japanese labels on the screen


def test_only_bulk_proposals_get_a_checkbox(env):
    client, _, _ = env
    page = client.get("/prepaid", headers=APPROVER).text
    assert f'value="{pid(1)}"' in page and f'name="ids" value="{pid(2)}"' not in page
    assert "<textarea" not in client.get("/prepaid", headers=VIEWER).text  # the control room only follows prepaid suggestions


def test_the_inbox_lists_only_what_the_acting_role_decides(env):
    """D-86 (a): /inbox is every role's entry; it lists the waiting suggestions of the types the acting role approves."""
    client, _, _ = env
    page = client.get("/inbox", headers=APPROVER).text
    assert 'id="group-A-03"' in page and 'id="group-A-02"' not in page and pid(4) not in page
    prepaid = page.split('id="group-A-03"', 1)[1]
    assert "Prepaid account assistant" in prepaid and 'name="group" value="A-03"' in prepaid
    assert "data-select-all aria-label" in prepaid and "Approve selected in this group" in prepaid
    for n in (1, 2):
        assert f'<a class="btn" href="{detail(n)}">Review and decide</a>' in page
    theft = client.get("/inbox", headers=VIGILANCE).text
    assert pid(3) in theft and pid(1) not in theft and "one by one" in theft and "data-select-all aria-label" not in theft
    assert "does not approve suggestions" not in client.get("/inbox", headers=VIEWER).text  # A approves outages; none waiting
    assert "Nothing waits for your decision." in client.get("/inbox", headers=VIEWER).text
    viewer = client.get("/prepaid", headers=VIEWER).text
    assert "Review and decide" not in viewer and "data-select-all" not in viewer and f'href="{detail(1)}">View</a>' in viewer


def test_bulk_approval_stays_inside_the_group(env):
    client, ledger, api = env
    ledger.add(proposal(5, "COLLECTION_MESSAGE", agentId="A-05"))
    response = client.post("/bulk-approve", headers=APPROVER,
                           data={"group": "A-03", "ids": [pid(1), pid(5)], "reason": "Within rules.", f"etag_{pid(1)}": '"1"'})
    assert response.status_code == 200 and "refused: not in the group that was approved" in response.text
    assert [c[0] for c in api.calls] == [pid(1)] and ledger.get(pid(5)).proposal["status"] == "pending_review"
    response = client.post("/bulk-approve", headers=APPROVER, data={"group": "A-03", "ids": [pid(5)], "reason": "x"})
    assert response.status_code == 403 and len(api.calls) == 1
    response = client.post("/bulk-approve", headers=APPROVER, data={"group": "A-05", "ids": [pid(5)], "reason": "x"})
    assert response.status_code == 403 and len(api.calls) == 1  # head-end does not approve collections


def test_detail_shows_reason_evidence_message_guardrails_safety_trace_history_and_the_stylesheet(env):
    client, _, _ = env
    page = client.get(detail(1), headers=APPROVER).text
    for text in ("1.8 days left", "<svg", "आपका बैलेंस कम है।", "Your balance is low.", "not sent", "R-03: protected customer",
                 "Prompt attack detected: False", "prompt 2026-11-05.1", "https://portal.azure.com/#trace/" + "ab" * 16,
                 "Record of decisions", "pending_review", '<link rel="stylesheet" href="/static/app.css">', "Reason (required)",
                 "Hand-off for execution", "B Head-end operations"):
        assert text in page, text
    assert "<img" not in page  # the data-path icons were removed (user's request 2026-11-10)
    assert client.get("/static/app.css").status_code == 200


def test_the_officer_reads_plain_language_and_the_internal_names_stay_under_technical_detail(env):
    """User's request (2026-11-09): what the officer reads has no service, table or field names and no check IDs."""
    client, _, _ = env
    page = client.get(detail(1), headers=APPROVER).text
    body = page.split('<div class="banner demo">', 1)[1].split("</div>", 1)[1]  # the demo banner is about access, not the case
    officer, technical = body.split("<details>", 1)
    for text in ("Low balance reminder to the customer", "Prepaid account assistant", "Carried out only after your approval",
                 "Prepaid balance and days left", "Every point is backed by data that was actually looked at",
                 "extra protection for vulnerable customers: protected customer", "Waiting for your decision",
                 "Why this was suggested", "What the assistant looked at", "Checks done before this reached you"):
        assert text in officer, text
    for jargon in ("prepaid_status", "G-03", "LOW_CREDIT_NOTICE", "PREPAID_LIFECYCLE", "pending_review", "L3", "R-03",
                   "Azure", "Fabric", "Foundry", "Content Safety", "HeadEnd.Operator"):
        assert jargon not in officer, jargon
    assert "Technical detail (for IT and audit)" in technical and "G-03" in technical and "prepaid_status" in technical


def test_customer_emails_show_the_subject_the_full_text_and_which_one_is_sent(env):
    """T-73: one e-mail per language, the customer's language first and marked as the one sent."""
    client, ledger, _ = env
    mails = [{"language": "ja", "preferred": True, "subject": "プリペイド電気の残高が少なくなっています",
              "text": "お客様（お客様番号：CUS-00000A）\n\n残高が少なくなっています。"},
             {"language": "en", "preferred": False, "subject": "Your prepaid electricity balance is running low",
              "text": "Dear Customer (Account CUS-00000A),\n\nYour balance is low."}]
    ledger.add(proposal(7, messages=mails))
    page = client.get(detail(7), headers=APPROVER).text
    assert "E-mail to the customer" in page and "Sent: the customer's language" in page and "Same e-mail in another language" in page
    assert page.index('<span class="tag">Japanese') < page.index('<span class="tag">English')
    assert "プリペイド電気の残高が少なくなっています" in page
    assert "Dear Customer (Account CUS-00000A),\n\nYour balance is low." in page and "English translation" not in page
    # 2026-11-10: language tabs; the version that is sent is the first, selected tab; every version stays in the page
    assert 'role="tablist"' in page and page.count('role="tab"') == 2 and page.count('role="tabpanel"') == 2
    first_tab = page[page.index('id="mail-tab-0"'):page.index("</button>", page.index('id="mail-tab-0"'))]
    assert 'aria-selected="true"' in first_tab and "Japanese" in first_tab and "Sent" in first_tab
    assert "data-mail-tabs" in page and "<script>" in page


def test_a_single_customer_email_is_shown_without_tabs(env):
    client, ledger, _ = env
    ledger.add(proposal(8, messages=[{"language": "en", "subject": "Balance", "text": "Your balance is low."}]))
    page = client.get(detail(8), headers=APPROVER).text
    assert "E-mail to the customer" in page and "Your balance is low." in page
    assert 'role="tablist"' not in page and "data-mail-tabs" not in page


def test_decision_requires_a_reason(env):
    client, ledger, api = env
    response = client.post(f"{detail(1)}/decision", headers=APPROVER, data={"decision": "approve", "reason": "  ", "etag": '"1"'})
    assert response.status_code == 400 and api.calls == [] and ledger.get(pid(1)).proposal["status"] == "pending_review"


def test_operator_comes_from_easy_auth_not_from_the_form(env):
    client, ledger, api = env
    response = client.post(f"{detail(1)}/decision", headers=APPROVER, follow_redirects=False,
                           data={"decision": "approve", "reason": "Balance checked.", "etag": '"1"',
                                 "operator": "attacker@example.com", "operator.objectId": "00000000-0000-0000-0000-000000000000"})
    assert response.status_code == 303
    (call,) = api.calls
    assert call[1]["operator"] == {"objectId": APPROVER["x-ms-client-principal-id"], "upn": APPROVER["x-ms-client-principal-name"],
                                   "actingRole": "HeadEnd.Operator", "page": "prepaid", "roleSwitch": False}
    published = ledger.get(pid(1)).proposal
    assert published["status"] == "published" and published["approvedBy"]["upn"] == "approver01@contoso.example"
    page = client.get(detail(1), headers=APPROVER).text
    assert "approver01@contoso.example" in page and "Balance checked." in page  # history: who and why
    assert "as B Head-end operations" in page and "Handed over to the field system" in page  # role and hand-off (D-86)


@pytest.mark.parametrize("headers, status", [({}, 401), (STRANGER, 403), (VIEWER, 403), (VIGILANCE, 403),
                                             ({"x-ms-client-principal-name": "approver01@contoso.example"}, 401)])
def test_no_decision_without_a_signed_in_approver(env, headers, status):
    client, ledger, api = env
    response = client.post(f"{detail(1)}/decision", headers=headers, data={"decision": "approve", "reason": "ok", "etag": '"1"'})
    assert response.status_code == status and api.calls == [] and ledger.get(pid(1)).proposal["status"] == "pending_review"
    assert client.get("/prepaid", headers=headers).status_code == (200 if headers is VIEWER else status)  # A may look


def test_bulk_never_approves_l2_or_disconnecting_proposals(env):
    client, ledger, api = env
    response = client.post("/bulk-approve", headers=APPROVER,
                           data={"group": "A-03", "ids": [pid(1), pid(2), pid(3)], "reason": "Within rules.",
                                 f"etag_{pid(1)}": '"1"'})
    assert response.status_code == 200 and response.text.count("refused: approve this proposal one by one") == 1
    assert "refused: not in the group that was approved" in response.text  # the theft candidate (A-02)
    assert [c[0] for c in api.calls] == [pid(1)] and api.calls[0][1]["approvalMode"] == "bulk"
    assert ledger.get(pid(2)).proposal["status"] == "pending_review" and ledger.get(pid(3)).proposal["status"] == "pending_review"
    assert ledger.get(pid(1)).proposal["status"] == "published"


def test_one_by_one_proposal_can_be_approved_singly(env):
    client, ledger, _ = env
    response = client.post(f"{detail(2)}/decision", headers=APPROVER, follow_redirects=False,
                           data={"decision": "approve", "reason": "Notice period explained.", "etag": '"1"'})
    assert response.status_code == 303 and ledger.get(pid(2)).proposal["status"] == "published"


def test_bulk_requires_a_reason(env):
    client, _, api = env
    assert client.post("/bulk-approve", headers=APPROVER, data={"group": "A-03", "ids": [pid(1)], "reason": ""}).status_code == 400
    assert api.calls == []


def test_stale_etag_is_reported(env):
    client, _, _ = env
    response = client.post(f"{detail(1)}/decision", headers=APPROVER, data={"decision": "reject", "reason": "x", "etag": '"9"'})
    assert response.status_code == 412 and "412" in response.text

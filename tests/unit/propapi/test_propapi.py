"""Unit tests of the proposal API (T-26; FR-15, FR-16, FR-18; contracts C6, C7, C8; spec 5.6, AC-04)."""

import json
import logging

import pytest
from conftest import DECIDER, OPERATOR, proposal
from opentelemetry import trace
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import SimpleSpanProcessor
from opentelemetry.sdk.trace.export.in_memory_span_exporter import InMemorySpanExporter

from ama17_propapi.http import handle_ack, handle_decision, handle_list
from ama17_propapi.ledger import MemoryLedger, audit_path, from_entity, to_entity
from ama17_propapi.service import ProposalService

_exporter = InMemorySpanExporter()
if not isinstance(trace.get_tracer_provider(), TracerProvider):
    _provider = TracerProvider()
    trace.set_tracer_provider(_provider)
trace.get_tracer_provider().add_span_processor(SimpleSpanProcessor(_exporter))


AUTO = object()


def decide(service, pid, decision="approve", reason="Checked the balance.", operator=AUTO, mode="single", etag='"1"'):
    if operator is AUTO:  # the role that decides the proposal type (D-86); the role checks are in test_propapi_roles.py
        row = service.ledger.get(pid)
        role = service.role_rules.approver_for(row.proposal["proposalType"]) if row else DECIDER["actingRole"]
        operator = DECIDER | {"actingRole": role}
    body = {"decision": decision, "reason": reason, "operator": operator, "approvalMode": mode}
    body = {k: v for k, v in body.items() if v is not None}
    return handle_decision(pid, json.dumps(body).encode(), {"If-Match": etag} if etag else {}, service)


def ack(service, pid, status, etag):
    body = {"status": status, "reportedAt": "2026-11-05T13:10:00Z", "reportedBy": "MOCK-HES-JW", "note": status}
    return handle_ack(pid, json.dumps(body).encode(), {"If-Match": etag} if etag else {}, service)


def test_only_published_proposals_are_listed(service, ledger):
    ledger.add(proposal(1))
    ledger.add(proposal(2, status="approved"))
    ledger.add(proposal(3, status="rejected"))
    assert handle_list({"status": "published"}, service) == (200, {"items": [], "nextCursor": None}, {})
    assert handle_list({"status": "pending_review"}, service)[0] == 400


def test_published_emails_carry_the_subject_and_the_version_to_send(service, ledger):
    """T-73: I-05 passes the subject and the `preferred` mark, never an approver translation."""
    mails = [{"language": "hi", "preferred": True, "subject": "अनुस्मारक", "text": "प्रिय ग्राहक", "translationEn": "x"},
             {"language": "en", "preferred": False, "subject": "Reminder", "text": "Dear Customer"}]
    p = proposal(5, messages=mails)
    ledger.add(p)
    status, item, _ = decide(service, p["proposalId"], mode="bulk")
    assert status == 200 and item["messages"] == [
        {"language": "hi", "preferred": True, "subject": "अनुस्मारक", "text": "प्रिय ग्राहक"},
        {"language": "en", "preferred": False, "subject": "Reminder", "text": "Dear Customer"}]


def test_approve_publish_receive_execute(service, ledger):
    p = proposal(1)
    ledger.add(p)
    status, item, headers = decide(service, p["proposalId"], mode="bulk")
    assert status == 200 and item["status"] == "published" and headers["ETag"] == '"3"'
    assert item["approvedBy"] == OPERATOR["upn"] and item["messages"] == [{"language": "hi", "text": "आपका बैलेंस कम है।"}]
    (listed,) = handle_list({}, service)[1]["items"]
    assert listed["etag"] == '"3"' and "translationEn" not in json.dumps(listed) and "evidence" not in listed
    status, item, headers = ack(service, p["proposalId"], "received", listed["etag"])
    assert status == 200 and item["status"] == "received" and headers["ETag"] == '"4"'
    assert handle_list({}, service)[1]["items"] == []  # received: no longer listed
    status, item, headers = ack(service, p["proposalId"], "executed", headers["ETag"])
    assert status == 200 and item["status"] == "executed"
    worm = [path.rsplit("/", 1)[1] for path, _ in ledger.audit]
    assert worm == ["002-approved.json", "003-published.json", "004-received.json", "005-executed.json"]
    approved = ledger.audit[0][1]
    assert approved["approvedBy"] == DECIDER | {"approvalMode": "bulk"} and approved["history"][-1]["reason"] == "Checked the balance."


def test_transition_violations_are_409(service, ledger):
    p = proposal(1)
    ledger.add(p)
    assert ack(service, p["proposalId"], "received", '"1"')[0] == 409  # not published yet
    decide(service, p["proposalId"])
    assert ack(service, p["proposalId"], "executed", '"3"')[0] == 409  # published -> executed skips received
    assert decide(service, p["proposalId"], etag='"3"')[0] == 409  # already decided
    assert decide(service, "PRP-20261103-FFFFFFFFFFFF")[0] == 404


def test_etag_mismatch_is_412_and_missing_is_428(service, ledger):
    p = proposal(1)
    ledger.add(p)
    assert decide(service, p["proposalId"], etag='"7"')[0] == 412
    assert decide(service, p["proposalId"], etag=None)[0] == 428
    decide(service, p["proposalId"])
    assert ack(service, p["proposalId"], "received", '"2"')[0] == 412  # the ETag before publication
    assert ack(service, p["proposalId"], "received", 'W/"3"')[0] == 200


@pytest.mark.parametrize("kind, autonomy, mode", [("THEFT_CASE_CANDIDATE", "L2", "single"), ("DISCONNECT_NOTICE", "L3", "single"),
                                                  ("DISCONNECT", "L3", "single"),
                                                  ("DISCONNECT", "L3", "bulk")])  # even if the record says bulk
def test_bulk_approval_of_one_by_one_proposals_is_403(service, ledger, kind, autonomy, mode):
    p = proposal(1, proposal_type=kind, autonomy=autonomy, mode=mode)
    ledger.add(p)
    assert decide(service, p["proposalId"], mode="bulk")[0] == 403
    assert decide(service, p["proposalId"], mode="bulk", decision="reject")[0] == 200  # rejecting in bulk is allowed
    assert ledger.get(p["proposalId"]).proposal["status"] == "rejected"


def test_bulk_approval_of_bulk_proposals_is_allowed(service, ledger):
    p = proposal(1)
    ledger.add(p)
    assert decide(service, p["proposalId"], mode="bulk")[0] == 200


@pytest.mark.parametrize("change", [{"operator": None}, {"reason": None}, {"reason": "   "},
                                    {"operator": {"objectId": "", "upn": "x@y"}}, {"operator": {"objectId": OPERATOR["objectId"]}}])
def test_decision_without_operator_or_reason_is_400(service, ledger, change):
    p = proposal(1)
    ledger.add(p)
    args = {"reason": "Checked.", "operator": DECIDER} | change
    status, body, _ = decide(service, p["proposalId"], **args)
    assert status == 400 and OPERATOR["upn"] not in json.dumps(body)
    assert ledger.get(p["proposalId"]).proposal["status"] == "pending_review" and ledger.audit == []


def test_upn_stays_out_of_logs_and_traces(service, ledger, caplog):
    p = proposal(1)
    ledger.add(p)
    _exporter.clear()
    with caplog.at_level(logging.INFO, logger="ama17.propapi"):
        decide(service, p["proposalId"])
    spans = _exporter.get_finished_spans()
    assert spans and all(OPERATOR["upn"] not in json.dumps(dict(s.attributes)) for s in spans)
    assert any(s.attributes.get("ama17.operator_object_id") == OPERATOR["objectId"] for s in spans)
    assert OPERATOR["upn"] not in caplog.text and OPERATOR["objectId"] in caplog.text
    assert OPERATOR["upn"] in json.dumps(ledger.audit)  # WORM keeps both (D-48)


def test_audit_failure_changes_nothing(clock):
    ledger = MemoryLedger(fail_audit=True)
    service = ProposalService(ledger, clock)
    p = proposal(1)
    ledger.add(p)
    status, _, _ = decide(service, p["proposalId"])
    assert status == 503 and ledger.get(p["proposalId"]).proposal == p


def test_expiry_in_data_time(service, ledger, clock):
    ledger.add(proposal(1, expires="2026-11-03T07:00:00Z"))  # before the data clock 08:00
    ledger.add(proposal(2, expires="2026-11-03T07:30:00Z", status="published", publishedAt="2026-11-03T06:30:00Z", version=3))
    ledger.add(proposal(3, expires="2026-11-03T10:00:00Z"))
    ledger.add(proposal(4, expires="2026-11-03T07:00:00Z", status="received"))  # on the customer side: not expired
    assert handle_list({}, service)[1]["items"] == []  # an expired proposal is not fetched even before the timer
    assert service.expire() == 2
    statuses = {pid[-1]: row[0]["status"] for pid, row in ledger.rows.items()}
    assert statuses == {"1": "expired", "2": "expired", "3": "pending_review", "4": "received"}
    clock.value = None
    assert service.expire() is None  # unknown data clock: nothing expires


def test_outage_proposal_expires_after_2_hours(service, ledger, clock):
    """FR-12: an outage dispatch lives 2 hours of data time and is then neither listed nor approvable."""
    p = proposal(1, proposal_type="OUTAGE_DISPATCH", expires="2026-11-03T07:59:00Z")
    ledger.add(p)
    service.expire()
    assert ledger.get(p["proposalId"]).proposal["status"] == "expired"
    assert decide(service, p["proposalId"], etag='"2"')[0] == 409


def test_paging(service, ledger):
    for n in range(1, 56):
        ledger.add(proposal(n, status="published", publishedAt=f"2026-11-05T12:{n:02d}:00Z", version=3))
    first = handle_list({}, service)[1]
    assert len(first["items"]) == 20 and first["items"][0]["proposalId"].endswith("01") and first["nextCursor"]
    rest = handle_list({"limit": "50", "after": first["nextCursor"]}, service)[1]
    assert len(rest["items"]) == 35 and rest["nextCursor"] is None
    assert handle_list({"limit": "51"}, service)[0] == 400 and handle_list({"after": "@@"}, service)[0] == 400


def test_row_format_and_audit_path_match_the_runner():
    from ama17_agentrun.azure_clients import _join_json, _split_json
    from ama17_agentrun.azure_clients import audit_path as runner_audit_path

    p = proposal(1, rationale={"en": "x" * 70_000})
    entity = to_entity(p)
    assert set(entity) >= {"json", "json1", "json2", "PartitionKey", "RowKey", "customerId", "meterId", "expiresAt"}
    assert _join_json(entity) == p and from_entity({**entity, **_split_json(p)}) == p
    assert audit_path(p, 1) == runner_audit_path(p, 1) == "proposals/2026/11/05/PRP-20261103-000000000001/001-pending_review.json"

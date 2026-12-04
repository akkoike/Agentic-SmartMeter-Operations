"""Demo reset of the proposal store (T-33, nb_reset requirement ①): open proposals end through allowed transitions with
WORM records, the runner's limit slots are freed, and no path leads towards approval or execution."""

import json

import pytest
from conftest import DECIDER, OPERATOR, proposal

from ama17_propapi.http import handle_decision, handle_demo_reset
from ama17_propapi.ledger import MemoryLedger
from ama17_propapi.reset import MemoryRunLimits, StorageRunLimits, is_limit_partition
from ama17_propapi.service import FINAL, RESET_CLOSE, TRANSITIONS, ProposalService

REASON = "demo initialization (デモの初期化)"


def body(dry_run=False, **override):
    data = {"confirm": "DEMO-RESET", "reason": REASON, "operator": OPERATOR, "dryRun": dry_run} | override
    return json.dumps({k: v for k, v in data.items() if v is not None}).encode()


def limits():
    return MemoryRunLimits({
        "open": {"CUS-00000A|LOW_CREDIT_NOTICE": {"proposalId": "PRP-1"}, "MTR-0001|INSPECTION": {"proposalId": "PRP-2"}},
        "quota-runs|A-03|2026-11-06": {"00001": {}, "00002": {}},
        "quota-proposals|A-05|2026-11-06": {"00001": {}},
        "quota-launches|A-04|2026110614": {"00001": {}},
        "correlation": {"daily-1:A-01": {"launchId": "L-1", "status": "done"}},
        "launch|2026-11-06": {"L-1": {"status": "done"}},
        "run|2026-11-06": {"R-1": {"status": "done"}},
    })


def seeded(ledger: MemoryLedger) -> dict[str, str]:
    states = {1: "pending_review", 2: "approved", 3: "published", 4: "received", 5: "executed", 6: "rejected",
              7: "expired", 8: "failed", 9: "rejected_by_guardrail"}
    for n, status in states.items():
        ledger.add(proposal(n, status=status, proposal_type="DISCONNECT_NOTICE" if n == 3 else "LOW_CREDIT_NOTICE"))
    return {f"PRP-20261103-{n:012X}": s for n, s in states.items()}


def test_reset_targets_are_final_states_that_act_on_nobody():
    assert set(RESET_CLOSE) == {"pending_review", "approved", "published", "received"}
    for source, target in RESET_CLOSE.items():
        assert target in TRANSITIONS[source] and target in FINAL
        assert target not in {"approved", "published", "received", "executed"}
        assert target not in TRANSITIONS  # nothing follows a final state


def test_open_proposals_end_with_worm_records(service, ledger):
    before = seeded(ledger)
    run = limits()
    status, result, _ = handle_demo_reset(body(), service, run, enabled=True)
    assert status == 200 and not result["dryRun"]
    moved = {c["proposalId"]: (c["from"], c["to"], c["result"]) for c in result["closed"]}
    assert moved == {"PRP-20261103-000000000001": ("pending_review", "expired", "closed"),
                     "PRP-20261103-000000000002": ("approved", "expired", "closed"),
                     "PRP-20261103-000000000003": ("published", "expired", "closed"),
                     "PRP-20261103-000000000004": ("received", "failed", "closed")}
    after = {pid: ledger.get(pid).proposal["status"] for pid in before}
    for pid, old in before.items():
        assert after[pid] == RESET_CLOSE.get(old, old)  # final states untouched, nothing deleted
    paths = sorted(path.rsplit("/", 2)[1] + "/" + path.rsplit("/", 1)[1] for path, _ in ledger.audit)
    assert paths == ["PRP-20261103-000000000001/002-expired.json", "PRP-20261103-000000000002/002-expired.json",
                     "PRP-20261103-000000000003/002-expired.json", "PRP-20261103-000000000004/002-failed.json"]
    for _, doc in ledger.audit:
        last = doc["history"][-1]
        assert last["reason"] == REASON and last["by"] == {"system": "demo-reset", **OPERATOR}
        assert doc["closedBy"] == "demo-reset" and doc["version"] == 2
    assert run.rows.keys() == {"correlation", "launch|2026-11-06", "run|2026-11-06"}  # records stay
    assert result["limitRows"] == {"open": 2, "quota-runs": 2, "quota-proposals": 1, "quota-launches": 1}
    assert result["limitRowsTotal"] == 6


def test_dry_run_changes_nothing(service, ledger):
    before = seeded(ledger)
    run = limits()
    status, result, _ = handle_demo_reset(body(dry_run=True), service, run, enabled=True)
    assert status == 200 and result["dryRun"] and len(result["closed"]) == 4
    assert {c["result"] for c in result["closed"]} == {"planned"}
    assert {pid: ledger.get(pid).proposal["status"] for pid in before} == before
    assert ledger.audit == [] and result["limitRowsTotal"] == 6 and len(run.limit_rows()) == 6


def test_second_reset_is_a_no_op(service, ledger):
    seeded(ledger)
    handle_demo_reset(body(), service, limits(), enabled=True)
    worm = len(ledger.audit)
    status, result, _ = handle_demo_reset(body(), service, MemoryRunLimits(), enabled=True)
    assert status == 200 and result["closed"] == [] and result["limitRowsTotal"] == 0 and len(ledger.audit) == worm


def test_a_closed_proposal_cannot_be_approved_afterwards(service, ledger):
    """The reset ends a disconnect notice; the review screen can no longer approve it (no path to the customer)."""
    seeded(ledger)
    handle_demo_reset(body(), service, limits(), enabled=True)
    decision = {"decision": "approve", "reason": "late", "operator": DECIDER, "approvalMode": "single"}
    status, item, _ = handle_decision("PRP-20261103-000000000001", json.dumps(decision).encode(), {"If-Match": '"2"'}, service)
    assert status == 409


@pytest.mark.parametrize("override", [{"confirm": "yes"}, {"confirm": None}, {"reason": ""}, {"operator": None},
                                      {"operator": {"objectId": "x", "upn": "a@b"}}, {"approve": True}])
def test_invalid_requests_are_refused(service, ledger, override):
    seeded(ledger)
    status, result, _ = handle_demo_reset(body(**override), service, limits(), enabled=True)
    assert status == 400 and ledger.audit == []


def test_route_is_absent_unless_enabled(service, ledger):
    seeded(ledger)
    run = limits()
    assert handle_demo_reset(body(), service, run, enabled=False) == (404, {"error": "not found"}, {})
    assert ledger.audit == [] and len(run.limit_rows()) == 6


def test_worm_failure_changes_nothing():
    ledger = MemoryLedger(fail_audit=True)
    ledger.add(proposal(1))
    service = ProposalService(ledger, None)
    status, result, _ = handle_demo_reset(body(), service, limits(), enabled=True)
    assert status == 503 and ledger.get("PRP-20261103-000000000001").proposal["status"] == "pending_review"


def test_limit_partitions():
    assert is_limit_partition("open") and is_limit_partition("quota-runs|A-01|2026-11-06")
    assert not any(is_limit_partition(pk) for pk in ("correlation", "launch|2026-11-06", "run|2026-11-06", "opened"))


def test_storage_limits_query_selects_only_limit_partitions():
    class Table:
        def __init__(self):
            self.deleted = []

        def query_entities(self, query, select):
            assert "PartitionKey eq 'open'" in query and "PartitionKey ge 'quota-'" in query
            return [{"PartitionKey": "quota-runs|A-01|2026-11-06", "RowKey": "00001"}, {"PartitionKey": "open", "RowKey": "x"},
                    {"PartitionKey": "quota.", "RowKey": "y"}]

        def delete_entity(self, pk, rk):
            self.deleted.append((pk, rk))

    store = StorageRunLimits.__new__(StorageRunLimits)
    store.table = Table()
    rows = store.limit_rows()
    assert rows == [("open", "x"), ("quota-runs|A-01|2026-11-06", "00001")]
    for pk, rk in rows:
        store.delete(pk, rk)
    assert store.table.deleted == rows

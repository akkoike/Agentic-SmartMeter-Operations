import sys
from datetime import datetime, timezone
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
for path in (REPO / "src" / "propapi", REPO / "src" / "agentrun"):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))

from ama17_propapi.clock import FixedClock  # noqa: E402
from ama17_propapi.ledger import MemoryLedger  # noqa: E402
from ama17_propapi.service import ProposalService  # noqa: E402

DATA_NOW = datetime(2026, 11, 3, 8, 0, tzinfo=timezone.utc)
OPERATOR = {"objectId": "8f0c2d4e-1a2b-4c3d-9e8f-0123456789ab", "upn": "approver01@contoso.example"}
# A decision also carries the acting role (D-86): LOW_CREDIT_NOTICE, the default type below, is decided by HeadEnd.Operator.
DECIDER = OPERATOR | {"actingRole": "HeadEnd.Operator", "page": "prepaid", "roleSwitch": False}


def proposal(n: int = 1, proposal_type: str = "LOW_CREDIT_NOTICE", autonomy: str = "L3", mode: str = "bulk",
             status: str = "pending_review", expires: str = "2026-11-04T06:00:00Z", **extra) -> dict:
    """A proposal as the runner registers it (ama17_agentrun.runner.Runner._proposal)."""
    return {"proposalId": f"PRP-20261103-{n:012X}", "agentId": "A-03", "agent": "PREPAID_LIFECYCLE", "autonomyLevel": autonomy,
            "approvalMode": mode, "proposalType": proposal_type, "target": {"customerId": "CUS-00000A", "meterId": "MTR-0002"},
            "summary": {"en": "Low balance notice"}, "rationale": {"en": "1.8 days left."}, "recommendedAction": "Send the notice.",
            "evidence": [{"kind": "prepaid_status", "id": "CUS-00000A", "value": 35.0}],
            "messages": [{"language": "hi", "text": "आपका बैलेंस कम है।", "translationEn": "Your balance is low."}],
            "confidence": 0.8, "guardrailsApplied": [], "safety": {}, "model": {}, "trigger": "alert",
            "correlationId": "c", "launchId": "L", "runId": "R", "traceId": "0" * 32, "dataTime": "2026-11-03T06:00:00Z",
            "createdAt": "2026-11-05T12:00:00Z", "expiresAt": expires, "status": status,
            "history": [{"status": "draft", "at": "2026-11-05T12:00:00Z", "by": "agentrun"},
                        {"status": status, "at": "2026-11-05T12:00:00Z", "by": "agentrun"}], **extra}


@pytest.fixture
def ledger():
    return MemoryLedger()


@pytest.fixture
def clock():
    return FixedClock(DATA_NOW)


@pytest.fixture
def service(ledger, clock):
    return ProposalService(ledger, clock, wall=lambda: datetime(2026, 11, 5, 13, 0, tzinfo=timezone.utc))

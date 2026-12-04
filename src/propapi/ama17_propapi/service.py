"""Proposal API (design doc 7.6; contracts C6, C7, C8; FR-15, FR-16, FR-18; spec 5.6, 7.4, 7.5).

  list_published   I-05: published proposals, oldest first, `limit` (default 20, at most 50), cursor; not yet expired
  ack              I-06: published -> received -> executed | failed, If-Match; the reply carries the new ETag
  decide           C6: pending_review -> approved -> published, or -> rejected; reason and operator required;
                   bulk approval of a one-by-one proposal (L2, disconnect notice, disconnect) is 403
  expire           timer: pending_review, approved and published past expiresAt (data time) -> expired
  close_for_reset  demo reset (T-33): every open proposal -> expired (received -> failed), never towards approval
  propose_setting  D-86 (g): a settings change proposal of the review screen, appended to WORM only (no state, no effect)
Every transition is appended to WORM before the ledger changes (C8). The API ETag is the proposal's version.
A decision must carry the acting role that approves the proposal type (src/shared/roles.json; 04 D-86 (e)), else 403;
the role, the page and whether the demo role switch was on go to WORM with the person (D-86 (f)).
Logs and traces carry the approver's object ID only; the UPN goes to WORM and to the approvedBy of I-05 (D-48)."""

import base64
import copy
import logging
import uuid
from collections.abc import Callable
from datetime import datetime, timezone
from typing import Literal

from opentelemetry import trace
from pydantic import BaseModel, ConfigDict, Field, ValidationError

from .ledger import Row
from .roles import RoleRules

TRANSITIONS = {"pending_review": {"approved", "rejected", "expired"}, "approved": {"published", "expired"},
               "published": {"received", "expired"}, "received": {"executed", "failed"}}
SINGLE_ONLY_TYPES = {"DISCONNECT_NOTICE", "DISCONNECT"}
SINGLE_ONLY_AUTONOMY = {"L2"}
EXPIRING = ("pending_review", "approved", "published")
# Demo reset (T-33, nb_reset ①): every open proposal ends in a final state through an allowed transition of spec 5.6.
# Only states that act on nobody: expired (never approved or sent) and failed (the HES did not execute it).
RESET_CLOSE = {"pending_review": "expired", "approved": "expired", "published": "expired", "received": "failed"}
FINAL = {"rejected", "expired", "executed", "failed"}
assert all(to in TRANSITIONS[frm] and to in FINAL and to not in ("approved", "published", "received", "executed")
           for frm, to in RESET_CLOSE.items())
log = logging.getLogger("ama17.propapi")
tracer = trace.get_tracer("ama17.propapi")


class ApiError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status, self.message = status, message


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class Operator(_Strict):
    objectId: str = Field(pattern=r"^[0-9a-fA-F-]{36}$")
    upn: str = Field(min_length=3, max_length=256)
    actingRole: str | None = Field(default=None, max_length=64)
    page: str | None = Field(default=None, max_length=32)
    roleSwitch: bool = False

    def record(self) -> dict:
        return {"objectId": self.objectId, "upn": self.upn, "actingRole": self.actingRole, "page": self.page,
                "roleSwitch": self.roleSwitch}


class Decision(_Strict):
    decision: Literal["approve", "reject"]
    reason: str = Field(min_length=1, max_length=1000)
    operator: Operator
    approvalMode: Literal["single", "bulk"] = "single"


class SettingProposal(_Strict):
    scope: Literal["reconciliation", "protection"]
    item: str = Field(min_length=1, max_length=64)
    currentValue: str = Field(default="", max_length=200)
    proposedValue: str = Field(min_length=1, max_length=200)
    reason: str = Field(min_length=1, max_length=1000)
    rulesVersion: str = Field(default="", max_length=64)
    operator: Operator


class Ack(_Strict):
    status: Literal["received", "executed", "failed"]
    reportedAt: datetime
    reportedBy: str = Field(min_length=1, max_length=64)
    note: str = Field(default="", max_length=500)


def _iso(t: datetime) -> str:
    return t.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _parse(text: str) -> datetime:
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def etag(proposal: dict) -> str:
    return f'"{proposal.get("version", 1)}"'


def single_only(proposal: dict) -> bool:
    """Enforced here whatever the runner wrote: L2, disconnect notice and disconnect are approved one by one (D-04)."""
    return (proposal.get("approvalMode") == "single" or proposal.get("proposalType") in SINGLE_ONLY_TYPES
            or proposal.get("autonomyLevel") in SINGLE_ONLY_AUTONOMY)


def published_item(p: dict) -> dict:
    """I-05 item. Customer messages without the approver's English translation (D-44); no evidence or guardrails. Since
    T-73 a message is an e-mail (`subject`, and `preferred` on the version in the customer's language)."""
    return {"proposalId": p["proposalId"], "agent": p["agent"], "autonomyLevel": p["autonomyLevel"],
            "proposalType": p["proposalType"], "target": p["target"], "summary": p["summary"].get("en", ""),
            "recommendedAction": p["recommendedAction"],
            "messages": [{k: m[k] for k in ("language", "preferred", "subject", "text") if k in m}
                         for m in p.get("messages", [])],
            "approvedBy": p.get("approvedBy", {}).get("upn"), "approvedAt": p.get("approvedAt"),
            "publishedAt": p.get("publishedAt"), "expiresAt": p["expiresAt"], "status": p["status"], "etag": etag(p)}


def _cursor(p: dict) -> str:
    return base64.urlsafe_b64encode(f"{p['publishedAt']}|{p['proposalId']}".encode()).decode().rstrip("=")


def _uncursor(text: str) -> tuple[str, str]:
    try:
        published, proposal_id = base64.urlsafe_b64decode(text + "=" * (-len(text) % 4)).decode().split("|", 1)
        return published, proposal_id
    except (ValueError, UnicodeDecodeError) as error:
        raise ApiError(400, "invalid cursor") from error


class ProposalService:
    def __init__(self, ledger, clock, wall: Callable[[], datetime] = lambda: datetime.now(timezone.utc),
                 role_rules: RoleRules | None = None):
        self.ledger, self.clock, self.wall = ledger, clock, wall
        self.role_rules = role_rules or RoleRules.load()

    # ---- I-05 -------------------------------------------------------------------------------------------------------
    def list_published(self, status: str | None = "published", limit: str | None = None, after: str | None = None) -> dict:
        if status not in (None, "", "published"):
            raise ApiError(400, "only status=published can be listed")
        try:
            n = 20 if limit in (None, "") else int(limit)
        except ValueError as error:
            raise ApiError(400, "limit must be an integer") from error
        if not 1 <= n <= 50:
            raise ApiError(400, "limit must be 1 to 50")
        now = self.clock.now()
        items = [p for p in self.ledger.by_status("published") if now is None or _parse(p["expiresAt"]) > now]
        items.sort(key=lambda p: (p["publishedAt"], p["proposalId"]))
        if after:
            mark = _uncursor(after)
            items = [p for p in items if (p["publishedAt"], p["proposalId"]) > mark]
        page = items[:n]
        return {"items": [published_item(p) for p in page], "nextCursor": _cursor(page[-1]) if len(items) > n else None}

    # ---- transitions ------------------------------------------------------------------------------------------------
    def _row(self, proposal_id: str) -> Row:
        row = self.ledger.get(proposal_id)
        if row is None:
            raise ApiError(404, "proposal not found")
        return row

    def _check_etag(self, row: Row, if_match: str | None) -> None:
        if not if_match:
            raise ApiError(428, "If-Match is required")
        if if_match.strip().removeprefix("W/") != etag(row.proposal):
            raise ApiError(412, "ETag does not match")

    def _transition(self, row: Row, status: str, by: dict, reason: str = "", extra: dict | None = None) -> dict:
        current = row.proposal["status"]
        if status not in TRANSITIONS.get(current, set()):
            raise ApiError(409, f"{current} -> {status} is not allowed")
        new = copy.deepcopy(row.proposal)
        new.update(extra or {})
        new["status"] = status
        new["version"] = new.get("version", 1) + 1
        new["history"] = new.get("history", []) + [{"status": status, "at": _iso(self.wall()), "by": by,
                                                    **({"reason": reason} if reason else {})}]
        if not self.ledger.claim(row):
            raise ApiError(412, "the proposal changed meanwhile")
        try:
            self.ledger.append_audit(new, len(new["history"]) - 1)
        except Exception as error:
            self.ledger.restore(row)
            log.error("audit append failed for %s: %s", new["proposalId"], type(error).__name__)
            raise ApiError(503, "audit store unavailable; nothing changed") from error
        self.ledger.insert(new)
        return new

    def ack(self, proposal_id: str, body: bytes, if_match: str | None) -> tuple[dict, str]:
        try:
            answer = Ack.model_validate_json(body)
        except ValidationError as error:
            raise ApiError(400, f"invalid acknowledgement: {error.errors()[0]['msg']}") from error
        with tracer.start_as_current_span("ama17.proposal.ack") as span:
            row = self._row(proposal_id)
            self._check_etag(row, if_match)
            span.set_attributes({"ama17.proposal_id": proposal_id, "ama17.status": answer.status})
            new = self._transition(row, answer.status, {"system": answer.reportedBy}, answer.note,
                                   {f"{answer.status}At": _iso(answer.reportedAt), "reportedBy": answer.reportedBy})
            log.info("proposal %s %s by %s", proposal_id, answer.status, answer.reportedBy)
            return published_item(new), etag(new)

    def decide(self, proposal_id: str, body: bytes, if_match: str | None) -> tuple[dict, str]:
        try:
            decision = Decision.model_validate_json(body)
        except ValidationError as error:
            fields = sorted({str(e["loc"][0]) for e in error.errors() if e["loc"]})
            raise ApiError(400, f"invalid decision: {', '.join(fields) or 'body'}") from error
        with tracer.start_as_current_span("ama17.proposal.decision") as span:
            span.set_attributes({"ama17.proposal_id": proposal_id, "ama17.decision": decision.decision,
                                 "ama17.approval_mode": decision.approvalMode,
                                 "ama17.operator_object_id": decision.operator.objectId,
                                 "ama17.acting_role": decision.operator.actingRole or "",
                                 "ama17.role_switch": decision.operator.roleSwitch})
            row = self._row(proposal_id)
            self._check_etag(row, if_match)
            required = self.role_rules.approver_for(row.proposal.get("proposalType"))
            if required is None:
                raise ApiError(403, "no approver role is defined for this proposal type")
            if decision.operator.actingRole != required:
                raise ApiError(403, f"the acting role does not decide this proposal type (needs {required})")
            if decision.decision == "approve" and decision.approvalMode == "bulk" and single_only(row.proposal):
                raise ApiError(403, "this proposal is approved one by one; bulk approval is refused")
            by = {**decision.operator.record(), "approvalMode": decision.approvalMode}
            now = _iso(self.wall())
            if decision.decision == "reject":
                new = self._transition(row, "rejected", by, decision.reason, {"rejectedAt": now, "rejectedBy": by})
            else:
                approved = self._transition(row, "approved", by, decision.reason, {"approvedAt": now, "approvedBy": by})
                new = self._transition(Row(approved, self.ledger.get(proposal_id).native_etag), "published",
                                       {"system": "propapi"}, "", {"publishedAt": now})
            log.info("proposal %s %s by object %s as %s (%s)", proposal_id, new["status"], decision.operator.objectId,
                     decision.operator.actingRole, decision.approvalMode)
            return published_item(new), etag(new)

    # ---- settings change proposals (D-86 (g)) -------------------------------------------------------------------------
    def propose_setting(self, body: bytes) -> dict:
        """A change proposal of a rule value, recorded in WORM only. It has no state and changes nothing: the value
        changes only through the repository and an approved deployment. The acting role must own the scope."""
        try:
            proposal = SettingProposal.model_validate_json(body)
        except ValidationError as error:
            fields = sorted({str(e["loc"][0]) for e in error.errors() if e["loc"]})
            raise ApiError(400, f"invalid settings proposal: {', '.join(fields) or 'body'}") from error
        with tracer.start_as_current_span("ama17.settings.proposal") as span:
            span.set_attributes({"ama17.scope": proposal.scope, "ama17.operator_object_id": proposal.operator.objectId,
                                 "ama17.acting_role": proposal.operator.actingRole or "",
                                 "ama17.role_switch": proposal.operator.roleSwitch})
            if self.role_rules.settings_scope.get(proposal.operator.actingRole or "") != proposal.scope:
                raise ApiError(403, "the acting role cannot propose changes in this scope")
            now = self.wall()
            proposal_id = f"SET-{now.astimezone(timezone.utc):%Y%m%d}-{uuid.uuid4().hex[:12].upper()}"
            document = {"settingProposalId": proposal_id, "recordedAt": _iso(now), "scope": proposal.scope,
                        "item": proposal.item, "currentValue": proposal.currentValue,
                        "proposedValue": proposal.proposedValue, "reason": proposal.reason,
                        "rulesVersion": proposal.rulesVersion, "by": proposal.operator.record(),
                        "effect": "recorded only; the value changes through the repository and an approved deployment"}
            path = f"settings/{now.astimezone(timezone.utc):%Y/%m/%d}/{proposal_id}.json"
            try:
                self.ledger.append_document(path, document)
            except Exception as error:
                log.error("settings proposal append failed: %s", type(error).__name__)
                raise ApiError(503, "audit store unavailable; nothing recorded") from error
            log.info("settings proposal %s (%s/%s) by object %s as %s", proposal_id, proposal.scope, proposal.item,
                     proposal.operator.objectId, proposal.operator.actingRole)
            return {"settingProposalId": proposal_id, "recordedAt": document["recordedAt"]}

    # ---- demo reset (T-33) --------------------------------------------------------------------------------------------
    def close_for_reset(self, by: dict, reason: str, dry_run: bool = False) -> list[dict]:
        """Ends every open proposal (RESET_CLOSE) with `reason`, WORM first like any transition (C8). Nothing is deleted
        and nothing moves towards approval or execution. dry_run lists them without changing anything."""
        closed = []
        now = _iso(self.wall())
        for status, final in RESET_CLOSE.items():
            for p in self.ledger.by_status(status):
                row = self.ledger.get(p["proposalId"])
                if row is None or row.proposal["status"] != status:
                    continue
                entry = {"proposalId": p["proposalId"], "proposalType": p.get("proposalType"), "from": status, "to": final,
                         "result": "planned" if dry_run else "closed"}
                if not dry_run:
                    extra = {f"{final}At": now, "closedBy": "demo-reset"}
                    if final == "failed":
                        extra["reportedBy"] = "demo-reset"
                    try:
                        self._transition(row, final, by, reason, extra)
                    except ApiError as error:
                        if error.status != 412:
                            raise
                        entry["result"] = "changed meanwhile"
                closed.append(entry)
        return closed

    # ---- timer ------------------------------------------------------------------------------------------------------
    def expire(self) -> int | None:
        now = self.clock.now()
        if now is None:
            log.warning("data clock unknown; nothing expired")
            return None
        count = 0
        for status in EXPIRING:
            for p in self.ledger.by_status(status):
                if _parse(p["expiresAt"]) <= now:
                    row = self.ledger.get(p["proposalId"])
                    if row is None or row.proposal["status"] != status:
                        continue
                    try:
                        self._transition(row, "expired", {"system": "propapi-timer"}, f"expired at data time {_iso(now)}",
                                         {"expiredAt": _iso(now)})
                        count += 1
                    except ApiError as error:
                        if error.status != 412:
                            raise
        return count

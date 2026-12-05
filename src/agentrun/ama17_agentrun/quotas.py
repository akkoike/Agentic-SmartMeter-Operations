"""Limits the runner enforces (G-06, 04 D-66 (f)②), held in the Table `runs` so they also hold across Function instances:
a slot is a row; inserting an existing row fails, so two instances cannot take the same slot.

  runs per agent and data day        pk quota-runs|<agent>|<yyyy-mm-dd>
  proposals per agent and data day   pk quota-proposals|<agent>|<yyyy-mm-dd>
  launches per agent and hour        pk quota-launches|<agent>|<yyyymmddHH> (wall clock, UTC)
  one launch per correlationId       pk correlation
  one open proposal per target, type pk open
"""

from collections.abc import Callable
from datetime import date, datetime, timedelta

from .ports import RunStore

RECLAIMABLE = ("failed", "rate_limited")
OPEN_GRACE = timedelta(minutes=15)


def _reserve(store: RunStore, pk: str, limit: int, owner: str, at: datetime) -> int | None:
    """Takes a free slot 1..limit (after the taken ones first, then a slot given back below them); None when all are
    taken (without trying them: every try would be a conflict on the Table)."""
    taken = store.count(pk)
    if taken >= limit:
        return None
    for slot in [*range(taken + 1, limit + 1), *range(1, taken + 1)]:
        if store.insert(pk, f"{slot:05d}", {"owner": owner, "at": at.isoformat()}):
            return slot
    return None


class Quotas:
    def __init__(self, store: RunStore):
        self.store = store

    def claim_correlation(self, correlation_id: str, launch_id: str, at: datetime) -> str | None:
        """None if this correlationId is new, or its launch failed or was rate limited (and it is now taken); else the
        launch that already used it (C3: once only). The re-claim is conditional on the row's ETag, so two retries that
        arrive together cannot both run."""
        entity = {"launchId": launch_id, "at": at.isoformat(), "status": "running"}
        if self.store.insert("correlation", correlation_id, entity):
            return None
        prior = self.store.get("correlation", correlation_id) or {}
        if prior.get("status") in RECLAIMABLE and self.store.replace_if("correlation", correlation_id, entity, prior["_etag"]):
            return None
        return prior.get("launchId", "")

    def finish_correlation(self, correlation_id: str, launch_id: str, status: str, at: datetime) -> None:
        self.store.upsert("correlation", correlation_id, {"launchId": launch_id, "at": at.isoformat(), "status": status})

    def claim_open(self, key: str, proposal_id: str, still_open: Callable[[str], bool], now: datetime) -> bool:
        """One open proposal per target and type (pk `open`, rk `<target>|<type>`). The slot is free again once its
        proposal is closed; a slot younger than OPEN_GRACE counts as open even before its proposal is in the ledger."""
        entity = {"proposalId": proposal_id, "at": now.isoformat()}
        if self.store.insert("open", key, entity):
            return True
        prior = self.store.get("open", key) or {}
        if now - datetime.fromisoformat(prior.get("at", now.isoformat())) < OPEN_GRACE or still_open(prior.get("proposalId", "")):
            return False
        return self.store.replace_if("open", key, entity, prior["_etag"])
    def launch(self, agent_id: str, limit: int, owner: str, now: datetime) -> bool:
        return _reserve(self.store, f"quota-launches|{agent_id}|{now:%Y%m%d%H}", limit, owner, now) is not None

    def run(self, agent_id: str, day: date, limit: int, owner: str, now: datetime) -> int | None:
        """The slot number (truthy) or None when the runs of the day are used up."""
        return _reserve(self.store, f"quota-runs|{agent_id}|{day.isoformat()}", limit, owner, now)

    def release_run(self, agent_id: str, day: date, slot: int, owner: str) -> bool:
        """Gives back the slot of a run that never got an answer from the agent (06 T-22: a failed launch can be sent
        again; T-68: the 12 runs stopped by the breaker kept their slots). Only the owner's own slot is removed."""
        pk, rk = f"quota-runs|{agent_id}|{day.isoformat()}", f"{slot:05d}"
        row = self.store.get(pk, rk)
        if not row or row.get("owner") != owner:
            return False
        return self.store.delete_if(pk, rk, row["_etag"])

    def proposal(self, agent_id: str, day: date, limit: int, owner: str, now: datetime) -> bool:
        return _reserve(self.store, f"quota-proposals|{agent_id}|{day.isoformat()}", limit, owner, now) is not None

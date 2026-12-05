"""Demo reset of the proposal store (T-33, nb_reset requirement ①). Called by the Fabric notebook nb_reset through the
managed private endpoint mpe-func-propapi (POST /api/demo/reset; the store and both Functions apps are private).

  1. Every open proposal ends through an allowed transition of spec 5.6 (ProposalService.close_for_reset): pending_review,
     approved and published -> expired, received -> failed, with the reason and the operator in WORM. Nothing is
     deleted, and no proposal moves towards approval, publication or execution, so the reset cannot act on a customer.
  2. The runner's limit slots in Table `runs` are deleted (ama17_agentrun.quotas): `open` (one open proposal per target
     and type) and `quota-*` (runs, proposals and launches per agent). Run and launch records and the `correlation`
     rows (C3: one launch per correlationId) stay: they are the record of what ran.

The route answers 404 unless the app setting AMA17_DEMO_RESET_ENABLED is true (infra/main.bicep, dev only), and the
body must carry confirm "DEMO-RESET", a reason and the operator. dryRun lists what would change and changes nothing."""

import logging
import threading
from typing import Literal

from opentelemetry import trace
from pydantic import Field

from .service import Operator, ProposalService, _Strict

CONFIRM = "DEMO-RESET"
LIMIT_PARTITION_PREFIXES = ("quota-",)
LIMIT_PARTITIONS = ("open",)
log = logging.getLogger("ama17.propapi")
tracer = trace.get_tracer("ama17.propapi")


class ResetRequest(_Strict):
    confirm: Literal["DEMO-RESET"]
    reason: str = Field(min_length=1, max_length=500)
    operator: Operator
    dryRun: bool = False


def is_limit_partition(pk: str) -> bool:
    return pk in LIMIT_PARTITIONS or pk.startswith(LIMIT_PARTITION_PREFIXES)


class MemoryRunLimits:
    """Table `runs` for the unit tests: {PartitionKey: {RowKey: entity}}."""

    def __init__(self, rows: dict[str, dict[str, dict]] | None = None):
        self.rows = rows or {}
        self._lock = threading.Lock()

    def limit_rows(self) -> list[tuple[str, str]]:
        with self._lock:
            return sorted((pk, rk) for pk, part in self.rows.items() if is_limit_partition(pk) for rk in part)

    def delete(self, pk: str, rk: str) -> None:
        with self._lock:
            part = self.rows.get(pk, {})
            part.pop(rk, None)
            if not part:
                self.rows.pop(pk, None)


class StorageRunLimits:
    def __init__(self, table_endpoint: str, credential):
        from azure.data.tables import TableClient

        self.table = TableClient(endpoint=table_endpoint, table_name="runs", credential=credential)

    def limit_rows(self) -> list[tuple[str, str]]:
        # 'quota-' <= pk < 'quota.' selects the prefix ('.' follows '-' in ASCII).
        query = "PartitionKey eq 'open' or (PartitionKey ge 'quota-' and PartitionKey lt 'quota.')"
        rows = self.table.query_entities(query, select=["PartitionKey", "RowKey"])
        return sorted((r["PartitionKey"], r["RowKey"]) for r in rows if is_limit_partition(r["PartitionKey"]))

    def delete(self, pk: str, rk: str) -> None:
        from azure.core.exceptions import ResourceNotFoundError

        try:
            self.table.delete_entity(pk, rk)
        except ResourceNotFoundError:
            pass


def demo_reset(service: ProposalService, limits, request: ResetRequest) -> dict:
    by = {"system": "demo-reset", "objectId": request.operator.objectId, "upn": request.operator.upn}
    with tracer.start_as_current_span("ama17.proposal.demo_reset") as span:
        span.set_attributes({"ama17.operator_object_id": request.operator.objectId, "ama17.dry_run": request.dryRun})
        closed = service.close_for_reset(by, request.reason, request.dryRun)
        rows = limits.limit_rows()
        if not request.dryRun:
            for pk, rk in rows:
                limits.delete(pk, rk)
        partitions: dict[str, int] = {}
        for pk, _ in rows:
            kind = "open" if pk == "open" else pk.split("|", 1)[0]
            partitions[kind] = partitions.get(kind, 0) + 1
        span.set_attributes({"ama17.closed": len(closed), "ama17.limit_rows": len(rows)})
    log.info("demo reset by object %s: %d proposals %s, %d limit rows %s", request.operator.objectId, len(closed),
             "planned" if request.dryRun else "closed", len(rows), "planned" if request.dryRun else "deleted")
    return {"dryRun": request.dryRun, "closed": closed, "limitRows": partitions,
            "limitRowsTotal": len(rows), "reason": request.reason}
